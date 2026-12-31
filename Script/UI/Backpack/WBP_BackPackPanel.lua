---@class WBP_BackPackPanel_C:UUserWidget
---@field Button_Close UButton
---@field Button_Drop UButton
---@field Button_Expand UButton
---@field Button_TabBook UButton
---@field Button_TabItem UButton
---@field CanvasPanel_0 UCanvasPanel
---@field CanvasPanel_Detail UCanvasPanel
---@field CanvasPanel_Panel UCanvasPanel
---@field CP_Root UCanvasPanel
---@field Image_8 UImage
---@field Image_10 UImage
---@field Image_11 UImage
---@field Image_12 UImage
---@field Image_13 UImage
---@field Image_14 UImage
---@field Image_Bg UImage
---@field Image_CloseBg UImage
---@field Image_DetailIcon UImage
---@field Image_DropBg UImage
---@field Image_ExpandBg UImage
---@field Image_HintBg UImage
---@field Image_icon UImage
---@field Image_TabBookBg UImage
---@field Image_TabItemBg UImage
---@field Scale_Viewport UScaleBox
---@field ScrollBox_Items UScrollBox
---@field Size_Design USizeBox
---@field Text_Attr UTextBlock
---@field Text_Capacity UTextBlock
---@field Text_Close UTextBlock
---@field Text_DetailName UTextBlock
---@field Text_Drop UTextBlock
---@field Text_Expand UTextBlock
---@field Text_Footer UTextBlock
---@field Text_Hint UTextBlock
---@field Text_Status UTextBlock
---@field Text_TabBook UTextBlock
---@field Text_TabItem UTextBlock
---@field Text_Title UTextBlock
---@field WrapBox_Grid UWrapBox
--Edit Below--
local InventoryConfig = UGCGameSystem.UGCRequire("Script.Gameplay.Inventory.InventoryConfig")
local WBP_BackPackPanel = { bInitDoOnce = false }

local CELL_CLASS_PATH = 'Asset/UI/Backpack/WBP_BackPackCell.WBP_BackPackCell_C'
-- 道具栏（物品栏）控件：拖背包物品时要把它的所有槽位展开出来
-- 拖影控件（跟手的小方块）
-- 格子间距由 WrapBox 的 InnerSlotPadding(12,12) 负责，这里不要再加，否则列数会被挤成 3 列
local CELL_PADDING = { Left = 0, Top = 0, Right = 0, Bottom = 0 }

local COLOR_BADGE_DONE = { R = 0.42, G = 0.86, B = 0.52, A = 1 }
local COLOR_BADGE_LOCK = { R = 0.55, G = 0.62, B = 0.70, A = 1 }
local COLOR_TAB_ACTIVE = { R = 0.145, G = 0.420, B = 0.760, A = 1 }
local COLOR_TAB_IDLE = { R = 0.075, G = 0.115, B = 0.170, A = 1 }
local COLOR_TEXT_ON = { R = 1.00, G = 1.00, B = 1.00, A = 1 }
local COLOR_TEXT_OFF = { R = 0.78, G = 0.84, B = 0.92, A = 1 }

-- 备用燃料只从背包界面隐藏，仍保留在原生库存中供喷火器换弹。
local HIDDEN_ITEM_IDS = { [831309001] = true }
-- 单次最多创建的格子数（超出部分后续做分页）
local MAX_SLOT_NUM = 80
-- 背包基础格数：策划案里背包 8 格起（扩容后 10/12/14/16），空格子要显示出来
local BAG_BASE_CAPACITY = InventoryConfig.BackpackCells
-- 藏书页格子数
local BOOK_SLOT_NUM = 4

local TAB_ITEM = 1
local TAB_BOOK = 2

local QUALITY_NAMES = { [1] = '普通', [2] = '精良', [3] = '稀有', [4] = '史诗', [5] = '传说' }

-- 拖拽改由引擎原生拖拽组件驱动（见 BackpackDrop 的「引擎原生拖拽组件」节）：
-- 起拖阈值、鼠标轮询间隔、拖出 UI 的帧数确认这些基于坐标的常量与 GetMouseXY 一并删除

-- 藏书页目前仍是静态数据（书籍系统还没接）
local STATIC_BOOKS = {
    { Name = '伤寒杂病论', IsBook = true, Badge = '已合成', Done = true,
      Attr = '上下册已合成\nSAN 上限合计 +20\n本局持续生效\n不占用背包格子', Status = '已生效' },
    { Name = '五禽戏图谱', IsBook = true, Badge = '未集齐',
      Attr = '尚未集齐\n集齐上下册后自动合成', Hint = '还缺 1 册' },
    { Name = '正骨心法',   IsBook = true, Badge = '未集齐',
      Attr = '尚未集齐\n集齐上下册后自动合成', Hint = '还缺 2 册' },
    { Name = '武备手记',   IsBook = true, Badge = '未集齐',
      Attr = '尚未集齐\n集齐上下册后自动合成', Hint = '还缺 2 册' },
}

WBP_BackPackPanel.CellWidgets = {}
WBP_BackPackPanel.CurrentTab = TAB_ITEM
WBP_BackPackPanel.SelectedCell = nil
-- 版本标记：用于确认运行中的面板是不是最新代码（热重载在这个项目里读缓存，重建后看日志即可）
WBP_BackPackPanel.BUILD = 'v13-dropfront'
-- 当前打开的面板实例：道具栏格子拖拽时通过它落位
WBP_BackPackPanel.Active = nil

function WBP_BackPackPanel:Construct()
    ugcprint('[WBP_BackPackPanel] Construct BUILD=' .. tostring(WBP_BackPackPanel.BUILD))
    self.CellWidgets = {}
    self.CurrentTab = TAB_ITEM
    self.SelectedCell = nil
    self.DragData = nil
    self.DropTargetCell = nil
    WBP_BackPackPanel.Active = self

    -- 挂在 PlayerController 上：跨模块取实例不依赖 require 缓存（热重载后 require 可能拿到旧表）
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController then
        LocalController.BackPackPanelInstance = self
    end

    self:InitEvents()
    self:BindDataEvents()
    self:SwitchTab(TAB_ITEM)
    self:StartAutoRefresh()

    -- 静态阶段：创建即显示，方便在 PIE 里看效果
    self:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
end

function WBP_BackPackPanel:Destruct()
    if WBP_BackPackPanel.Active == self then
        WBP_BackPackPanel.Active = nil
    end
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController and LocalController.BackPackPanelInstance == self then
        LocalController.BackPackPanelInstance = nil
    end
    self:FinishDragSession()
    self:StopAutoRefresh()
    self.Button_TabItem.OnClicked:Remove(self.OnTabItemClicked, self)
    self.Button_TabBook.OnClicked:Remove(self.OnTabBookClicked, self)
    self.Button_Close.OnClicked:Remove(self.OnCloseClicked, self)
    self.Button_Expand.OnClicked:Remove(self.OnExpandClicked, self)
    self.Button_Drop.OnClicked:Remove(self.OnDropClicked, self)
    self:UnbindDataEvents()
    self.CellWidgets = {}
    self.SelectedCell = nil
end

function WBP_BackPackPanel:InitEvents()
    self.Button_TabItem.OnClicked:Add(self.OnTabItemClicked, self)
    self.Button_TabBook.OnClicked:Add(self.OnTabBookClicked, self)
    self.Button_Close.OnClicked:Add(self.OnCloseClicked, self)
    self.Button_Expand.OnClicked:Add(self.OnExpandClicked, self)
    self.Button_Drop.OnClicked:Add(self.OnDropClicked, self)
end

---订阅物品变化，避免面板开着时数据不刷新
function WBP_BackPackPanel:BindDataEvents()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return
    end

    -- 新增物品（拾取/获得）：项目里已有的通知委托
    if PlayerController.IAddNewItemNumDelegate then
        PlayerController.IAddNewItemNumDelegate:Add(self.OnItemDataChanged, self)
    end

    -- 道具栏容量等属性同步到位：背包要跟着重新划分归属
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState and UE.IsValid(PlayerState) and PlayerState.PropBarUpdateDelegate then
        PlayerState.PropBarUpdateDelegate:Add(self.OnItemDataChanged, self)
    end

    local BackpackComponent = UGCBackpackSystemV2.GetBackpackComponentV2(PlayerController)
    if BackpackComponent == nil then
        return
    end

    -- 装备/卸下
    if BackpackComponent.ItemEquippedChangeDelegate then
        BackpackComponent.ItemEquippedChangeDelegate:Add(self.OnItemDataChanged, self)
    end
    -- 背包内容变化：装弹/开火消耗/丢弃都会走这里
    -- （只有这一条能让“空枪装弹后背包子弹数变少”实时反映出来）
    if BackpackComponent.ItemChangeDelegateV2 then
        BackpackComponent.ItemChangeDelegateV2:Add(self.OnItemDataChanged, self)
    end
    if BackpackComponent.ItemAttachParentChangeDelegateV2 then
        BackpackComponent.ItemAttachParentChangeDelegateV2:Add(self.OnItemDataChanged, self)
    end
end

function WBP_BackPackPanel:UnbindDataEvents()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return
    end

    if PlayerController.IAddNewItemNumDelegate then
        PlayerController.IAddNewItemNumDelegate:Remove(self.OnItemDataChanged, self)
    end

    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState and UE.IsValid(PlayerState) and PlayerState.PropBarUpdateDelegate then
        PlayerState.PropBarUpdateDelegate:Remove(self.OnItemDataChanged, self)
    end

    local BackpackComponent = UGCBackpackSystemV2.GetBackpackComponentV2(PlayerController)
    if BackpackComponent == nil then
        return
    end
    if BackpackComponent.ItemEquippedChangeDelegate then
        BackpackComponent.ItemEquippedChangeDelegate:Remove(self.OnItemDataChanged, self)
    end
    if BackpackComponent.ItemChangeDelegateV2 then
        BackpackComponent.ItemChangeDelegateV2:Remove(self.OnItemDataChanged, self)
    end
    if BackpackComponent.ItemAttachParentChangeDelegateV2 then
        BackpackComponent.ItemAttachParentChangeDelegateV2:Remove(self.OnItemDataChanged, self)
    end
end

function WBP_BackPackPanel:OnItemDataChanged()
    if self.DragData ~= nil then
        -- 拖拽中重建网格会把落点/hover 打乱，等拖拽结束再刷
        self.bRefreshPending = true
        return
    end
    if self:GetVisibility() ~= ESlateVisibility.Collapsed then
        self:RefreshCurrentTab()
    end
end

---读取真实背包物品
---仅显示未占快捷栏、也未附加到其他物品的实例。
---@return table 物品数据列表
local WeaponsUtil = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
local BackpackDrop = UGCGameSystem.UGCRequire('Script.UI.Backpack.BackpackDrop')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')

function WBP_BackPackPanel:CollectItems()
    local Result = {}
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return Result
    end

    local DefineIDs = UGCBackpackSystemV2.GetAllItemDefineIDsV2(PlayerController)
    if DefineIDs == nil then
        return Result
    end

    for _, DefineID in ipairs(DefineIDs) do
        local ItemID = DefineID.TypeSpecificID
        if HIDDEN_ITEM_IDS[ItemID] == nil then
            -- 引擎数组元素是临时结构体视图，必须当场把标量取出来，不能把它存进 table
            local Define = {
                Type = DefineID.Type,
                TypeSpecificID = DefineID.TypeSpecificID,
                InstanceID = DefineID.InstanceID,
            }

            local WeaponKey = WeaponsUtil.Key(Define)
            -- 枚举背包实例时引擎也会返回武器的子配件，不能只判断快捷栏槽位。
            local bShow = not UGCItemSystemV2.GetAttachTargetItem(DefineID)
                and WeaponsUtil.GetItemSlotName(PlayerController, ItemID, Define.InstanceID) == nil

            if bShow then
                local Count = UGCBackpackSystemV2.GetItemCountByDefineIDV2(PlayerController, DefineID)
                if Count and Count > 0 then
                    table.insert(Result, {
                        DefineID = Define,
                        WeaponKey = WeaponKey,
                        ItemID = ItemID,
                        Name = UGCItemSystemV2.GetItemNameV2(ItemID),
                        Count = Count,
                        Quality = UGCItemSystemV2.GetItemQualityV2(ItemID),
                        Icon = UGCItemSystemV2.GetItemIconTextureV2(ItemID),
                    })
                end
            end
        end
    end

    -- 品质高的在前，同品质按物品 ID 排，避免每次刷新顺序抖动
    table.sort(Result, function(A, B)
        local QualityA = A.Quality or 0
        local QualityB = B.Quality or 0
        if QualityA ~= QualityB then
            return QualityA > QualityB
        end
        return (A.ItemID or 0) < (B.ItemID or 0)
    end)

    -- 玩家拖拽换过位置的，按那份自定义顺序排在前面
    return self:ApplyCustomOrder(Result)
end

---物品在「自定义显示顺序」里的键（实例级；没有实例就退回物品ID）
---引擎没有背包格子换位接口，背包内的拖拽交换只能落在这一层（仅本地，重进关卡恢复引擎顺序）
---@param InData table|nil
---@return string|nil
function WBP_BackPackPanel:GetOrderKey(InData)
    if InData == nil then
        return nil
    end
    if InData.DefineID ~= nil then
        local Key = WeaponsUtil.Key(InData.DefineID)
        if Key ~= nil then
            return Key
        end
    end
    if InData.ItemID ~= nil then
        return 'I:' .. tostring(InData.ItemID)
    end
    return nil
end

---按自定义顺序重排（未登记过的物品保持原先后，追加到末尾），顺手清掉已不在背包的键
---@param InList table
---@return table
function WBP_BackPackPanel:ApplyCustomOrder(InList)
    local Order = self.BackpackOrder
    if type(Order) ~= "table" or #Order == 0 then
        return InList
    end

    local Rank = {}
    for Index, Key in ipairs(Order) do
        Rank[Key] = Index
    end

    local Registered, Rest = {}, {}
    for _, Item in ipairs(InList) do
        local Key = self:GetOrderKey(Item)
        if Key ~= nil and Rank[Key] ~= nil then
            table.insert(Registered, { Item = Item, Rank = Rank[Key] })
        else
            table.insert(Rest, Item)
        end
    end
    table.sort(Registered, function(A, B) return A.Rank < B.Rank end)

    local Result = {}
    local Alive = {}
    for _, Entry in ipairs(Registered) do
        table.insert(Result, Entry.Item)
        Alive[self:GetOrderKey(Entry.Item)] = true
    end
    for _, Item in ipairs(Rest) do
        table.insert(Result, Item)
        Alive[self:GetOrderKey(Item)] = true
    end

    for Index = #Order, 1, -1 do
        if Alive[Order[Index]] == nil then
            table.remove(Order, Index)
        end
    end
    return Result
end

---把当前显示顺序整体登记一遍（第一次换位时用）
---@return table 登记后的顺序表
function WBP_BackPackPanel:CaptureOrder()
    local Order = {}
    for _, Item in ipairs(self:CollectItems()) do
        local Key = self:GetOrderKey(Item)
        if Key ~= nil then
            table.insert(Order, Key)
        end
    end
    self.BackpackOrder = Order
    return Order
end

---交换两件物品的显示位置
---@param KeyA string
---@param KeyB string
---@return boolean
function WBP_BackPackPanel:SwapOrder(KeyA, KeyB)
    local Order = self.BackpackOrder
    if type(Order) ~= "table" then
        Order = self:CaptureOrder()
    end

    local IdxA, IdxB = nil, nil
    for Index, Key in ipairs(Order) do
        if Key == KeyA then IdxA = Index end
        if Key == KeyB then IdxB = Index end
    end
    if IdxA == nil or IdxB == nil then
        -- 有一件还没登记过：整体重登一遍再找
        Order = self:CaptureOrder()
        for Index, Key in ipairs(Order) do
            if Key == KeyA then IdxA = Index end
            if Key == KeyB then IdxB = Index end
        end
    end
    if IdxA == nil or IdxB == nil then
        return false
    end
    Order[IdxA], Order[IdxB] = Order[IdxB], Order[IdxA]
    return true
end

---把一件物品移到指定显示序号（拖到空格子上用；序号从 1 开始，越界就贴到末尾）
---@param Key string
---@param TargetIndex number
---@return boolean
function WBP_BackPackPanel:MoveOrderTo(Key, TargetIndex)
    if Key == nil then
        return false
    end

    local Order = self.BackpackOrder
    if type(Order) ~= "table" then
        Order = self:CaptureOrder()
    end

    local From = nil
    for Index, Value in ipairs(Order) do
        if Value == Key then
            From = Index
            break
        end
    end
    if From == nil then
        -- 还没登记过：整体重登一遍再找
        Order = self:CaptureOrder()
        for Index, Value in ipairs(Order) do
            if Value == Key then
                From = Index
                break
            end
        end
    end
    if From == nil then
        return false
    end

    table.remove(Order, From)
    local To = math.floor(tonumber(TargetIndex) or 0)
    if To < 1 then
        To = 1
    end
    if To > #Order + 1 then
        To = #Order + 1
    end
    table.insert(Order, To, Key)
    return true
end


---藏书页数据（暂为静态）
function WBP_BackPackPanel:CollectBooks()
    return STATIC_BOOKS
end

---当前页数据、格子数与容量文案
function WBP_BackPackPanel:GetCurrentList()
    if self.CurrentTab == TAB_BOOK then
        return self:CollectBooks(), BOOK_SLOT_NUM, #STATIC_BOOKS, BOOK_SLOT_NUM
    end

    local Items = self:CollectItems()
    -- 背包格数取 PlayerState.MaxBackpackCount（不含道具栏那几格），配置缺失才回落到常量
    local Capacity = BAG_BASE_CAPACITY
    local LocalPlayerState = UGCGameSystem.GetLocalPlayerState()
    if LocalPlayerState and type(LocalPlayerState.MaxBackpackCount) == "number"
        and LocalPlayerState.MaxBackpackCount > 0 then
        Capacity = LocalPlayerState.MaxBackpackCount
    end
    -- 背包至少显示 Capacity 格（空格显示 +），物品超出就跟着长
    local SlotNum = math.max(#Items, Capacity)
    SlotNum = math.min(SlotNum, MAX_SLOT_NUM)
    return Items, SlotNum, #Items, SlotNum
end

---切换标签页
---@param InTab number TAB_ITEM | TAB_BOOK
function WBP_BackPackPanel:SwitchTab(InTab)
    self.CurrentTab = InTab
    self.SelectedCell = nil

    local bItem = (InTab == TAB_ITEM)
    -- 底色画在 Image 上：新建 Button 的引擎默认样式贴图在这个构建里缺失，会渲染成洋红
    self.Image_TabItemBg:SetColorAndOpacity(bItem and COLOR_TAB_ACTIVE or COLOR_TAB_IDLE)
    self.Text_TabItem:SetColorAndOpacity({ SpecifiedColor = bItem and COLOR_TEXT_ON or COLOR_TEXT_OFF, ColorUseRule = 0 })
    self.Image_TabBookBg:SetColorAndOpacity(bItem and COLOR_TAB_IDLE or COLOR_TAB_ACTIVE)
    self.Text_TabBook:SetColorAndOpacity({ SpecifiedColor = bItem and COLOR_TEXT_OFF or COLOR_TEXT_ON, ColorUseRule = 0 })

    -- 藏书页没有扩容入口
    self.Image_ExpandBg:SetVisibility(bItem and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    self.Button_Expand:SetVisibility(bItem and ESlateVisibility.Visible or ESlateVisibility.Collapsed)

    self:RefreshCurrentTab()
end

---稳定的物品标识（用于刷新前后保持选中）
---@param InData table|nil
---@return string|nil
function WBP_BackPackPanel:GetItemKey(InData)
    if InData == nil then
        return nil
    end
    if InData.Name and InData.ItemID == nil then
        return 'B:' .. tostring(InData.Name)
    end
    if InData.WeaponKey then
        return 'W:' .. tostring(InData.WeaponKey)
    end
    return 'I:' .. tostring(InData.ItemID)
end

---列表签名：物品/数量有任何变化就返回新串，用来判断要不要重建网格
---@param InList table
---@return string
function WBP_BackPackPanel:BuildSignature(InList)
    local Parts = {}
    for _, Item in ipairs(InList or {}) do
        table.insert(Parts, tostring(self:GetItemKey(Item)) .. '=' .. tostring(Item.Count or 1))
    end
    return table.concat(Parts, '|')
end

---按当前页重建列表与详情
function WBP_BackPackPanel:RefreshCurrentTab()
    -- 拖拽进行中不重建网格：BuildGrid 会销毁正在被按/跟手的源组件，
    -- 引擎拿不到拖拽源就不再起拖（表现为第一次拖不动、再拖一次才行）。
    -- GridSignature 不更新，拖拽结束后的一次刷新会补建。
    local OkDrop, Drop = pcall(function()
        return UGCGameSystem.UGCRequire('Script.UI.Backpack.BackpackDrop')
    end)
    if OkDrop and Drop ~= nil and Drop.ActiveSession ~= nil then
        return
    end

    local List, SlotNum, Used, Capacity = self:GetCurrentList()
    -- 重建前记住选中项：装弹/拾取之类的后台刷新不该把详情面板清空
    local PrevKey = self:GetItemKey(self.SelectedCell and self.SelectedCell.ItemData)

    self.Text_Capacity:SetText(string.format('%d/%d', Used or #List, Capacity or SlotNum))
    if self.CurrentTab == TAB_BOOK then
        self.Text_Footer:SetText('已合成 1 套 · 本局有效')
    else
        self.Text_Footer:SetText('未成套书籍占用背包，集齐后自动归档。')
    end

    self:BuildGrid(List, SlotNum)
    self.GridSignature = self:BuildSignature(List)

    self.SelectedCell = nil
    self:RefreshDetail(nil)

    if PrevKey ~= nil then
        for _, GridCell in ipairs(self.CellWidgets) do
            if GridCell.ItemData ~= nil and self:GetItemKey(GridCell.ItemData) == PrevKey then
                self.SelectedCell = GridCell
                GridCell:SetSelected(true)
                self:RefreshDetail(GridCell.ItemData)
                break
            end
        end
    end
end

--------------------------------------------------------------------
-- 自动刷新：委托不一定每次都回调（装弹/消耗走的是库存内部变更），
-- 再加一层轻量轮询兜底：只在签名变化时才重建网格
--------------------------------------------------------------------
local REFRESH_TICK = 0.5

function WBP_BackPackPanel:StartAutoRefresh()
    if self.RefreshTimer ~= nil then
        return
    end
    self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(REFRESH_TICK, function()
        if not UE.IsValid(self) then
            return
        end
        self:PollRefresh()
    end, true, 'BackPackAutoRefresh')
end

function WBP_BackPackPanel:StopAutoRefresh()
    if self.RefreshTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
        self.RefreshTimer = nil
    end
end

---轮询：拖拽中/收起时跳过，签名没变就不动
function WBP_BackPackPanel:PollRefresh()
    if self.DragData ~= nil then
        self.bRefreshPending = true
        return
    end
    if self:GetVisibility() == ESlateVisibility.Collapsed then
        return
    end

    -- 落点组件挂在视口上，布局变化后要贴回格子
    BackpackDrop.RepositionDropComps(self.CellWidgets)

    local List = (self.CurrentTab == TAB_BOOK) and self:CollectBooks() or self:CollectItems()
    local Signature = self:BuildSignature(List)
    if Signature == self.GridSignature then
        return
    end
    ugcprint('[WBP_BackPackPanel] 自动刷新（内容变化）：' .. tostring(Signature))
    self:RefreshCurrentTab()
end

---重建网格
function WBP_BackPackPanel:BuildGrid(InList, InSlotNum)
    if self.WrapBox_Grid == nil then
        return
    end

    if self.CellClass == nil then
        self.CellClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(CELL_CLASS_PATH))
    end
    local CellClass = self.CellClass
    if CellClass == nil then
        return ugcprint('[WBP_BackPackPanel] 格子控件类加载失败：' .. CELL_CLASS_PATH)
    end

    local PlayerController = UGCGameSystem.GetLocalPlayerController()

    while #self.CellWidgets < InSlotNum do
        local NewCell = UserWidget.NewWidgetObjectBP(PlayerController, CellClass)
        if NewCell == nil then
            break
        end
        self.WrapBox_Grid:AddChildWrapBox(NewCell)
        NewCell:SetPadding(CELL_PADDING)
        NewCell.OwnerPanel = self
        table.insert(self.CellWidgets, NewCell)
    end

    for Index, GridCell in ipairs(self.CellWidgets) do
        -- 格位序号：拖到空格时按它把物品移过去（引擎没有格子顺序接口，序号只在本 UI 内有效）
        GridCell.GridIndex = Index
        if Index <= InSlotNum then
            local Data = InList[Index]
            if Data and self.CurrentTab == TAB_BOOK then
                Data.BadgeColor = Data.Done and COLOR_BADGE_DONE or COLOR_BADGE_LOCK
            end
            -- 必须 Visible：拖拽基类靠自身鼠标事件起拖，SelfHitTestInvisible 会让根控件收不到鼠标
            GridCell:SetVisibility(ESlateVisibility.Visible)
            GridCell:SetSelected(false)
            GridCell:SetItemData(Data)
        else
            GridCell:SetVisibility(ESlateVisibility.Collapsed)
        end
    end

    -- 落点组件挂在视口上，重建后要按新几何贴回格子
    BackpackDrop.RepositionDropComps(self.CellWidgets)
    local Panel = self
    UGCTimerUtility.CreateLuaTimer(0.05, function()
        if UE.IsValid(Panel) then
            BackpackDrop.RepositionDropComps(Panel.CellWidgets)
        end
    end, false, 'BackPackDropCompPlaceAll')
end

function WBP_BackPackPanel:OnCellClicked(InCell)
    if InCell.ItemData == nil then
        return
    end
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Tap')

    if self.SelectedCell and self.SelectedCell ~= InCell then
        self.SelectedCell:SetSelected(false)
    end
    self.SelectedCell = InCell
    InCell:SetSelected(true)
    self:RefreshDetail(InCell.ItemData)
end

---搭详情文本：真实物品没有策划案里那套书籍属性，先按可得字段拼
---@param InData table|nil 数据
function WBP_BackPackPanel:RefreshDetail(InData)
    if InData == nil then
        self.Text_DetailName:SetText('')
        self.Text_Attr:SetText('')
        self.Text_Hint:SetText('')
        self.Text_Status:SetText('')
        self.Image_HintBg:SetVisibility(ESlateVisibility.Collapsed)
        -- 未选中物品时右侧整块留空：图标、状态、丢弃一并收起
        self.Image_DetailIcon:SetVisibility(ESlateVisibility.Collapsed)
        self.Image_DropBg:SetVisibility(ESlateVisibility.Collapsed)
        self.Button_Drop:SetVisibility(ESlateVisibility.Collapsed)
        return
    end

    self.Image_DetailIcon:SetVisibility(ESlateVisibility.HitTestInvisible)
    self.Text_Status:SetVisibility(ESlateVisibility.HitTestInvisible)
    self.Image_DropBg:SetVisibility(ESlateVisibility.HitTestInvisible)
    self.Button_Drop:SetVisibility(ESlateVisibility.Visible)

    self.Text_DetailName:SetText(InData.Name or '')

    if InData.Attr then
        self.Text_Attr:SetText(InData.Attr)
    else
        local Lines = {}
        table.insert(Lines, string.format('品质：%s', QUALITY_NAMES[InData.Quality or 1] or '普通'))
        table.insert(Lines, string.format('数量：%d', InData.Count or 1))
        local Detail = InData.ItemID and UGCItemSystemV2.GetItemDetailV2(InData.ItemID) or nil
        if Detail and Detail ~= '' then
            table.insert(Lines, Detail)
        end
        self.Text_Attr:SetText(table.concat(Lines, '\n'))
    end

    self.Text_Status:SetText(InData.Status or '')

    if InData.Hint and InData.Hint ~= '' then
        self.Text_Hint:SetText(InData.Hint)
        self.Image_HintBg:SetVisibility(ESlateVisibility.HitTestInvisible)
    else
        self.Text_Hint:SetText('')
        self.Image_HintBg:SetVisibility(ESlateVisibility.Collapsed)
    end

    if InData.Icon then
        self.Image_DetailIcon:SetColorAndOpacity({ R = 1, G = 1, B = 1, A = 1 })
        self.Image_DetailIcon:SetBrushImageReference(InData.Icon)
    elseif InData.IsBook then
        self.Image_DetailIcon:SetColorAndOpacity({ R = 0.098, G = 0.125, B = 0.165, A = 1 })
    else
        self.Image_DetailIcon:SetColorAndOpacity({ R = 0.145, G = 0.196, B = 0.27, A = 1 })
    end
end

function WBP_BackPackPanel:OnTabItemClicked()
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Tap')
    self:SwitchTab(TAB_ITEM)
end

function WBP_BackPackPanel:OnTabBookClicked()
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Tap')
    self:SwitchTab(TAB_BOOK)
end

function WBP_BackPackPanel:OnCloseClicked()
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Tap')
    self:Close()
end

function WBP_BackPackPanel:OnExpandClicked()
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Tap')
    ugcprint('[WBP_BackPackPanel] 扩容（未接系统）')
end

function WBP_BackPackPanel:OnDropClicked()
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Tap')
    local Data = self.SelectedCell and self.SelectedCell.ItemData
    if Data == nil then
        return ugcprint('[WBP_BackPackPanel] 丢弃：未选中物品')
    end
    if Data.DefineID == nil then
        -- 藏书等静态条目不是引擎物品，不能丢
        return ugcprint('[WBP_BackPackPanel] 丢弃：该条目不是引擎物品')
    end

    ugcprint('[WBP_BackPackPanel] 丢弃：' .. tostring(Data.Name))
    if not BackpackDrop.ToScene(Data) then
        return
    end

    -- 服务端执行 + 同步回来有延迟，先刷一次再补一次
    self:RefreshCurrentTab()
    local Bar = self:GetPropBar()
    if Bar and UE.IsValid(Bar) and Bar.RefreshWeapons then
        Bar:RefreshWeapons()
    end
    local Panel = self
    UGCTimerUtility.CreateLuaTimer(0.4, function()
        if UE.IsValid(Panel) then
            Panel:RefreshCurrentTab()
        end
    end, false)
end

function WBP_BackPackPanel:Open()
    self:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController then
        LocalController.BackPackPanelInstance = self
    end
    self:SwitchTab(TAB_ITEM)
    self:StartAutoRefresh()

end

function WBP_BackPackPanel:Close()
    self:FinishDragSession()
    self:SetVisibility(ESlateVisibility.Collapsed)
    self:StopAutoRefresh()
    -- 关掉了就别再让道具栏认为是“可拖进背包”的状态
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController and LocalController.BackPackPanelInstance == self then
        LocalController.BackPackPanelInstance = nil
    end
end

local AttachDrag = UGCGameSystem.UGCRequire("Script.UI.Backpack.BackpackPanelDrag")
AttachDrag(WBP_BackPackPanel)
return WBP_BackPackPanel
