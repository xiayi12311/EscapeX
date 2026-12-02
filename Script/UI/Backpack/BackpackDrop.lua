local Drop = UGCGameSystem.UGCRequire("Script.UI.Backpack.BackpackDropRules")

--------------------------------------------------------------------
-- 拖拽（2026-11-10 PIE 全链路验证通过的定稿方案）
--
-- 这套结论全部来自实测，别再按常识改：
--  1) 组件只有**被自己按到**时才认拖动（isTouching=true）。在按下事件里另建一个组件
--     再 ForceStartDrag 是无效的（touching 恒为 false，什么都不会发生）。
--  2) 被按到的组件**扩成全屏**后能一路跟住指针，起拖、进出落点、松手全部正常。
--     缩在格子里时，指针一离开范围就断，只能算点击。
--  3) 落点组件必须**比源层级高**：源扩成全屏后，落点仍能收到 Entered/Leaved/Success。
--  4) 落点平时收起；格子被折叠时源也必须一起折叠，否则会留下一块看不见的点击区。
--  5) SetDesiredSizeInViewport / SetPositionInViewport 必须传 FVector2D
--     （UGCMathUtility.MakeVector2D）；传 Lua 表 {X=..,Y=..} 不报错但完全无效。
--  6) 拖影由引擎 ProcessDragShape 在真正起拖时创建，起点按「源组件当时的视口矩形」算。
--     所以按下时**不能**扩全屏（会变成屏幕左上角），扩屏必须等 OnDragStarted 之后：
--     那时拖影起点已按格子几何定好，再扩全屏只影响跟手，不影响起点。
--------------------------------------------------------------------

local DRAG_COMP_CLASS_PATH = '/Game/UGC/UITemplate/CommonUI/DragDrop/UGCCommonDragDropItem.UGCCommonDragDropItem_C'
-- 层级：源 < 落点（顺序不能反，反了落点收不到事件）
local DRAG_SRC_ZORDER = 32000
local DRAG_DROP_ZORDER = 33000
-- 检测「被按下」的轮询间隔（秒）
local PRESS_POLL = 0.02
-- 空闲时每 N 次轮询把组件贴回格子一次（切页签、滚动、道具栏重建都会改几何）
local SYNC_EVERY_N_POLL = 12

-- 拖拽模式（EDragDropMode）：本项目只用到「落点」和「既能拖也能放」两种
Drop.DRAG_MODE_DROP = 2
Drop.DRAG_MODE_DRAG_DROP = 3

-- 会话记录：EndDrag 收尾要用；落点处理完只清 ActiveDrag，不动它
Drop.ActiveSession = nil
-- 会话标记：落点处理完置 nil，用来抑制源侧的「丢到空白处」兜底
Drop.ActiveDrag = nil
-- 落点是否亮出 / 源格子（它自己的落点不用亮）
Drop.DropCompsActive = false
Drop.DropSourceCell = nil
-- 已登记的格子
Drop.Cells = {}
-- 轮询计数（也用于运行时探针确认看门狗在跑）
Drop.PollCount = 0
-- 禁用原因集合：集合非空即禁用起拖。谁加入谁负责移除，互不覆盖
Drop.DragBlockReasons = {}

---加载拖拽组件类（惰性）
---@return UClass|nil
function Drop.GetDragComponentClass()
    if Drop.DragCompClass ~= nil then
        return Drop.DragCompClass
    end
    local Ok, Class = pcall(function()
        return UE.LoadClass(DRAG_COMP_CLASS_PATH)
    end)
    if not Ok or Class == nil then
        ugcprint('[BackpackDrop] 拖拽组件类加载失败：' .. DRAG_COMP_CLASS_PATH)
        return nil
    end
    Drop.DragCompClass = Class
    return Class
end

---控件当前的视口矩形；取不到返回 nil
---@param InWidget UWidget|nil
---@return table|nil {X, Y, W, H}
function Drop.GetViewportRect(InWidget)
    if InWidget == nil or not UE.IsValid(InWidget) then
        return nil
    end
    local OkGeo, Geo = pcall(function()
        return UGCWidgetUtility.GetWidgetGeometry(InWidget)
    end)
    if not OkGeo or Geo == nil then
        return nil
    end
    local Pos = UGCWidgetUtility.GetAbsolutePosition(Geo)
    local Size = UGCWidgetUtility.GetAbsoluteSize(Geo)
    if Pos == nil or Size == nil or Size.X <= 0 or Size.Y <= 0 then
        return nil
    end
    local ViewGeo = UGCWidgetUtility.GetViewportWidgetGeometry()
    local Origin = ViewGeo and UGCWidgetUtility.GetAbsolutePosition(ViewGeo) or nil
    local Scale = UGCWidgetUtility.GetViewportScale() or 1
    if Origin == nil or type(Scale) ~= "number" or Scale <= 0 then
        return nil
    end
    return {
        X = (Pos.X - Origin.X) / Scale,
        Y = (Pos.Y - Origin.Y) / Scale,
        W = Size.X / Scale,
        H = Size.Y / Scale,
    }
end

---把组件摆到某个控件的矩形上（左上角对齐 + 同尺寸）
---@param InOwner UWidget|nil
---@param InComp UWidget|nil
---@return boolean
function Drop.PlaceOver(InOwner, InComp)
    if InComp == nil or not UE.IsValid(InComp) then
        return false
    end
    local Rect = Drop.GetViewportRect(InOwner)
    if Rect == nil then
        return false
    end
    local V2 = UGCMathUtility.MakeVector2D
    if V2 == nil then
        return false
    end
    return pcall(function()
        InComp:SetAlignmentInViewport(V2(0.0, 0.0))
        InComp:SetDesiredSizeInViewport(V2(Rect.W, Rect.H))
        InComp:SetPositionInViewport(V2(Rect.X, Rect.Y), false)
    end)
end

---把组件扩成全屏（拖动期间用）
---@param InComp UWidget|nil
---@return boolean
function Drop.ExpandToFullscreen(InComp)
    if InComp == nil or not UE.IsValid(InComp) then
        return false
    end
    local V2 = UGCMathUtility.MakeVector2D
    local ViewSize = UGCWidgetUtility.GetViewportSize()
    if V2 == nil or ViewSize == nil then
        return false
    end
    return pcall(function()
        InComp:SetAlignmentInViewport(V2(0.0, 0.0))
        InComp:SetDesiredSizeInViewport(V2(ViewSize.X, ViewSize.Y))
        InComp:SetPositionInViewport(V2(0.0, 0.0), false)
    end)
end

---把「源 / 落点」两个组件贴回格子，并按格子可见性同步显隐。
---布局会变（切页签、滚动、道具栏进入拖放模式会重建格子），所以要反复贴。
---@param InCells table|nil
---@return number 成功贴位的组件数
function Drop.SyncCellComps(InCells)
    local Count = 0
    local Session = Drop.ActiveSession

    -- 源组件是独立 AddToViewport(32000) 的，比背包面板(10100)、GM 面板都高，
    -- 而且不受父面板显隐影响。面板关着时必须主动把它们折叠，否则会一直吃掉
    -- 格子那块区域的点击（实测表现为 GM 面板中间的按钮 / 输入框点不动）。
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    local Panel = PlayerController
        and (PlayerController.BackPackPanelInstance or PlayerController.DebugBackPackPanel)
    local bPanelVisible = false
    if Panel ~= nil and UE.IsValid(Panel) then
        local OkP, Vis = pcall(function() return Panel:IsVisible() end)
        bPanelVisible = (not OkP) or (Vis == true)
    end

    for _, Cell in ipairs(InCells or {}) do
        if Cell ~= nil and UE.IsValid(Cell) then
            -- 几何拿不到 = 格子根本没在屏幕上（父面板折叠 / 还没布局完成）。
            -- 只看 Cell:GetVisibility() 不够：父级 Collapsed 时它仍返回 Visible。
            local Rect = Drop.GetViewportRect(Cell)
            local OkVis, Vis = pcall(function() return Cell:GetVisibility() end)
            local bSelfVisible = (not OkVis)
                or (Vis ~= ESlateVisibility.Collapsed and Vis ~= ESlateVisibility.Hidden)
            -- 背包格子还要看面板是否真的开着；道具栏格子是常驻 HUD，只看自身。
            local bContainerVisible = (Cell.OwnerPanel == nil) or bPanelVisible
            local bVisible = (Rect ~= nil) and bSelfVisible and bContainerVisible

            local Src = Cell.SrcComp
            if Src ~= nil and UE.IsValid(Src) then
                -- 正在拖动的全屏源不能贴回格子，更不能折叠
                if Session == nil or Session.Comp ~= Src then
                    if Drop.PlaceOver(Cell, Src) then Count = Count + 1 end
                    pcall(function()
                        Src:SetVisibility(bVisible and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
                    end)
                end
            end

            local Dst = Cell.DropComp
            if Dst ~= nil and UE.IsValid(Dst) then
                if Drop.PlaceOver(Cell, Dst) then Count = Count + 1 end
                local bShow = Drop.DropCompsActive and bVisible and Cell ~= Drop.DropSourceCell
                pcall(function()
                    Dst:SetVisibility(bShow and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
                end)
            end
        end
    end
    return Count
end

---面板/道具栏布局变化后的统一贴位入口
---@param InCells table|nil
---@return number
function Drop.RepositionDropComps(InCells)
    return Drop.SyncCellComps(InCells)
end

---登记/注销格子
---@param InCell table|nil
function Drop.RegisterDragCell(InCell)
    if InCell == nil then
        return
    end
    for _, Cell in ipairs(Drop.Cells) do
        if Cell == InCell then
            Drop.StartPressWatcher()
            return
        end
    end
    table.insert(Drop.Cells, InCell)
    Drop.StartPressWatcher()
end

---@param InCell table|nil
function Drop.UnregisterDragCell(InCell)
    for Index = #Drop.Cells, 1, -1 do
        local Cell = Drop.Cells[Index]
        if Cell == InCell or not UE.IsValid(Cell) then
            table.remove(Drop.Cells, Index)
        end
    end
end

---当前有效的格子：登记表 + 面板/道具栏现查（热重载会清空登记表，现查兜住）
---@return table
function Drop.CollectCells()
    local List, Seen = {}, {}
    for Index = #Drop.Cells, 1, -1 do
        local Cell = Drop.Cells[Index]
        if Cell == nil or not UE.IsValid(Cell) then
            table.remove(Drop.Cells, Index)
        elseif not Seen[Cell] then
            Seen[Cell] = true
            table.insert(List, Cell)
        end
    end

    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return List
    end
    local Panel = PlayerController.BackPackPanelInstance
    if Panel ~= nil and Panel.CellWidgets ~= nil then
        for _, Cell in ipairs(Panel.CellWidgets) do
            if Cell ~= nil and UE.IsValid(Cell) and not Seen[Cell] then
                Seen[Cell] = true
                table.insert(List, Cell)
            end
        end
    end
    local Bar = PlayerController.HospitalPropBarInstance
    if Bar ~= nil and Bar.Cells ~= nil then
        for _, Cell in ipairs(Bar.Cells) do
            if Cell ~= nil and UE.IsValid(Cell) and not Seen[Cell] then
                Seen[Cell] = true
                table.insert(List, Cell)
            end
        end
    end
    return List
end

---订阅拖拽组件的回调
---引擎委托 Add(Callback, Obj)：Obj 作为回调第一个参数传入，所以这里用闭包转发
---@param InComp UUserWidget|nil
---@param InContext table
---@param InHandlers table { Started=方法名, Entered=..., Leaved=..., Success=..., Canceled=..., Clicked=... }
---@return boolean
function Drop.BindDragComponent(InComp, InContext, InHandlers)
    if InComp == nil or InContext == nil or type(InHandlers) ~= 'table' then
        return false
    end
    local Events = {
        { 'OnDragStarted', 'Started' },
        { 'OnDragEntered', 'Entered' },
        { 'OnDragLeaved', 'Leaved' },
        { 'OnDragSuccess', 'Success' },
        { 'OnDragCanceled', 'Canceled' },
        { 'OnDragClicked', 'Clicked' },
    }
    local Bound = 0
    for _, Event in ipairs(Events) do
        local Delegate = InComp[Event[1]]
        local MethodName = InHandlers[Event[2]]
        if MethodName ~= nil and type(Delegate) == 'table' and Delegate.Add ~= nil then
            local Ok = pcall(function()
                Delegate:Add(function(Ctx, InData)
                    local Method = Ctx and Ctx[MethodName]
                    if Method ~= nil then
                        return Method(Ctx, InData)
                    end
                end, InContext)
            end)
            if Ok then
                Bound = Bound + 1
            end
        end
    end
    return Bound > 0
end

---给格子建「源」组件（常驻、盖住格子、压住按钮）；已建过则复用
---@param InCell table
---@return UUserWidget|nil
function Drop.EnsureDragComponent(InCell)
    if InCell == nil or not UE.IsValid(InCell) then
        return nil
    end
    local Existing = InCell.SrcComp
    if Existing ~= nil and UE.IsValid(Existing) then
        Drop.SyncCellComps({ InCell })
        return Existing
    end

    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    local Class = Drop.GetDragComponentClass()
    if PlayerController == nil or Class == nil then
        return nil
    end
    local OkNew, Comp = pcall(function()
        return UserWidget.NewWidgetObjectBP(PlayerController, Class)
    end)
    if not OkNew or Comp == nil then
        ugcprint('[BackpackDrop] 源组件创建失败')
        return nil
    end
    pcall(function() Comp:AddToViewport(DRAG_SRC_ZORDER) end)
    local Data = (InCell.BuildDragData ~= nil and InCell:BuildDragData()) or { Kind = 'Empty' }
    -- RegisterDragDropData 只生效一次；之后数据变化用 SetData 更新
    pcall(function() Comp:RegisterDragDropData(Data, Drop.DRAG_MODE_DRAG_DROP) end)
    -- 与实测通过的形态一致：源同时开拖与开落，全屏时才能收到自己的松手事件
    -- 禁用期间新建的格子也要跟着关掉引擎拖拽，否则重建后会重新能拖
    pcall(function() Comp:SetDragEnable(not Drop.IsDragBlocked()) end)
    pcall(function() Comp:SetDropEnable(true) end)

    InCell.SrcComp = Comp
    Drop.RegisterDragCell(InCell)
    Drop.SyncCellComps({ InCell })
    return Comp
end

---给格子建「落点」组件（平时收起，拖拽期间亮出）；已建过则复用
---@param InCell table
---@return UUserWidget|nil
function Drop.EnsureDropComponent(InCell)
    if InCell == nil or not UE.IsValid(InCell) then
        return nil
    end
    local Existing = InCell.DropComp
    if Existing ~= nil and UE.IsValid(Existing) then
        return Existing
    end
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    local Class = Drop.GetDragComponentClass()
    if PlayerController == nil or Class == nil then
        return nil
    end
    local OkNew, Comp = pcall(function()
        return UserWidget.NewWidgetObjectBP(PlayerController, Class)
    end)
    if not OkNew or Comp == nil then
        ugcprint('[BackpackDrop] 落点组件创建失败')
        return nil
    end
    pcall(function() Comp:AddToViewport(DRAG_DROP_ZORDER) end)
    pcall(function() Comp:RegisterDragDropData({ Kind = 'DropTarget' }, Drop.DRAG_MODE_DROP) end)
    pcall(function() Comp:SetDropEnable(true) end)

    InCell.DropComp = Comp
    Drop.RegisterDragCell(InCell)
    Drop.SyncCellComps({ InCell })
    return Comp
end

---落点开/关（拖拽期间除源格以外全部亮出）
---@param bActive boolean
---@param InExceptCell table|nil 源格子：它自己的落点不用亮
function Drop.SetAllDropCompsActive(bActive, InExceptCell)
    Drop.DropCompsActive = (bActive == true)
    Drop.DropSourceCell = InExceptCell
    Drop.SyncCellComps(Drop.CollectCells())
    if bActive then
        -- 起拖时面板会展开道具栏并重建格子，等一帧按新几何再贴一次
        local Token = Drop.ActiveSession
        UGCTimerUtility.CreateLuaTimer(0.06, function()
            local OkM, M = pcall(UGCGameSystem.UGCRequire, 'Script.UI.Backpack.BackpackDrop')
            if OkM and M ~= nil and M.ActiveSession == Token then
                M.SyncCellComps(M.CollectCells())
            end
        end, false, 'BackPackDropSyncLater')
    end
end

---加入一条禁用原因：集合非空期间不允许起拖，已进行的会话立刻收尾
---@param InReason string 原因标识，移除时要用同一个
function Drop.AddDragBlock(InReason)
    if InReason == nil or InReason == '' then
        return
    end
    Drop.DragBlockReasons[InReason] = true
    ugcprint('[BackpackDrop] 禁用拖拽：' .. tostring(InReason))
    Drop.EndDrag()
    Drop.ApplyDragEnable(false)
end

---移除一条禁用原因：移除干净后自动恢复起拖
---@param InReason string
function Drop.RemoveDragBlock(InReason)
    if InReason == nil or Drop.DragBlockReasons[InReason] == nil then
        return
    end
    Drop.DragBlockReasons[InReason] = nil
    ugcprint('[BackpackDrop] 解除禁用：' .. tostring(InReason))
    Drop.ApplyDragEnable(true)
end

---当前是否禁用起拖（只判断原因集合，集合为空即启用）
---@return boolean
function Drop.IsDragBlocked()
    return next(Drop.DragBlockReasons) ~= nil
end

---按当前禁用状态切换所有源组件的「引擎拖拽」能力。
---只拦 PollPress 不够：源组件自身开着 drag 时，引擎会自己生成拖影跟手，
---表现为「我们的会话没起，但玩家仍然能拖」。
---@param bEnabled boolean
function Drop.ApplyDragEnable(bEnabled)
    for _, Cell in ipairs(Drop.CollectCells()) do
        local Comp = Cell.SrcComp
        if Comp ~= nil and UE.IsValid(Comp) then
            pcall(function() Comp:SetDragEnable(bEnabled == true) end)
        end
    end
end

---启动按下轮询。只用一个常驻定时器，状态挂在 PC 上（PC 不会因热重载被替换）：
---定时器每拍重新 require 取当前模块，热重载后旧定时器会自动跑到新代码，
---既不用按名字杀旧定时器（会把新建的同名定时器一起带走），也不会重复开定时器。
function Drop.StartPressWatcher()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return
    end
    -- 只认「定时器是否还活着」：热重载不会换 PC，旧定时器还跑着就不重复建；
    -- 旧定时器没了就重建，PC 上的标记只用于运行时探针观察，不参与判定。
    local OkExist, Exists = pcall(function()
        return UGCTimerUtility.IsLuaTimerExistByName('BackPackPressWatcher')
    end)
    if OkExist and Exists == true then
        return
    end
    PlayerController.BackPackPressWatcherOn = true
    UGCTimerUtility.CreateLuaTimer(PRESS_POLL, function()
        local OkM, M = pcall(UGCGameSystem.UGCRequire, 'Script.UI.Backpack.BackpackDrop')
        if OkM and M ~= nil then
            M.PollPress()
        end
    end, true, 'BackPackPressWatcher')
end

---每拍：空闲时低频贴位；一旦发现某个源组件被按下，就扩全屏开会话
function Drop.PollPress()
    Drop.PollCount = (Drop.PollCount or 0) + 1
    -- 计数同步到 PC：热重载后模块表可能有多份，从 PC 上读到的才是真正在跑的那个
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController ~= nil then
        PlayerController.BackPackPressPollCount = Drop.PollCount
    end
    if Drop.ActiveSession ~= nil then
        return
    end
    local Cells = Drop.CollectCells()
    if Drop.PollCount % SYNC_EVERY_N_POLL == 0 then
        Drop.SyncCellComps(Cells)
    end
    -- 禁用期间只跳过「起拖」，贴位与显隐同步照常跑
    if Drop.IsDragBlocked() then
        return
    end
    for _, Cell in ipairs(Cells) do
        local Comp = Cell.SrcComp
        if Comp ~= nil and UE.IsValid(Comp) and Cell.BuildDragData ~= nil then
            local OkTouch, Touch = pcall(function() return Comp.isTouching end)
            if OkTouch and Touch == true then
                Drop.BeginDragFromCell(Cell, Comp)
                return
            end
        end
    end
end

---某个源组件被按下：开会话、通知格子、亮落点（**这一步不扩全屏**）
---扩屏推迟到 OnDragStarted，见本节第 6 条：拖影起点按源组件当时的矩形算。
---@param InCell table
---@param InComp UUserWidget
function Drop.BeginDragFromCell(InCell, InComp)
    if Drop.IsDragBlocked() then
        return
    end
    local Data = InCell:BuildDragData()
    if Data == nil then
        return
    end

    local Session = { Cell = InCell, Data = Data, Comp = InComp, bExpanded = false }
    Drop.ActiveSession = Session
    Drop.ActiveDrag = Session
    pcall(function() InComp:SetData(Data) end)

    -- 先通知格子：面板可能在这一步展开道具栏并重建格子，重建完才摆落点，
    -- 否则新格子的落点组件还是收起状态，拖到道具栏会全部落空。
    if InCell.OnDragSessionStarted ~= nil then
        InCell:OnDragSessionStarted(Data)
    end
    -- 回调里清掉的只会是「上一次的残留会话」，不代表要取消本次。
    -- 早期这里直接 EndDrag + return，结果落点不亮、看门狗不建，表现为
    -- 「起拖了、松手了、什么都没发生」。重新断言本次会话后照常继续。
    if Drop.ActiveSession ~= Session then
        Drop.ActiveSession = Session
        Drop.ActiveDrag = Session
    end
    Drop.SetAllDropCompsActive(true, InCell)

    -- 看门狗：源组件停在全屏会吃掉点击，必须有兜底
    UGCTimerUtility.CreateLuaTimer(3.0, function()
        local OkM, M = pcall(UGCGameSystem.UGCRequire, 'Script.UI.Backpack.BackpackDrop')
        if OkM and M ~= nil and M.ActiveSession == Session then
            ugcprint('[BackpackDrop] 拖拽超时，强制收尾')
            M.EndDrag()
        end
    end, false, 'BackPackDragWatchdog')

    ugcprint('[BackpackDrop] 起拖：' .. tostring(Data.Name))
end

---引擎真正起拖（OnDragStarted）：拖影已经按格子几何创建完，这时才把同一个源组件
---扩成全屏跟手。早一步都会让拖影起点跑到屏幕左上角，晚一步不影响（拖拽操作已建立）。
---@return boolean 是否执行了扩屏
function Drop.OnDragStarted()
    local Session = Drop.ActiveSession
    if Session == nil or Session.bExpanded == true then
        return false
    end
    Session.bExpanded = true
    -- 确实是拖动（不是轻点）：这时才让道具栏把空槽展开成落点
    local Controller = UGCGameSystem.GetLocalPlayerController()
    local Panel = Controller and Controller.BackPackPanelInstance
    if Panel ~= nil and Panel.NotifyDragStarted ~= nil then
        pcall(function() Panel:NotifyDragStarted() end)
    end
    return Drop.ExpandToFullscreen(Session.Comp)
end

---结束拖拽：源还原成格子大小、落点收起、会话清空
function Drop.EndDrag()
    local Session = Drop.ActiveSession
    Drop.ActiveSession = nil
    Drop.ActiveDrag = nil
    -- 内部 SyncCellComps 会把源贴回格子、落点全部收起（会话已清，源不再被跳过）
    Drop.SetAllDropCompsActive(false)
    if Session ~= nil and Session.Cell ~= nil and UE.IsValid(Session.Cell)
        and Session.Cell.OnDragFinished ~= nil then
        Session.Cell:OnDragFinished()
    end
end

---落点格子已处理完落位：只清兜底标记，会话留给 EndDrag 收尾
function Drop.ClearActiveDrag()
    Drop.ActiveDrag = nil
end

---当前拖拽会话的数据，供落点回调取源信息。
---面板关着时没有面板 DragData，道具栏之间换位只能从这里读源格位。
---@return table|nil
function Drop.GetActiveDragData()
    local Session = Drop.ActiveSession
    return Session ~= nil and Session.Data or nil
end

---源组件松手：只有没落在任何格子上才会轮到这里
---@param InComp UWidget|nil
function Drop.OnSourceDragSuccess(InComp)
    if Drop.ActiveDrag == nil then
        return
    end
    -- 记下本次会话：松手后 30ms 内可能已经开始新的一次拖拽（用户连拖），
    -- 不认会话就会把新拖拽当成自己的收尾直接掐掉 ——
    -- 表现为「第一次拖不动、落点不亮也不显示禁，再拖一次才行」
    local Session = Drop.ActiveSession
    UGCTimerUtility.CreateLuaTimer(0.03, function()
        local OkM, M = pcall(UGCGameSystem.UGCRequire, 'Script.UI.Backpack.BackpackDrop')
        if not OkM or M == nil then return end
        if M.ActiveSession ~= Session then
            ugcprint('[BackpackDrop] 松手收尾跳过：当前已经是新会话')
            return
        end
        local Pending = M.ActiveDrag
        if Pending == nil then
            return
        end
        local Cell = Pending.Cell
        -- 先让格子处理落点，再 EndDrag 收尾：面板关着时场景丢弃要用 SelfDragData，
        -- 而 EndDrag → OnDragFinished → CleanDragState 会把它清空，
        -- 顺序反了会让「拖到场景松手」整段短路（判定正常但什么都不发生、也无日志）
        if Cell ~= nil and UE.IsValid(Cell) and Cell.OnDroppedOutside ~= nil then
            Cell:OnDroppedOutside()
        end
        M.EndDrag()
    end, false, 'BackPackSourceDropOutside')
end

---源组件被取消
---@param InComp UWidget|nil
function Drop.OnSourceDragCanceled(InComp)
    local Session = Drop.ActiveSession
    -- 迟到的旧源事件：当前已经在拖别的东西（连拖），不能用它把新会话收掉
    if Session ~= nil and InComp ~= nil and Session.Comp ~= nil and Session.Comp ~= InComp then
        ugcprint('[BackpackDrop] 收到旧拖拽源的取消事件，忽略')
        return
    end
    Drop.EndDrag()
    if Session ~= nil and Session.Cell ~= nil and UE.IsValid(Session.Cell)
        and Session.Cell.OnDragCanceledByEngine ~= nil then
        Session.Cell:OnDragCanceledByEngine()
    end
end

---把物品丢到场景（整个格子全丢）
---@param InData table 需要 DefineID 或 ItemID；Name/Count 只用于日志
---@return boolean
function Drop.ToScene(InData)
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil or InData == nil then
        return false
    end

    local Define = Drop.ResolveDefine(PlayerController, InData)
    if Define == nil then
        ugcprint('[BackpackDrop] 丢弃失败：拿不到物品标识')
        return false
    end

    -- 与拖影禁用态同一个引擎判定：引擎说不能丢就直接不发请求
    -- （服务端 RPC 里引擎还会再拦一次，这里只是不制造一个必然失败的往返）
    if not Drop.IsEngineDroppable(PlayerController, Define) then
        ugcprint('[BackpackDrop] 丢弃失败：引擎判定该物品不可丢弃 ' .. tostring(InData.Name))
        return false
    end

    -- 整格全丢：按当前格子里的实际数量发，不按拖拽时记下的数量
    local Count = UGCBackpackSystemV2.GetItemCountByDefineIDV2(PlayerController, Define) or 0
    if type(Count) ~= "number" or Count < 1 then
        Count = InData.Count or 1
    end

    -- 落点由引擎决定：丢弃接口会自己在玩家脚下生成拾取物，客户端不再计算地面
    ugcprint(string.format('[BackpackDrop] 丢弃到场景：%s x%d', tostring(InData.Name), Count))

    local Ok, Err = pcall(function()
        UnrealNetwork.CallUnrealRPC(PlayerController, PlayerController, 'RPC_Server_DropBackpackItem',
            Define.Type, Define.TypeSpecificID, Define.InstanceID, Count)
    end)
    if not Ok then
        ugcprint('[BackpackDrop] 请求丢弃失败：' .. tostring(Err))
        return false
    end

    -- 丢完 30s 内不再自动拾取同 ItemID 的物品，否则往前走两步又捡回来了；
    -- 期间如果自己又获得了该物品，冷却会提前解除（见 Script/utils/AutoPickGuard.lua）
    local OkGuard, Guard = pcall(UGCGameSystem.UGCRequire, 'Script.utils.AutoPickGuard')
    if OkGuard and Guard ~= nil then
        Guard.Block(Define.TypeSpecificID)
    end

    return true
end

return Drop
