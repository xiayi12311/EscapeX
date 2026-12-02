---@class WBP_HospitalPropBar_C:UUserWidget
---@field HorizontalBox_HospitalPropBar UHorizontalBox
---@field ItemWidgetClass UClass
--Edit Below--

local WBP_HospitalPropBar = {}
local Weapons = UGCGameSystem.UGCRequire("Script.utils.HospitalWeaponBar")

function WBP_HospitalPropBar:Construct()
    self:StopInventoryBindings()
    for _, Item in ipairs(self.Cells or {}) do
        if Item and self.HorizontalBox_HospitalPropBar then self.HorizontalBox_HospitalPropBar:RemoveChild(Item) end
    end

    self.Cells = {}
    self.BarSignature = nil
    self.SelectedItem = nil
    self.bDropMode = false
    self.bBarAlive = true

    ------------------------------------------------------------
    -- Item Class只加载一次
    ------------------------------------------------------------
    self:BindInventorySources()
    -- Only rebind changed owners here; inventory enumeration is event-driven.
    self.InventoryLifecycleTimer = UGCTimerUtility.CreateLuaTimer(0.25,function()
        if self.bBarAlive then self:BindInventorySources() end
    end,true)
    self.AmmoRefreshTimer = UGCTimerUtility.CreateLuaTimer(0.1,function()
        if self.bBarAlive then self:RefreshAmmo() end
    end,true)
    ugcprint("[HOSPITAL_PROP_BAR] Construct success")
end


function WBP_HospitalPropBar:Destruct()
    self.bBarAlive = false
    self:StopInventoryBindings()
    self.SelectedItem = nil
end

function WBP_HospitalPropBar:StopInventoryBindings()
    if self.AmmoRefreshTimer then UGCTimerUtility.RemoveLuaTimer(self.AmmoRefreshTimer) self.AmmoRefreshTimer = nil end
    if self.InventoryLifecycleTimer then UGCTimerUtility.RemoveLuaTimer(self.InventoryLifecycleTimer) self.InventoryLifecycleTimer = nil end
    if self.InventoryRefreshTimer then UGCTimerUtility.RemoveLuaTimer(self.InventoryRefreshTimer) self.InventoryRefreshTimer = nil end
    if self.PlayerState and UE.IsValid(self.PlayerState) and self.PlayerState.PropBarUpdateDelegate then
        self.PlayerState.PropBarUpdateDelegate:Remove(self.OnWeaponInventoryUpdated,self)
    end
    if self.PlayerState and UE.IsValid(self.PlayerState) and self.PlayerState.HospitalHandUpdateDelegate then
        self.PlayerState.HospitalHandUpdateDelegate:Remove(self.OnHandSelectionChanged,self)
    end
    if self.PlayerController and UE.IsValid(self.PlayerController) and self.PlayerController.IAddNewItemNumDelegate then
        self.PlayerController.IAddNewItemNumDelegate:Remove(self.OnWeaponInventoryUpdated,self)
    end
    if self.Backpack and UE.IsValid(self.Backpack) then
        self.Backpack.ItemChangeDelegateV2:Remove(self.OnWeaponInventoryUpdated,self)
        self.Backpack.ItemAttachParentChangeDelegateV2:Remove(self.OnWeaponInventoryUpdated,self)
    end
    if self.PlayerPawn and UE.IsValid(self.PlayerPawn) then self.PlayerPawn.OnPlayerSwitchWeaponDelegate:Remove(self.OnWeaponInventoryUpdated,self) end
    self.PlayerState,self.Backpack,self.PlayerPawn,self.PlayerController = nil,nil,nil,nil
end

function WBP_HospitalPropBar:BindInventorySources()
    local PC,PS,Pawn = UGCGameSystem.GetLocalPlayerController(),UGCGameSystem.GetLocalPlayerState(),UGCGameSystem.GetLocalPlayerPawn()
    if not PC or not UE.IsValid(PC) then return end
    local Backpack = UGCBackpackSystemV2.GetBackpackComponentV2(PC)
    if PC == self.PlayerController and PS == self.PlayerState and Pawn == self.PlayerPawn and Backpack == self.Backpack then return end
    if self.PlayerState and UE.IsValid(self.PlayerState) and self.PlayerState.PropBarUpdateDelegate then
        self.PlayerState.PropBarUpdateDelegate:Remove(self.OnWeaponInventoryUpdated,self)
    end
    if self.PlayerState and UE.IsValid(self.PlayerState) and self.PlayerState.HospitalHandUpdateDelegate then
        self.PlayerState.HospitalHandUpdateDelegate:Remove(self.OnHandSelectionChanged,self)
    end
    if self.PlayerController and UE.IsValid(self.PlayerController) and self.PlayerController.IAddNewItemNumDelegate then
        self.PlayerController.IAddNewItemNumDelegate:Remove(self.OnWeaponInventoryUpdated,self)
    end
    if self.Backpack and UE.IsValid(self.Backpack) then
        self.Backpack.ItemChangeDelegateV2:Remove(self.OnWeaponInventoryUpdated,self)
        self.Backpack.ItemAttachParentChangeDelegateV2:Remove(self.OnWeaponInventoryUpdated,self)
    end
    if self.PlayerPawn and UE.IsValid(self.PlayerPawn) then self.PlayerPawn.OnPlayerSwitchWeaponDelegate:Remove(self.OnWeaponInventoryUpdated,self) end
    self.PlayerController,self.PlayerState,self.PlayerPawn,self.Backpack = PC,PS,Pawn,Backpack
    -- 道具栏容量等属性同步到位：补一次刷新（其余变化由背包/切枪委托与轮询驱动）
    if PS and UE.IsValid(PS) and PS.PropBarUpdateDelegate then
        PS.PropBarUpdateDelegate:Add(self.OnWeaponInventoryUpdated,self)
    end
    -- 手持状态复制的回调：选中框要跟着换（自动手持新物品也走这条）
    if PS and UE.IsValid(PS) and PS.HospitalHandUpdateDelegate then
        PS.HospitalHandUpdateDelegate:Add(self.OnHandSelectionChanged,self)
    end
    -- 拾取到新物品时引擎委托不一定齐全，这里补一条“新增物品”通知，保证道具栏立刻出现新格子
    if PC.IAddNewItemNumDelegate then PC.IAddNewItemNumDelegate:Add(self.OnWeaponInventoryUpdated,self) end
    if Backpack and UE.IsValid(Backpack) then
        Backpack.ItemChangeDelegateV2:Add(self.OnWeaponInventoryUpdated,self)
        Backpack.ItemAttachParentChangeDelegateV2:Add(self.OnWeaponInventoryUpdated,self)
    end
    if Pawn and UE.IsValid(Pawn) then Pawn.OnPlayerSwitchWeaponDelegate:Add(self.OnWeaponInventoryUpdated,self) end
    self:OnWeaponInventoryUpdated()
end

function WBP_HospitalPropBar:OnWeaponInventoryUpdated()
    if not self.bBarAlive then return end
    self:RefreshWeapons()
    -- Some engine delegates fire before their new state is observable. Reconcile once.
    if not self.InventoryRefreshTimer then
        self.InventoryRefreshTimer = UGCTimerUtility.CreateLuaTimer(0.05,function()
            self.InventoryRefreshTimer = nil
            if self.bBarAlive then self:RefreshWeapons() end
        end,false)
    end
end

---手持状态变化（服务端写入后随属性同步过来）：只刷选中框与幽灵清理
---格子数据没变，不需要重建；自动手持新物品就靠这条把选中框挪过去
function WBP_HospitalPropBar:OnHandSelectionChanged()
    if not self.bBarAlive then return end
    self:RefreshSelection()
end

---按槽位收集道具栏要显示的格子数据
---一个非空槽 = 一格：槽里是武器就是武器格，是道具就是道具格；空槽不进列表
---同时记下空的 Custom 槽，拖拽时要画成空格当落点
---@return table @元素为 {ItemID, IsWeapon, DefineID, Count, SlotName, SlotIndex, Occurrence}
function WBP_HospitalPropBar:CollectBarEntries()
    local Result = {}
    local PlayerController = self.PlayerController
    local PlayerState = self.PlayerState
    if PlayerController == nil or PlayerState == nil then
        return Result
    end
    local Seen = {}
    local Index = 0
    self.EmptyCustomSlots = {}
    for _, SlotName in ipairs(Weapons.GetBarSlotNames(PlayerController)) do
        local Item = Weapons.GetSlotItem(PlayerController, SlotName)
        if Item ~= nil then
            Index = Index + 1
            local ItemID = Item.TypeSpecificID
            Seen[ItemID] = (Seen[ItemID] or 0) + 1
            table.insert(Result, {
                ItemID = ItemID,
                IsWeapon = Weapons.GetSlot(PlayerController, ItemID) ~= nil,
                DefineID = {
                    Type = Item.Type,
                    TypeSpecificID = Item.TypeSpecificID,
                    InstanceID = Item.InstanceID,
                },
                Count = Item.Count,
                -- 槽位名是权威定位：手持高亮、拖拽落点、选中都按它走
                SlotName = SlotName,
                -- 序号只用于本地显示排序，不再代表服务端格位
                SlotIndex = Index,
                Occurrence = Seen[ItemID],
            })
        elseif Weapons.IsCustomSlot(SlotName) then
            table.insert(self.EmptyCustomSlots, SlotName)
        end
    end
    -- 空格数量 = 剩余可放数量，不是「空 Custom 槽有几个」。
    -- 满判定含手持位（Core 槽），所以常有「空 Custom 槽比剩余名额多」的情况：
    -- 3 个非空槽时只能再放 1 个，就必须只画 1 个空格
    local Max = tonumber(PlayerState and PlayerState.MaxPropBarCount or 0) or 0
    if Max > 0 then
        local Free = Max - Weapons.GetNonEmptySlotCount(PlayerController)
        if Free < 0 then
            Free = 0
        end
        while #self.EmptyCustomSlots > Free do
            table.remove(self.EmptyCustomSlots)
        end
    end
    return Result
end

---条目的稳定键：有实例用实例键，脏格退回「物品ID + 第几格」
---@param Entry table|nil
---@return string|nil
function WBP_HospitalPropBar:GetEntryKey(Entry)
    if Entry == nil then
        return nil
    end
    if Entry.DefineID ~= nil then
        local Key = Weapons.Key(Entry.DefineID)
        if Key ~= nil then
            return Key
        end
    end
    if Entry.ItemID == nil then
        return nil
    end
    return 'I:' .. tostring(Entry.ItemID) .. '#' .. tostring(Entry.Occurrence or 0)
end

---按格位序号取条目键（拖拽数据里带的是服务端格位）
---@param InSlotIndex number
---@return string|nil
function WBP_HospitalPropBar:GetKeyBySlot(InSlotIndex)
    local SlotIndex = tonumber(InSlotIndex) or 0
    for _, Entry in ipairs(self.BarEntryList or {}) do
        if Entry.SlotIndex == SlotIndex then
            return self:GetEntryKey(Entry)
        end
    end
    return nil
end

---取（必要时建立）显示顺序表：首次按当前显示顺序把现有条目登记一遍
---@return table
function WBP_HospitalPropBar:EnsureBarOrder()
    local Order = self.BarOrder
    if type(Order) == "table" then
        return Order
    end
    Order = {}
    for _, Entry in ipairs(self.BarEntryList or {}) do
        local Key = self:GetEntryKey(Entry)
        if Key ~= nil then
            table.insert(Order, Key)
        end
    end
    self.BarOrder = Order
    return Order
end

---按「显示顺序」重排条目（只影响摆放，不动服务端名单顺序）
---排列按条目键存：名单内容变化只影响缺席/新来的条目，已有顺序保留
---新出现的条目会补到排列末尾，保证「每一格都有位置」，否则换位时查不到键会失败
---@param Entries table
---@return table
function WBP_HospitalPropBar:ApplyBarOrder(Entries)
    -- 服务端原始顺序留一份：换位时要按格位号找回对应的条目键
    self.BarEntryList = Entries or {}
    self.BarOrderTicks = (self.BarOrderTicks or 0) + 1

    local Order = self.BarOrder
    if type(Order) ~= "table" then
        Order = {}
        self.BarOrder = Order
    end

    local Rank = {}
    for Index, Key in ipairs(Order) do
        Rank[Key] = Index
    end

    -- 先登记：没排过的条目按服务端顺序补到末尾
    local Alive = {}
    for _, Entry in ipairs(Entries) do
        local Key = self:GetEntryKey(Entry)
        if Key ~= nil then
            Alive[Key] = true
            if Rank[Key] == nil then
                table.insert(Order, Key)
                Rank[Key] = #Order
            end
        end
    end

    local Registered, NoKey = {}, {}
    for _, Entry in ipairs(Entries) do
        local Key = self:GetEntryKey(Entry)
        if Key ~= nil then
            table.insert(Registered, { Entry = Entry, Rank = Rank[Key] })
        else
            table.insert(NoKey, Entry)
        end
    end
    table.sort(Registered, function(A, B) return A.Rank < B.Rank end)

    local Result = {}
    for _, Item in ipairs(Registered) do
        table.insert(Result, Item.Entry)
    end
    for _, Entry in ipairs(NoKey) do
        table.insert(Result, Entry)
    end

    -- 已经离开道具栏的条目从排列里摘掉（键是实例级的，不会误伤别的物品）
    -- 刚登记、还在等服务端同步的（PlaceEntryKey 预登记的）保留一段时间，等它真的到货
    local Pending = self.BarPendingKeys
    for Index = #Order, 1, -1 do
        local Key = Order[Index]
        if Alive[Key] then
            if Pending ~= nil then
                Pending[Key] = nil
            end
        elseif Pending ~= nil and Pending[Key] ~= nil and (self.BarOrderTicks - Pending[Key]) <= 40 then
            -- 等待中：先留着这一位，最多等 40 次刷新（约 20 秒）
        else
            table.remove(Order, Index)
        end
    end
    return Result
end

---交换两个格位的显示位置（纯 UI，服务端名单不动）
---@param InIndexA number 服务端格位序号
---@param InIndexB number 服务端格位序号
---@return boolean
function WBP_HospitalPropBar:SwapBarSlots(InIndexA, InIndexB)
    local KeyA = self:GetKeyBySlot(InIndexA)
    local KeyB = self:GetKeyBySlot(InIndexB)
    if KeyA == nil or KeyB == nil or KeyA == KeyB then
        return false
    end

    local Order = self:EnsureBarOrder()
    local PosA, PosB = nil, nil
    for Position, Key in ipairs(Order) do
        if Key == KeyA then PosA = Position end
        if Key == KeyB then PosB = Position end
    end
    if PosA == nil or PosB == nil then
        return false
    end
    Order[PosA], Order[PosB] = Order[PosB], Order[PosA]

    -- 两件同名物品互换时签名不变，强制重建一次让新顺序立刻生效
    self.BarSignature = nil
    return true
end

---把刚进道具栏的那件登记到指定格位的位置（显示在拖到的那一格）
---@param InKey string|nil 物品实例键
---@param InSlotIndex number 服务端格位序号
---@return boolean
function WBP_HospitalPropBar:PlaceEntryKey(InKey, InSlotIndex)
    if InKey == nil then
        return false
    end
    local Order = self:EnsureBarOrder()

    for Index = #Order, 1, -1 do
        if Order[Index] == InKey then
            table.remove(Order, Index)
        end
    end

    -- 插到「目标格位那件物品」当前显示位置；目标格空着就追加到末尾
    local TargetKey = self:GetKeyBySlot(InSlotIndex)
    local Position = #Order + 1
    if TargetKey ~= nil then
        for Index, Key in ipairs(Order) do
            if Key == TargetKey then
                Position = Index
                break
            end
        end
    end
    table.insert(Order, Position, InKey)
    -- 这件还没同步到名单里：标记为等待中，别让下一次刷新把它从排列里清掉
    if self.BarPendingKeys == nil then
        self.BarPendingKeys = {}
    end
    self.BarPendingKeys[InKey] = self.BarOrderTicks or 0
    self.BarSignature = nil
    return true
end

---格子签名：物品/数量/顺序任一变化才重建
---@param Entries table
---@return string
function WBP_HospitalPropBar:BuildBarSignature(Entries)
    local Parts = {}
    for _, Entry in ipairs(Entries or {}) do
        -- 槽位名必须入签名：物品从 Custom1 挪到 Custom2 时，只比 ItemID 会漏掉这次变化
        table.insert(Parts, tostring(Entry.ItemID) .. ":" .. tostring(Entry.Count)
            .. "@" .. tostring(Entry.SlotName))
    end
    table.insert(Parts, "empty=" .. table.concat(self.EmptyCustomSlots or {}, ","))
    return table.concat(Parts, "|")
end

function WBP_HospitalPropBar:RefreshWeapons()
    if not self.PlayerController or not self.Backpack then return end
    local Entries = self:ApplyBarOrder(self:CollectBarEntries())
    -- 空格常驻（默认隐藏），签名里不再需要拖放状态；但槽位必须入签名，换槽要重建
    local Signature = self:BuildBarSignature(Entries)
    if Signature ~= self.BarSignature then
        -- 拖拽进行中不重建：RebuildCells 会销毁正在被按/跟手的源组件，
        -- 引擎拿不到拖拽源就不再起拖 —— 表现为「第一次拖不动、也不显示空格，再拖一次才行」。
        -- 签名先不更新，拖拽结束后的下一次刷新会补上这次重建
        local OkDrop, Drop = pcall(function()
            return UGCGameSystem.UGCRequire("Script.UI.Backpack.BackpackDrop")
        end)
        if OkDrop and Drop ~= nil and Drop.ActiveSession ~= nil then
            self:RefreshSelection()
            return
        end
        self.BarSignature = Signature
        self:RebuildCells(Entries)
    else
        -- 数量没变但可能换了实例（丢掉又捡回来）：同步一次，保证选中能跟上
        for Index, Entry in ipairs(Entries) do
            local Cell = self.Cells and self.Cells[Index]
            if Cell then
                Cell.BarDefineID = Entry.DefineID
                -- 拖拽数据带的是实例键，换实例后必须同步，否则拖出去的是旧实例
                if Cell.RefreshDragData ~= nil then
                    pcall(function() Cell:RefreshDragData() end)
                end
            end
        end
    end
    self:RefreshSelection()
end

---按名单顺序重建格子（平时只摆有物品的格子，拖放模式补齐空格）
---@param Entries table
function WBP_HospitalPropBar:RebuildCells(Entries)
    if self.HorizontalBox_HospitalPropBar == nil then
        return
    end
    -- 重建会把格子控件全部换掉：先让面板丢掉旧落点，避免它继续引用已销毁的控件
    if self.bDropMode then
        local Controller = UGCGameSystem.GetLocalPlayerController()
        local Panel = Controller and Controller.BackPackPanelInstance
        if Panel and Panel.SetDropTarget then
            pcall(function() Panel:SetDropTarget(nil) end)
        end
    end
    for _, Cell in ipairs(self.Cells or {}) do
        if Cell and UE.IsValid(Cell) then
            self.HorizontalBox_HospitalPropBar:RemoveChild(Cell)
        end
    end
    self.Cells = {}
    self.SelectedItem = nil

    -- 空格常驻（默认隐藏）：拖拽时只切可见性，不重建，否则源组件会被销毁、拖拽直接断掉
    local Total = #Entries + #(self.EmptyCustomSlots or {})
    self.EmptySlotCursor = 0
    for Index = 1, Total do
        local Entry = Entries[Index]
        -- 序号只是本地显示位置，不参与服务端判定
        local SlotIndex = (Entry ~= nil and Entry.SlotIndex) or Index
        local Cell = self:AddCell(Entry, SlotIndex)
        if Cell then
            if Cell.bIsEmptySlot then
                Cell:SetVisibility(self.bDropMode and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
            end
            table.insert(self.Cells, Cell)
        end
    end

end

---创建一个格子并按数据源初始化
---@param Entry table|nil {ItemID, IsWeapon, DefineID, Count}；nil 表示拖放模式下的空格
---@param InSlotIndex number|nil 格位序号（从 1 开始，对应道具栏名单下标）
---@return table|nil
function WBP_HospitalPropBar:AddCell(Entry, InSlotIndex)
    local Controller = UGCGameSystem.GetLocalPlayerController()
    local WidgetClass = self.ItemWidgetClass
    if not Controller or not WidgetClass then
        return nil
    end

    local Cell = UserWidget.NewWidgetObjectBP(Controller, WidgetClass)
    if not Cell then
        return nil
    end

    -- 先 AddChild 触发 Construct，再访问 Image_Icon 等子控件
    local Slot = self.HorizontalBox_HospitalPropBar:AddChild(Cell)
    if not Slot then
        return nil
    end
    Slot:SetHorizontalAlignment(EHorizontalAlignment.HAlign_Center)
    Slot:SetVerticalAlignment(EVerticalAlignment.VAlign_Center)
    -- 格位序号：本地显示顺序用（纯 UI，换位只改这个）
    Cell.BarSlotIndex = InSlotIndex
    -- 槽位名：非空格用它自己所在的槽；空格按顺序领一个空 Custom 槽当落点
    if Entry ~= nil and Entry.SlotName ~= nil then
        Cell.BarSlotName = Entry.SlotName
    else
        self.EmptySlotCursor = (self.EmptySlotCursor or 0) + 1
        local EmptySlots = self.EmptyCustomSlots
        if type(EmptySlots) == "table" then
            Cell.BarSlotName = EmptySlots[self.EmptySlotCursor]
        end
    end

    local Ok
    if Entry == nil or Entry.DefineID == nil then
        -- 空格 / 脏格（名单里有这一格，但对应实例已经不在背包）都按空位渲染
        Ok = Cell:SetEmptySlot(self)
        Cell.bIsInventorySlot = true
        -- 空格常驻但默认隐藏：拖拽时只切可见性，不重建格子，否则源组件会被销毁
        Cell.bIsEmptySlot = true
    elseif Entry.IsWeapon then
        Ok = Cell:SetWeaponInfo(Entry.DefineID, self)
    else
        Ok = Cell:SetItemInfo(Entry.ItemID, self, Entry.Count)
    end
    if not Ok then
        self.HorizontalBox_HospitalPropBar:RemoveChild(Cell)
        return nil
    end

    if Entry ~= nil and Entry.DefineID ~= nil then
        -- 拖放时格子自己也当落点（面板靠这个标记区分“物品栏格 / 背包格”）
        Cell.bIsInventorySlot = true
        Cell.BarDefineID = Entry.DefineID
        -- 面板落位时要读 ItemData 做交换判定
        Cell.ItemData = {
            ItemID = Entry.ItemID,
            Name = UGCItemSystemV2.GetItemNameV2(Entry.ItemID),
            DefineID = Entry.DefineID,
            -- 拖到背包/别的格时，服务端靠槽位名定位这一件
            SlotName = Entry.SlotName,
        }
    end
    return Cell
end

---按武器 key 找当前存在的格子（格子可能因库存刷新被重建，不能只存引用）
---@param InKey string|nil
---@return table|nil
function WBP_HospitalPropBar:FindWeaponItem(InKey)
    if InKey == nil then
        return nil
    end
    for _, Cell in ipairs(self.Cells or {}) do
        if Cell.WeaponKey == InKey then
            return Cell
        end
    end
    return nil
end

---清掉“等待切枪落地”的本地选中记录
function WBP_HospitalPropBar:ClearPendingSelect()
    self.PendingSelectKey = nil
    if self.PendingSelectTimer then
        UGCTimerUtility.RemoveLuaTimer(self.PendingSelectTimer)
        self.PendingSelectTimer = nil
    end
end

function WBP_HospitalPropBar:RefreshSelection()
    local Selected
    local Hand = self.PlayerState and self.PlayerState.HospitalHandSelection
    local CurrentKey = Weapons.GetCurrentKey(self.PlayerPawn)
    local HeldItemID = type(Hand) == "table" and (tonumber(Hand[1]) or -1) or -1
    if HeldItemID > 0 then
        -- 手持道具时选中框跟着 HospitalHandSelection 走，落位标记作废
        self:ClearDroppedSelect()
        -- 收枪动画期间 CurrentKey 可能还指着上一把枪，这里让高亮跟着物品走
        -- 优先按槽位名匹配（同物品多件时不会串格），对不上再退回按 ItemID
        local HeldSlotName = Hand[2]
        if type(HeldSlotName) == "string" and HeldSlotName ~= "" then
            for _, Cell in ipairs(self.Cells or {}) do
                if not Cell.bIsEmptySlot and Cell.ItemKind ~= "Weapon" and Cell.BarSlotName == HeldSlotName then
                    Selected = Cell
                    break
                end
            end
        end
        if Selected == nil then
            for _, Cell in ipairs(self.Cells or {}) do
                if not Cell.bIsEmptySlot and Cell.ItemKind ~= "Weapon" and Cell.ItemID == HeldItemID then
                    Selected = Cell
                    break
                end
            end
        end
    elseif CurrentKey then
        for _, Cell in ipairs(self.Cells or {}) do
            if Cell.WeaponKey == CurrentKey then
                Selected = Cell
                break
            end
        end
        -- 引擎装备武器时会给当前武器分配新的 InstanceID，实测出现
        -- currentKey=1:8310000:11 而道具栏四个格子的键是 :7~:10，
        -- 精确比对必然全部落空，选中框会被整套清掉（表现为「装备了却没格子亮」）。
        -- 精确匹配失败时退到同类武器：优先保留当前已选中的那格，否则取第一把同类。
        if Selected ~= nil then
            -- 引擎键恢复正常，不再需要落位标记
            self:ClearDroppedSelect()
        else
            local CurrentItemID = Weapons.ToItemID(CurrentKey)
            -- 引擎装备武器时会分配新实例 ID（实测 currentKey=1:8310000:11
            -- 而四个格子是 :7~:10），精确比对必然落空。
            -- 优先保持「刚拖拽落位自动选中的那一格」，那才是用户的真实意图。
            if self.DroppedSelectSlot ~= nil
                and (self.DroppedSelectItemID == nil or self.DroppedSelectItemID == CurrentItemID) then
                for _, Cell in ipairs(self.Cells or {}) do
                    if not Cell.bIsEmptySlot and Cell.BarSlotName == self.DroppedSelectSlot then
                        Selected = Cell
                        break
                    end
                end
            end
            -- 最后才退到同类武器：优先保留当前已选中格，否则取第一把同类
            if Selected == nil and CurrentItemID ~= nil then
                for _, Cell in ipairs(self.Cells or {}) do
                    if Cell.ItemKind == "Weapon"
                        and Weapons.ToItemID(Cell.WeaponDefineID) == CurrentItemID then
                        if Cell == self.SelectedItem then
                            Selected = Cell
                            break
                        end
                        if Selected == nil then
                            Selected = Cell
                        end
                    end
                end
            end
        end
    end

    -- 切枪请求还没落地：此时 CurrentKey 可能是 nil 或仍是旧枪，
    -- 直接采信会让高亮先灭再亮（闪一下）。这里让高亮先跟着“点中的那把”走。
    if self.PendingSelectKey then
        -- 用户主动点选优先，清掉落位标记
        self:ClearDroppedSelect()
        if CurrentKey == self.PendingSelectKey then
            self:ClearPendingSelect()
        else
            local PendingItem = self:FindWeaponItem(self.PendingSelectKey)
            if PendingItem then
                if self.SelectedItem ~= PendingItem then
                    if self.SelectedItem then self.SelectedItem:SetSelected(false) end
                    self.SelectedItem = PendingItem
                    PendingItem:SetSelected(true)
                end
                self:RefreshAmmo()
                return
            end
            -- 那把枪已经不在道具栏了（被丢掉/换掉），放弃等待
            self:ClearPendingSelect()
        end
    end

    if self.SelectedItem ~= Selected then
        if self.SelectedItem then self.SelectedItem:SetSelected(false) end
        self.SelectedItem = Selected
        if Selected then Selected:SetSelected(true) end
    elseif Selected ~= nil then
        -- 选中项没变也要重设一次：选中框和「拖放落点高亮」是同一个控件，
        -- 拖拽过程中它可能被落点高亮隐藏过，这里兜底把它点亮
        pcall(function()
            Selected:SetSelected(true)
        end)
    end
    self:RefreshAmmo()
end

function WBP_HospitalPropBar:RefreshAmmo()
    local Pawn = self.PlayerPawn
    local Weapon = Pawn and UE.IsValid(Pawn) and UGCWeaponManagerSystem.GetCurrentWeapon(Pawn) or nil
    local Key,Current,Reserve
    if Weapon and UE.IsValid(Weapon) then
        Key = Weapons.Key(Weapon:GetItemDefineID())
        Current = Weapon.CurBulletNumInClip
        Reserve = Weapon:GetAvailableBulletsNumInBackpack(false)
    end
    for _, Cell in ipairs(self.Cells or {}) do
        if Cell.ItemKind == "Weapon" then
            if Cell.WeaponKey == Key then
                Cell:SetAmmoDisplay(Current, Reserve)
            else
                Cell:SetAmmoDisplay(nil, nil)
            end
            Cell:SetTotalAmmoDisplay(nil)
        end
    end
end


----------------------------------------------------------------------
-- 选择某个具体UI格子
----------------------------------------------------------------------

function WBP_HospitalPropBar:SelectItem(InItem, bSyncServer)
    if not InItem then return end
    if bSyncServer == false then return self:RefreshSelection() end

    -- 先在本地点亮：否则要等服务端切枪成功、库存变化触发 RefreshWeapons 才会亮，手感上就是延迟
    self:ApplyLocalSelection(InItem)

    local Controller = UGCGameSystem.GetLocalPlayerController()
    if not Controller then return end
    if InItem.ItemKind == "Weapon" then
        local DefineID = InItem.WeaponDefineID
        UnrealNetwork.CallUnrealRPC(Controller,Controller,"RPC_Server_SelectHospitalWeapon",DefineID.Type,DefineID.TypeSpecificID,DefineID.InstanceID)
    elseif InItem.ItemKind == "Item" then
        -- 带上槽位名：同物品多件时服务端要知道点的是哪一个槽
        UnrealNetwork.CallUnrealRPC(Controller,Controller,"RPC_Server_SelectHospitalItem",InItem.ItemID,InItem.BarSlotName or 0)
    end
end

---本地即时高亮（不等服务端）；服务端回包后 RefreshSelection 会按真实手持状态校正
---@param InItem table 被点中的道具栏格子
---拖拽落位到某一格后自动选中该格，并记下格位供后续刷新保持。
---引擎装备武器会分配新的实例 ID，currentKey 与格子记录的旧实例键对不上；
---没有这个标记时，0.5s / 1.4s 的落位后刷新会把刚点亮的框清成 Hidden。
---@param InSlotName string|nil 落点槽位名
---@param InKey string|nil 被拖入物品的实例键（Weapons.Key 格式）
function WBP_HospitalPropBar:SelectDroppedSlot(InSlotName, InKey)
    self.DroppedSelectSlot = (type(InSlotName) == "string" and InSlotName ~= "") and InSlotName or nil
    self.DroppedSelectKey = InKey
    self.DroppedSelectItemID = Weapons.ToItemID(InKey)

    local Target = nil
    if self.DroppedSelectSlot ~= nil then
        for _, Cell in ipairs(self.Cells or {}) do
            if Cell.BarSlotName == self.DroppedSelectSlot then
                Target = Cell
                break
            end
        end
    end
    if Target == nil and InKey ~= nil then
        Target = self:FindWeaponItem(InKey)
    end
    if Target ~= nil then
        if self.SelectedItem ~= nil and self.SelectedItem ~= Target then
            self.SelectedItem:SetSelected(false)
        end
        self.SelectedItem = Target
        Target:SetSelected(true)
        self:RefreshAmmo()
    end
end

---清除「拖拽落位选中」标记：手持道具 / 用户点选 / 精确键恢复正常时
function WBP_HospitalPropBar:ClearDroppedSelect()
    self.DroppedSelectSlot = nil
    self.DroppedSelectKey = nil
    self.DroppedSelectItemID = nil
end

function WBP_HospitalPropBar:ApplyLocalSelection(InItem)
    if InItem == nil or self.SelectedItem == InItem then
        return
    end
    if self.SelectedItem then
        self.SelectedItem:SetSelected(false)
    end
    self.SelectedItem = InItem
    InItem:SetSelected(true)

    -- 记下“等待落地”的目标：切换完成前的中途刷新不要覆盖它，避免高亮闪烁
    self.PendingSelectKey = InItem.ItemKind == 'Weapon' and InItem.WeaponKey or nil
    if self.PendingSelectTimer then
        UGCTimerUtility.RemoveLuaTimer(self.PendingSelectTimer)
    end
    -- 兜底：服务端一直没确认（切枪失败/被打断）时，1.5 秒后回到真实状态
    self.PendingSelectTimer = UGCTimerUtility.CreateLuaTimer(1.5, function()
        self.PendingSelectTimer = nil
        self.PendingSelectKey = nil
        self:RefreshSelection()
    end, false, 'PropBarPendingSelect')
end


----------------------------------------------------------------------
-- 删除一个具体的UI物品格
-- 若删的是选中格，同时清空选中
----------------------------------------------------------------------

----------------------------------------------------------------------
-- 清空UI选中
----------------------------------------------------------------------

function WBP_HospitalPropBar:ClearSelection()

    self:ClearPendingSelect()

    if self.SelectedItem then
        self.SelectedItem:SetSelected(false)
    end

    self.SelectedItem = nil

    ugcprint("[HOSPITAL_PROP_BAR] ClearSelection")
end


----------------------------------------------------------------------
-- 物品栏拖放模式：从背包往外拖时把全部槽位摆出来（含空格），武器落上去即装备
-- 格子仍用道具栏自己的格子类：物品位置/大小和平时完全一致，只是多出空位
----------------------------------------------------------------------

function WBP_HospitalPropBar:EnterDropMode()
    if self.bDropMode then
        return
    end
    self.bDropMode = true
    -- 只切可见性，不重建：重建会销毁拖拽源组件，拖拽会直接断掉
    for _, Cell in ipairs(self.Cells or {}) do
        if Cell.bIsEmptySlot then
            pcall(function() Cell:SetVisibility(ESlateVisibility.Visible) end)
        end
    end
    ugcprint("[HOSPITAL_PROP_BAR] 进入物品栏拖放模式，空格=" .. tostring(#(self.EmptyCustomSlots or {})))
end

function WBP_HospitalPropBar:ExitDropMode()
    if not self.bDropMode then
        return
    end
    self.bDropMode = false
    for _, Cell in ipairs(self.Cells or {}) do
        if Cell.bIsEmptySlot then
            pcall(function() Cell:SetVisibility(ESlateVisibility.Collapsed) end)
        end
    end
    ugcprint("[HOSPITAL_PROP_BAR] 退出物品栏拖放模式")
end

---拖放模式下格子被 hover：转给背包面板（它持有拖拽状态）
---@param Cell table 道具栏格子
---@param bHovered boolean
function WBP_HospitalPropBar:NotifyCellHover(Cell, bHovered)
    if Cell == nil then
        return
    end
    -- 不能只在拖放模式（bDropMode）里转发：那是“从背包拖出来时补空格”的状态，
    -- 道具栏内部换位 / 道具栏拖回背包时同样要靠 hover 判落点，否则面板拿不到落点 → 全显示“禁”
    self:OnCellHoverChanged(Cell, bHovered)
end

---槽位格子 hover / 点击：转给背包面板（它持有拖拽状态）
function WBP_HospitalPropBar:OnCellHoverChanged(Cell, bHovered)
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    local Panel = PlayerController and PlayerController.BackPackPanelInstance
    if Panel then
        Panel:OnCellHoverChanged(Cell, bHovered)
    end
end

function WBP_HospitalPropBar:OnCellClicked(Cell) end


return WBP_HospitalPropBar
