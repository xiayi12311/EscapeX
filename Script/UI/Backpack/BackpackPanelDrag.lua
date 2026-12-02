local WeaponsUtil = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
local BackpackDrop = UGCGameSystem.UGCRequire('Script.UI.Backpack.BackpackDrop')
local BAR_CLASS_PATH = 'Asset/Blueprint/AI_PatientMonster/WBP_HospitalPropBar.WBP_HospitalPropBar_C'

return function(WBP_BackPackPanel)
--------------------------------------------------------------------
-- 拖拽会话（2026-11-10 改由引擎原生拖拽组件驱动）
--
-- 起拖、跟手、落点判定全部交给引擎的拖拽组件（触摸与鼠标同一套，见 BackpackDrop
-- 的「拖拽」一节）；面板这里只负责：开/收会话、记落点格子、把落点交给 ApplyDrop。
-- 不再读任何鼠标坐标，也不再自建拖影：被按下的源组件由 BackpackDrop 扩成全屏跟手。
--------------------------------------------------------------------

---开始拖拽会话（拖拽源＝背包格子或道具栏格子的组件回调）
---@param InData table 拖拽数据（Source/Name/Icon/ItemID/Key/DefineID/SlotIndex）
---@return boolean 是否成功开起会话
function WBP_BackPackPanel:BeginDrag(InData)
    if InData == nil then
        return false
    end

    -- 上一次会话可能没收到结束回调（松手被别处吃掉，或轻点只清了 BackpackDrop 那半边），
    -- 这里**不能**调 FinishDragSession：它内部的 BackpackDrop.EndDrag() 会把本次刚建好的
    -- 会话一起清掉，本次拖拽随后被静默取消（实测只有「面板起拖」日志、之后没有任何落位）。
    -- 只重置面板自己的状态；道具栏若还停在拖放模式，单独退出。
    self.DragData = nil
    self.DropTargetCell = nil
    self.HoveredCell = nil
    if self.BarInDropMode then
        self.BarInDropMode = false
        local PrevBar = self:GetPropBar()
        if PrevBar then
            PrevBar:ExitDropMode()
        end
    end

    InData.Source = InData.Source or 'Bar'
    self.DragData = InData
    self.DropTargetCell = nil
    self.HoveredCell = nil

    -- 从背包往外拖：空格等「引擎真正起拖」后再展开。
    -- 这里只是按下，轻点也会走到；提前展开会让「只选中不拖动」也画出一排空格。
    if InData.Source == 'Backpack' and self.BarInDropMode then
        -- 上一次的残留：先收回，等真正拖动再展开
        self.BarInDropMode = false
        local PrevBar = self:GetPropBar()
        if PrevBar then
            PrevBar:ExitDropMode()
        end
    end

    ugcprint('[WBP_BackPackPanel] 起拖：' .. tostring(InData.Name))
    return true
end

---引擎真正起拖（OnDragStarted）后回调：这时才把道具栏的空槽展开成落点
function WBP_BackPackPanel:NotifyDragStarted()
    if self.DragData == nil or self.DragData.Source ~= 'Backpack' then
        return
    end
    if self.BarInDropMode then
        return
    end
    local Bar = self:GetPropBar()
    if Bar == nil or not UE.IsValid(Bar) then
        return
    end
    Bar:EnterDropMode()
    self.BarInDropMode = true
    -- 重建后格子全是新的，落点组件还是收起状态：重新激活一遍，否则拖到空格会落空
    local OkMod, DropMod = pcall(UGCGameSystem.UGCRequire, 'Script.UI.Backpack.BackpackDrop')
    if OkMod and DropMod ~= nil and DropMod.SetAllDropCompsActive ~= nil then
        pcall(function() DropMod.SetAllDropCompsActive(true, nil) end)
    end
end

---丢到场景（视为从背包中丢弃，整格全丢）
---@return boolean
function WBP_BackPackPanel:DropToScene(InData)
    local Dropped = BackpackDrop.ToScene(InData)
    if not Dropped then
        return false
    end

    -- 服务端执行 + 同步回来需要时间，刷新两次兜住延迟
    local Panel = self
    local function RefreshOnce()
        if not UE.IsValid(Panel) then
            return
        end
        Panel:RefreshCurrentTab()
        local Bar = Panel:GetPropBar()
        if Bar and UE.IsValid(Bar) then
            Bar:RefreshWeapons()
        end
    end
    UGCTimerUtility.CreateLuaTimer(0.4, RefreshOnce, false, 'BackPackDropScene1')
    UGCTimerUtility.CreateLuaTimer(1.2, RefreshOnce, false, 'BackPackDropScene2')
    return true
end

---获取道具栏（物品栏）实例
---@return table|nil
function WBP_BackPackPanel:GetPropBar()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    -- 缓存可能指向已销毁的旧控件（跳关/重开 UI 后），失效就重新找
    if PlayerController and PlayerController.HospitalPropBarInstance then
        local Cached = PlayerController.HospitalPropBarInstance
        if UE.IsValid(Cached) then
            return Cached
        end
        PlayerController.HospitalPropBarInstance = nil
    end
    if self.BarClass == nil then
        self.BarClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(BAR_CLASS_PATH))
    end
    if self.BarClass == nil then
        return nil
    end
    local Bars = UGCWidgetUtility.GetAllWidgetsOfClass(self.BarClass, true)
    local Bar = Bars and Bars[1]
    if Bar and PlayerController then
        PlayerController.HospitalPropBarInstance = Bar
    end
    return Bar
end

-- 背包格子作为拖拽源已改由常驻源组件驱动（见 Construct 里的 EnsureDragComp）

---轻点/取消后清掉残留的拖拽态（只清 UI 状态，不动任何数据）
---不清的话 DragData 会留着，之后每次 hover 都被当成拖拽，点亮「落点高亮」
---而落点高亮和选中框是同一个控件，看起来就像「没选也亮了」
function WBP_BackPackPanel:AbortDrag()
    self.DragData = nil
    self.HoveredCell = nil
    self.DragTargetKind = nil
    if self.DropTargetCell ~= nil then
        pcall(function() self.DropTargetCell:SetDropHighlight(false) end)
        self.DropTargetCell = nil
    end
end

---切换落点高亮
---@param InCell WBP_BackPackCell_C|table|nil
function WBP_BackPackPanel:SetDropTarget(InCell)
    if self.DropTargetCell == InCell then
        return
    end
    local Previous = self.DropTargetCell
    if Previous then
        -- 格子可能已经被重建/销毁（道具栏拖放中会重建），不能直接调
        pcall(function() Previous:SetDropHighlight(false) end)
    end
    self.DropTargetCell = InCell
    if InCell then
        pcall(function() InCell:SetDropHighlight(true) end)
    end
end

---格子 hover 变化（拖拽中才关心）
---@param InCell WBP_BackPackCell_C
---@param bHovered boolean
function WBP_BackPackPanel:OnCellHoverChanged(InCell, bHovered)
    if self.DragData == nil or InCell == nil then
        return
    end

    -- 任何格子都能当落点：同容器（背包↔背包、道具栏↔道具栏）是换位置，跨容器是移入/移出
    -- 是否真的接受，由 BackpackDrop.ResolveDropAction 按落点类型 + 配置判定

    -- 落点由拖拽组件的 OnDragEntered/OnDragLeaved 驱动（不读坐标），
    -- hover 这条只兜底普通鼠标悬停时的高亮
    if bHovered then
        self.HoveredCell = InCell
        self:SetDropTarget(InCell)
    elseif self.HoveredCell == InCell then
        self.HoveredCell = nil
    end
end

---结束拖拽会话并收尾（落位动作由调用方在此之前算好并传入快照）
function WBP_BackPackPanel:FinishDragSession()
    -- 源组件还原成格子大小、落点收起（否则源会一直停在全屏吃点击）
    BackpackDrop.EndDrag()

    if self.DropTargetCell then
        pcall(function()
            self.DropTargetCell:SetDropHighlight(false)
        end)
    end

    self.DragData = nil
    self.DropTargetCell = nil
    self.HoveredCell = nil
    self.DragTargetKind = nil

    -- 收起道具栏的展开状态（会重建道具栏格子，所以落位前必须先给落点拍快照）
    if self.BarInDropMode then
        self.BarInDropMode = false
        local Bar = self:GetPropBar()
        if Bar then
            Bar:ExitDropMode()
        end
    end

    -- 拖拽期间被压下的刷新，松手后补一次（等服务端同步回来）
    if self.bRefreshPending then
        self.bRefreshPending = false
        local Panel = self
        UGCTimerUtility.CreateLuaTimer(0.15, function()
            if UE.IsValid(Panel) then
                Panel:PollRefresh()
            end
        end, false, 'BackPackPendingRefresh')
    end
end

---给落点格子拍快照：道具栏格子会在收尾时被重建，之后不能再问控件
---@param InCell table|nil
---@return table|nil
function WBP_BackPackPanel:SnapshotCell(InCell)
    if InCell == nil then
        return nil
    end
    return {
        bIsInventorySlot = InCell.bIsInventorySlot,
        ItemData = InCell.ItemData,
        BarSlotIndex = InCell.BarSlotIndex,
        GridIndex = InCell.GridIndex,
        bSnapshot = true,
    }
end

---拖拽源组件起拖
---@param InCell table 起拖的格子
---@param InData table|nil 组件透传的拖拽数据（就是注册时传的那张表）
function WBP_BackPackPanel:OnCellDragStarted(InCell, InData)
    if InCell == nil or InData == nil then
        return
    end
    self:BeginDrag({
        Source = InData.Source or 'Backpack',
        Kind = InData.Kind,
        Name = InData.Name,
        Icon = InData.Icon,
        ItemID = InData.ItemID,
        Key = InData.Key,
        DefineID = InData.DefineID,
        SlotName = InData.SlotName,
        SlotIndex = InData.SlotIndex,
    })
    self:SetDropTarget(InCell)
end

---道具栏格子起拖（面板开着时由道具栏格子的组件回调进入）
---@param InSource table 道具栏格子
---@param InData table 道具栏格子给的拖拽数据（已带 Source='Bar'/Key/DefineID/SlotIndex）
---@return boolean 是否成功开起会话
function WBP_BackPackPanel:OnBarDragStarted(InSource, InData)
    if InData == nil then
        return false
    end
    return self:BeginDrag(InData)
end

---指针进入某个格子：点亮边框 + 记落点
function WBP_BackPackPanel:OnCellDragEntered(InCell, InData)
    if self.DragData == nil then
        return
    end
    self.HoveredCell = InCell
    self:SetDropTarget(InCell)
end

---指针离开某个格子
function WBP_BackPackPanel:OnCellDragLeaved(InCell, InData)
    if self.DragData == nil then
        return
    end
    if self.HoveredCell == InCell then
        self.HoveredCell = nil
    end
    if self.DropTargetCell == InCell then
        self:SetDropTarget(nil)
    end
end

---在某个格子上松手：唯一落位入口（规则表仍由 BackpackDrop.ResolveDropAction 决定）
function WBP_BackPackPanel:OnCellDragSuccess(InCell, InData)
    local Data = self.DragData
    if Data == nil or InCell == nil then
        self:FinishDragSession()
        return
    end

    local Snapshot = self:SnapshotCell(InCell)
    local Kind = BackpackDrop.GetCellContainer(Snapshot)
    if not BackpackDrop.CanDropTo(Data, Kind, Snapshot) then
        ugcprint('[WBP_BackPackPanel] 该物品不能放到这里，取消：' .. tostring(Data.Name))
        self:FinishDragSession()
        return
    end

    self:FinishDragSession()
    self:ApplyDrop(Data, Snapshot)
end

---拖拽被取消（松手在无效位置）：什么都不做
function WBP_BackPackPanel:OnCellDragCanceled(InCell, InData)
    if self.DragData == nil then
        return
    end
    ugcprint('[WBP_BackPackPanel] 拖拽取消：' .. tostring(self.DragData.Name))
    self:FinishDragSession()
end

---在场景丢弃层上松手：丢到地上（可丢性仍以引擎 CanDropItemV2 为准）
function WBP_BackPackPanel:OnSceneDropSuccess(InData)
    local Data = self.DragData
    if Data == nil then
        return
    end
    if not BackpackDrop.CanDropTo(Data, 'Scene', nil) then
        ugcprint('[WBP_BackPackPanel] 引擎判定该物品不可丢弃，取消：' .. tostring(Data.Name))
        self:FinishDragSession()
        return
    end
    self:FinishDragSession()
    self:DropToScene(Data)
end

---落位后刷新：服务端执行 + 同步回客户端需要时间，刷两次兜住延迟
---@param InTag string 日志标记（哪条落位路径）
function WBP_BackPackPanel:ScheduleDropRefresh(InTag)
    local Panel = self
    local function RefreshOnce()
        if not UE.IsValid(Panel) then
            return
        end
        Panel:RefreshCurrentTab()
        local Bar = Panel:GetPropBar()
        if Bar and UE.IsValid(Bar) then
            Bar:RefreshWeapons()
        end
        ugcprint('[WBP_BackPackPanel] 落位后刷新（' .. tostring(InTag) .. '）')
    end
    UGCTimerUtility.CreateLuaTimer(0.5, RefreshOnce, false, 'BackPackDropRefresh1')
    UGCTimerUtility.CreateLuaTimer(1.4, RefreshOnce, false, 'BackPackDropRefresh2')
end

---执行落位：做什么完全由 BackpackDrop.ResolveDropAction 的规则表决定
---（起点容器 / 起点物品标签 / 落点容器 / 落点是否为空 / 落点物品标签，见该函数上方注释）
---这里只负责把动作翻译成 UI 重排或服务端 RPC，不再自己判「能不能放」
---@param InData table
---@param InCell table|nil 落点格子（nil = 场景）
function WBP_BackPackPanel:ApplyDrop(InData, InCell)
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if InData == nil or PlayerController == nil then
        return
    end

    local CellKind = BackpackDrop.GetCellContainer(InCell)
    local Decision = BackpackDrop.ResolveDropAction(InData, CellKind, InCell)
    local Action = Decision.Action
    if Action == 'Reject' then
        ugcprint('[WBP_BackPackPanel] 落位被拒：' .. tostring(InData.Name)
            .. ' 原因=' .. tostring(Decision.Reason))
        return
    end

    local TargetData = (InCell ~= nil) and InCell.ItemData or nil
    local TargetIndex = (InCell ~= nil) and tonumber(InCell.BarSlotIndex) or nil
    -- 落点格的槽位名：服务端只认这个，格位序号纯属本地显示
    local TargetSlotName = (InCell ~= nil) and InCell.BarSlotName or nil

    ----------------------------------------------------------------
    -- 1) 背包 → 背包：只改显示顺序（引擎没有格子顺序接口）
    ----------------------------------------------------------------
    if Action == 'ReorderBackpack' then
        local KeyA = self:GetOrderKey(InData)
        if KeyA == nil then
            return
        end
        if TargetData == nil then
            local GridIndex = (InCell ~= nil) and tonumber(InCell.GridIndex) or nil
            if GridIndex ~= nil and self:MoveOrderTo(KeyA, GridIndex) then
                ugcprint('[WBP_BackPackPanel] 背包内移动：' .. tostring(InData.Name) .. ' → 第' .. tostring(GridIndex) .. '格')
                self:RefreshCurrentTab()
            end
            return
        end
        local KeyB = self:GetOrderKey(TargetData)
        if KeyB == nil or KeyB == KeyA then
            return
        end
        if self:SwapOrder(KeyA, KeyB) then
            ugcprint('[WBP_BackPackPanel] 背包内换位：' .. tostring(InData.Name) .. ' ↔ ' .. tostring(TargetData.Name))
            self:RefreshCurrentTab()
        end
        return
    end

    ----------------------------------------------------------------
    -- 2) 道具栏 → 道具栏：只改显示顺序（服务端名单顺序不动，无网络往返）
    ----------------------------------------------------------------
    if Action == 'ReorderBar' then
        local FromIndex = tonumber(InData.SlotIndex) or 0
        if TargetIndex == nil or FromIndex <= 0 or TargetIndex == FromIndex then
            return
        end
        local Bar = self:GetPropBar()
        if Bar == nil then
            return
        end
        if Bar:SwapBarSlots(FromIndex, TargetIndex) then
            ugcprint('[WBP_BackPackPanel] 道具栏换位（UI）：' .. tostring(FromIndex) .. ' ↔ ' .. tostring(TargetIndex))
            Bar:RefreshWeapons()
            -- 落点高亮与选中框共用同一个控件，落位后按手持重刷一次，避免装备中的那格丢框
            if Bar.RefreshSelection ~= nil then
                pcall(function() Bar:RefreshSelection() end)
            end
        else
            ugcprint('[WBP_BackPackPanel] 道具栏换位失败：格位不合法 ' .. tostring(FromIndex) .. ' / ' .. tostring(TargetIndex))
        end
        return
    end

    ----------------------------------------------------------------
    -- 3) 背包 → 道具栏：武器装备、其它物品放入该格（落点非空则顶掉它，由服务端处理）
    ----------------------------------------------------------------
    if Action == 'EquipToBar' or Action == 'PutItemToBar' then
        local Define = InData.DefineID
        if Define == nil then
            return
        end
        local SwapKey = Decision.SwapKey
        if Action == 'EquipToBar' then
            ugcprint('[WBP_BackPackPanel] 装备武器：' .. tostring(InData.Name)
                .. (SwapKey ~= nil and (' 换下 ' .. tostring(TargetData and TargetData.Name)) or ''))
            local Ok, Err = pcall(function()
                UnrealNetwork.CallUnrealRPC(PlayerController, PlayerController, 'RPC_Server_EquipBackpackSlot',
                    TargetSlotName or '', Define.Type, Define.TypeSpecificID, Define.InstanceID, SwapKey)
            end)
            if not Ok then
                ugcprint('[WBP_BackPackPanel] 请求装备失败：' .. tostring(Err))
            end
        else
            ugcprint('[WBP_BackPackPanel] 放进道具栏：' .. tostring(InData.Name) .. ' slot=' .. tostring(TargetSlotName))
            local Ok, Err = pcall(function()
                UnrealNetwork.CallUnrealRPC(PlayerController, PlayerController, 'RPC_Server_PutItemToPropBarSlot',
                    Define.Type, Define.TypeSpecificID, Define.InstanceID, TargetSlotName or 0, SwapKey)
            end)
            if not Ok then
                ugcprint('[WBP_BackPackPanel] 请求放入道具栏失败：' .. tostring(Err))
            end
        end

        -- 新进道具栏的那件在本地显示顺序里登记到「拖到的那一格」，否则会排到末尾
        local Bar = self:GetPropBar()
        if Bar ~= nil and TargetIndex ~= nil then
            local EntryKey = InData.Key or WeaponsUtil.Key(Define)
            pcall(function() Bar:PlaceEntryKey(EntryKey, TargetIndex) end)
        end

        -- 拖到哪一格就自动选中哪一格：落位时客户端明确知道目标格位，
        -- 不用等 RefreshSelection 拿 currentKey 去猜（引擎装备会换实例 ID，猜不中）。
        if Bar ~= nil and UE.IsValid(Bar) and Bar.SelectDroppedSlot ~= nil then
            pcall(function() Bar:SelectDroppedSlot(TargetSlotName, InData.Key) end)
        end

        self:ScheduleDropRefresh('背包→道具栏')
        return
    end

    ----------------------------------------------------------------
    -- 4) 道具栏 → 背包：与落点武器交换，或直接收进背包
    ----------------------------------------------------------------
    if Action == 'SwapBarWithBag' then
        local TargetDefine = (TargetData ~= nil) and TargetData.DefineID or nil
        if TargetDefine == nil then
            return
        end
        ugcprint('[WBP_BackPackPanel] 交换：' .. tostring(InData.Name) .. ' 收进背包，'
            .. tostring(TargetData.Name) .. ' 进道具栏并装备')
        local OkSwap, ErrSwap = pcall(function()
            UnrealNetwork.CallUnrealRPC(PlayerController, PlayerController, 'RPC_Server_EquipBackpackSlot',
                TargetSlotName or '', TargetDefine.Type, TargetDefine.TypeSpecificID, TargetDefine.InstanceID, InData.Key)
        end)
        if not OkSwap then
            ugcprint('[WBP_BackPackPanel] 请求交换失败：' .. tostring(ErrSwap))
        end
        self:ScheduleDropRefresh('道具栏→背包 交换')
        return
    end

    if Action == 'UnequipToBag' then
        ugcprint('[WBP_BackPackPanel] 收进背包：' .. tostring(InData.Name) .. ' slot=' .. tostring(InData.SlotName))
        local Ok, Err = pcall(function()
            UnrealNetwork.CallUnrealRPC(PlayerController, PlayerController, 'RPC_Server_UnEquipBackpackSlot',
                InData.SlotName or '', InData.Key)
        end)
        if not Ok then
            ugcprint('[WBP_BackPackPanel] 请求卸下失败：' .. tostring(Err))
        end
        self:ScheduleDropRefresh('道具栏→背包')
        return
    end

    if Action == 'DropToScene' then
        self:DropToScene(InData)
        return
    end

    ugcprint('[WBP_BackPackPanel] 未处理的落位动作：' .. tostring(Action))
end
end
