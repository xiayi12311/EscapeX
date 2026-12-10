---@class BP_UGCBackpack_C:BP_BackpackComponentV2_C
---@field MainWeaponAffixType TEnumAsByte<Enum_MainWeaponAffixType>
--Edit Below--
local BP_UGCBackpack = {}
local InventoryConfig = UGCGameSystem.UGCRequire("Script.Gameplay.Inventory.InventoryConfig")
local Weapons = UGCGameSystem.UGCRequire("Script.utils.HospitalWeaponBar")

---背包初始化（引擎在背包数据恢复之后调用）：对齐容量 + 补道具栏 + 绑槽位委托
function BP_UGCBackpack:InitEventAfterPlayerEnter()
    if not UGCGameSystem.IsServer() then return end
    self:AlignBackpackCapacity()
    self:BindSlotDelegates()
    self:FillPropBarFromBackpack()
end

------------槽位驱动：委托收敛点-----------------

---绑定槽位变化委托（服务端，每个组件只绑一次）
---道具栏的一切「槽内容变化」都从这里收敛：引擎的装备/卸载委托覆盖了拾取自动装、
---主动装、撤销、物品移除等全部路径，不需要在每个写接口里各写一遍「清手持记录」
function BP_UGCBackpack:BindSlotDelegates()
    if not UGCGameSystem.IsServer() or self.bSlotDelegatesBound then
        return
    end
    local OkEquip = pcall(function() self.ItemEquipDelegate:Add(self.OnSlotContentChanged, self) end)
    local OkUnequip = pcall(function() self.ItemUnEquipDelegate:Add(self.OnSlotContentChanged, self) end)
    self.bSlotDelegatesBound = (OkEquip and OkUnequip) or false
    ugcprint(string.format("[BP_UGCBackpack:BindSlotDelegates] equip=%s unequip=%s",
        tostring(OkEquip), tostring(OkUnequip)))
    self:EnsureCreationDelegate()
    self:EnsureBulletChangeDelegate()
end

---槽内容变化：手持记录指向的槽如果变成空槽，清掉手持记录
---只在「记录里的槽 == 变化的槽」时处理，换枪中途的中间态不会把记录冲错
---@param SlotName string @发生变化的槽位名
---@param DefineID FItemDefineID|nil @变化后的内容（临时结构，不当场用）
function BP_UGCBackpack:OnSlotContentChanged(SlotName, DefineID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return
    end
    local Name = tostring(SlotName)
    local ChangedItemID = 0
    local ChangedInstanceID = 0
    if DefineID ~= nil then
        ChangedItemID = tonumber(DefineID.TypeSpecificID) or 0
        ChangedInstanceID = tonumber(DefineID.InstanceID) or 0
    end
    -- 装备完成：实例上有弹匣凭据就缓存下来，等武器创建收尾再写回弹匣。
    -- 必须判断「槽里真的有东西」——卸载事件也会走到这里，那时槽是空的，不能还原
    if ChangedItemID > 0 and ChangedInstanceID ~= 0 and Weapons.IsCoreSlot(Name)
        and Weapons.GetSlotItem(PlayerController, Name) ~= nil then
        self:RestoreMagazineAfterEquip(PlayerController, Name, ChangedItemID, ChangedInstanceID)
    end
    local Hand = PlayerState.HospitalHandSelection
    local HeldItemID = type(Hand) == "table" and (tonumber(Hand[1]) or -1) or -1
    local HeldSlotName = type(Hand) == "table" and (Hand[2] or 0) or 0
    if HeldItemID <= 0 or type(HeldSlotName) ~= "string" or HeldSlotName ~= Name then
        return
    end
    if Weapons.GetSlotItem(PlayerController, Name) ~= nil then
        return
    end
    ugcprint(string.format("[BP_UGCBackpack:OnSlotContentChanged] 手持槽变空，清手持记录 slot=%s item=%s",
        Name, tostring(HeldItemID)))
    PlayerState:SetCurrentHospitalItem(-1)
end

------------槽位驱动：写接口-----------------

---把某个物品实例装进指定槽（底层动作，不做满判定）
---引擎给的是临时结构体视图，必须当场从实例列表里取出来传给 EquipItemV2
---@param SlotName string @目标槽位名
---@param Type number @物品类型
---@param ItemID number @物品配置ID
---@param InstanceID number @实例ID
---@return boolean
function BP_UGCBackpack:EquipInstanceToSlot(SlotName, Type, ItemID, InstanceID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil or type(SlotName) ~= "string" or SlotName == "" then
        return false
    end
    local Ok = false
    for _, DefineID in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(PlayerController, ItemID) or {}) do
        if DefineID.InstanceID == InstanceID and DefineID.Type == Type then
            Ok = UGCBackpackSystemV2.EquipItemV2(PlayerController, SlotName, DefineID) == true
            break
        end
    end
    ugcprint(string.format("[BP_UGCBackpack:EquipInstanceToSlot] slot=%s item=%s inst=%s ok=%s",
        SlotName, tostring(ItemID), tostring(InstanceID), tostring(Ok)))
    return Ok
end

---背包物品 → 道具栏：统一落第一个空的 Custom 槽
---@param Type number
---@param ItemID number
---@param InstanceID number
---@return boolean
function BP_UGCBackpack:MoveBagToBar(Type, ItemID, InstanceID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return false
    end
    if not Weapons.CanEnterPropBar(ItemID) then
        PlayerController:RPC_Client_PopupTip("该物品不能放进道具栏")
        return false
    end
    if not Weapons.CanFitBar(PlayerController, PlayerState) then
        PlayerController:RPC_Client_PopupTip("道具栏已满")
        return false
    end
    local SlotName = Weapons.FindFreeCustomSlot(PlayerController)
    if SlotName == nil then
        PlayerController:RPC_Client_PopupTip("道具栏已满")
        return false
    end
    return self:EquipInstanceToSlot(SlotName, Type, ItemID, InstanceID)
end

---道具栏槽 → 背包：卸下槽，物品留在背包里
---卸下后这一格会从道具栏转到背包区，所以要按「背包区 +1」判定
---@param SlotName string
---@return boolean
function BP_UGCBackpack:MoveBarToBag(SlotName)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return false
    end
    local Item = Weapons.GetSlotItem(PlayerController, SlotName)
    if Item == nil then
        return false
    end
    -- 只进道具栏的物品（药品）不允许被拖进背包：客户端已判禁，这里是权威兜底
    if not Weapons.CanEnterBackpack(Item.TypeSpecificID) then
        PlayerController:RPC_Client_PopupTip("这件物品只能待在道具栏，不能放进背包")
        return false
    end
    -- 手持位：从 Core 槽卸下来直接回背包。
    -- 注意不能转成 UnEquipHand——那是「收起武器」，会把枪装进 Custom 槽，仍在道具栏里
    if Weapons.IsCoreSlot(SlotName) then
        if self:IsBackpackAreaFull(PlayerController, PlayerState) then
            PlayerController:RPC_Client_PopupTip("背包已满")
            return false
        end
        -- 先切空手再卸槽：否则引擎可能立刻把这把枪装回手上
        local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
        if PlayerPawn and UE.IsValid(PlayerPawn) then
            PlayerState:SetCurrentHospitalItem(-1)
            Weapons.Holster(PlayerPawn)
        end
        local Ok = self:UnloadSlot(SlotName) == true
        ugcprint(string.format("[BP_UGCBackpack:MoveBarToBag] 手持卸到背包 slot=%s item=%s ok=%s",
            SlotName, tostring(Item.TypeSpecificID), tostring(Ok)))
        if Ok then
            self:SendWeaponToProjectBag(Item.Type, Item.TypeSpecificID, Item.InstanceID)
        end
        return Ok
    end
    if self:IsBackpackAreaFull(PlayerController, PlayerState) then
        PlayerController:RPC_Client_PopupTip("背包已满")
        return false
    end
    local Ok = self:UnloadSlot(SlotName) == true
    ugcprint(string.format("[BP_UGCBackpack:MoveBarToBag] slot=%s item=%s ok=%s",
        SlotName, tostring(Item.TypeSpecificID), tostring(Ok)))
    if Ok and Weapons.GetSlot(PlayerController, Item.TypeSpecificID) ~= nil then
        -- 武器走统一出口：以前从手持退到 Custom 时记下的弹匣数在这里结算
        self:SendWeaponToProjectBag(Item.Type, Item.TypeSpecificID, Item.InstanceID)
    end
    return Ok
end

---道具栏槽 ↔ 背包物品 交换：先卸槽，再把背包那件装进同一个槽
---@param SlotName string
---@param Type number
---@param ItemID number
---@param InstanceID number
---@return boolean
function BP_UGCBackpack:SwapBagBar(SlotName, Type, ItemID, InstanceID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return false
    end
    local Item = Weapons.GetSlotItem(PlayerController, SlotName)
    if Item == nil then
        -- 目标槽是空的：直接装进这个槽。
        -- 不能调 MoveBagToBar——它会去找「第一个空槽」，一旦槽数据还没刷出来就会装到别的槽，
        -- 原来的东西还在，两件同时占位，被挤掉的那件卸下时弹匣退回背包 → 凭空多一份弹药
        return self:EquipInstanceToSlot(SlotName, Type, ItemID, InstanceID)
    end
    if not Weapons.IsCustomSlot(SlotName) then
        return false
    end
    if self:UnloadSlot(SlotName) ~= true then
        return false
    end
    if self:EquipInstanceToSlot(SlotName, Type, ItemID, InstanceID) then
        -- 被换出来的那件落进项目背包：武器走统一出口结算弹匣
        if Weapons.GetSlot(PlayerController, Item.TypeSpecificID) ~= nil then
            self:SendWeaponToProjectBag(Item.Type, Item.TypeSpecificID, Item.InstanceID)
        end
        return true
    end
    -- 装不回去就回滚，别把原来那件留在背包里
    self:EquipInstanceToSlot(SlotName, Item.Type, Item.TypeSpecificID, Item.InstanceID)
    return false
end

---背包物品 ↔ 手持位（Core 槽）交换：旧手持退回项目背包，新件进栏并成为手持
---交换一进一出、槽数不变，所以不判 CanFitBar / IsBackpackAreaFull：
---中间态「少占一格」会让判满误拒，最终态其实是守恒的
---@param SlotName string @手持位 Core 槽
---@param Type number
---@param ItemID number
---@param InstanceID number
---@return boolean
function BP_UGCBackpack:SwapBagWithHand(SlotName, Type, ItemID, InstanceID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil or not Weapons.IsCoreSlot(SlotName) then
        return false
    end
    local Old = Weapons.GetSlotItem(PlayerController, SlotName)
    if Old == nil then
        return false
    end
    -- 先切空手再卸槽：否则引擎可能把刚卸下的旧枪立刻装回手上
    local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
    if PlayerPawn and UE.IsValid(PlayerPawn) then
        PlayerState:SetCurrentHospitalItem(-1)
        Weapons.Holster(PlayerPawn)
    end
    if self:UnloadSlot(SlotName) ~= true then
        return false
    end
    -- 旧手持结算进项目背包：只有武器有弹匣凭据，道具不该补子弹
    if Weapons.GetSlot(PlayerController, Old.TypeSpecificID) ~= nil then
        self:SendWeaponToProjectBag(Old.Type, Old.TypeSpecificID, Old.InstanceID)
    end
    -- 新件先落空的 Custom 槽，再交给 EquipToHand 统一处理：
    -- 武器会卸下 Custom 槽并由 SelectGun 装进 Core；道具留在 Custom 槽，只改手持记录
    local Free = Weapons.FindFreeCustomSlot(PlayerController)
    if Free == nil or not self:EquipInstanceToSlot(Free, Type, ItemID, InstanceID) then
        self:EquipInstanceToSlot(SlotName, Old.Type, Old.TypeSpecificID, Old.InstanceID)
        return false
    end
    if not self:EquipToHand(Free) then
        return false
    end
    ugcprint(string.format("[BP_UGCBackpack:SwapBagWithHand] 交换 slot=%s 旧=%s 新=%s inst=%s free=%s",
        SlotName, tostring(Old.TypeSpecificID), tostring(ItemID), tostring(InstanceID), tostring(Free)))
    return true
end

---装备到手持
---道具：只更新手持记录，不动槽位
---武器：先腾位置（新武器退出 Custom、旧手持退入 Custom），再交给 SelectGun 装到 Core
---@param SlotName string
---@return boolean
function BP_UGCBackpack:EquipToHand(SlotName)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return false
    end
    local Item = Weapons.GetSlotItem(PlayerController, SlotName)
    if Item == nil then
        return false
    end

    -- 道具：手持只改记录，槽位不动
    if Weapons.GetSlot(PlayerController, Item.TypeSpecificID) == nil then
        local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
        if PlayerPawn and UE.IsValid(PlayerPawn) then
            Weapons.Holster(PlayerPawn)
        end
        PlayerState:SetCurrentHospitalItem(Item.TypeSpecificID, SlotName)
        return true
    end

    -- 武器已经在手持位：交给 SelectGun 做切换（含动画/重试）
    if Weapons.IsCoreSlot(SlotName) then
        PlayerState:SetCurrentHospitalItem(-1)
        Weapons.SelectGun(PlayerController, Item.Type, Item.TypeSpecificID, Item.InstanceID)
        return true
    end

    -- 武器在 Custom：先把它从 Custom 卸下来，腾出一格
    if self:UnloadSlot(SlotName) ~= true then
        return false
    end

    -- 收起当前手持（唯一接口）；收不起来就把新武器装回去，整体放弃
    if not self:UnEquipHand() then
        self:EquipInstanceToSlot(SlotName, Item.Type, Item.TypeSpecificID, Item.InstanceID)
        PlayerController:RPC_Client_PopupTip("道具栏已满，换不了手持")
        return false
    end

    PlayerState:SetCurrentHospitalItem(-1)
    Weapons.SelectGun(PlayerController, Item.Type, Item.TypeSpecificID, Item.InstanceID)
    return true
end

---卸下手持
---道具：只清记录；武器：Core 槽 → 空的 Custom 槽（没有空槽就拒绝）
---@return boolean
function BP_UGCBackpack:UnEquipHand()
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return false
    end
    local Hand = PlayerState.HospitalHandSelection
    local HeldItemID = type(Hand) == "table" and (tonumber(Hand[1]) or -1) or -1
    local HeldSlotName = type(Hand) == "table" and (Hand[2] or 0) or 0
    -- 手持的是道具（不在 Core 槽）：只清记录
    if HeldItemID > 0 and type(HeldSlotName) == "string" and not Weapons.IsCoreSlot(HeldSlotName) then
        PlayerState:SetCurrentHospitalItem(-1)
        ugcprint("[BP_UGCBackpack:UnEquipHand] 放下手持道具 ItemID="..tostring(HeldItemID))
        return true
    end

    -- 手持的是武器：把 Core 槽里那把放到空的 Custom 槽
    local WeaponSlotName, WeaponItem = nil, nil
    for _, Name in ipairs(Weapons.GetBarSlotNames(PlayerController)) do
        if Weapons.IsCoreSlot(Name) then
            local Equipped = Weapons.GetSlotItem(PlayerController, Name)
            if Equipped ~= nil and (HeldItemID <= 0 or Equipped.TypeSpecificID == HeldItemID) then
                WeaponSlotName, WeaponItem = Name, Equipped
            end
        end
    end
    if WeaponSlotName == nil then
        PlayerState:SetCurrentHospitalItem(-1)
        return true
    end
    local Spare = Weapons.FindFreeCustomSlot(PlayerController)
    if Spare == nil then
        PlayerController:RPC_Client_PopupTip("道具栏已满，放不下手上的武器")
        return false
    end
    if self:UnloadSlot(WeaponSlotName) ~= true then
        return false
    end
    self:EquipInstanceToSlot(Spare, WeaponItem.Type, WeaponItem.TypeSpecificID, WeaponItem.InstanceID)
    PlayerState:SetCurrentHospitalItem(-1)
    ugcprint(string.format("[BP_UGCBackpack:UnEquipHand] %s -> %s", tostring(WeaponSlotName), tostring(Spare)))
    return true
end

---把引擎背包容量对齐到「项目背包容量 + 道具栏槽位数」
---MaxBackpackCount 是业务上的背包上限（当前 8），但物品必须**先占一个引擎格子**，
---再由 OnAddItemV2 装进装备槽把格子腾出来。2026-11-13 实测：引擎容量压到 8 后，
---8 格一满，拾取时 AddItemByDefineID_Internal 直接报 `CellCapacity is full`，
---即使道具栏还有空槽也捡不起任何东西；落地物不销毁，每 0.3s 重试并无限播拾取动画。
---所以引擎容量要额外留 MaxPropBarCount 个「中转格」（8+4=12）。
---业务侧的 8 格上限仍由 GetAcceptableCount 卡，UI 格子数取 MaxBackpackCount，不会多画格子。
---引擎默认 500 格：多了要缩，少了要扩；缩容低于当前持有量时超限物品会被引擎销毁，
---所以只在「现有物品不超目标」时才缩。
---注意：放大引擎容量后，引擎不再替业务挡第 9 件，绕开 AddYXItemByItemID 直调 AddItemV2 的
---旁路（任务/掉落/天赋/宠物等十余处）由 OnAddItemV2 的 TrimBackpackOverflow 兜底。
function BP_UGCBackpack:AlignBackpackCapacity()
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return
    end
    local BagCount = tonumber(PlayerState.MaxBackpackCount) or 0
    local BarCount = tonumber(PlayerState.MaxPropBarCount) or 0
    if BagCount <= 0 then
        return
    end
    local Target = BagCount + BarCount
    local Current = tonumber(UGCBackpackSystemV2.GetCellCapacity(PlayerController)) or 0
    if Current == Target then
        return
    end
    if Current > Target then
        -- 实测 RemoveMaxCellCapacity 返回 true、GetCellCapacity 立即生效（500 → 目标值）
        -- 注意：缩容后引擎仍可能收下超出容量的物品（多出来的没有格子、成为查得到却点不到的
        -- 幽灵物品），所以 AddYXItemByItemID 里还要按剩余额度截断。
        local Used = tonumber(UGCBackpackSystemV2.GetCellItemCount(PlayerController)) or 0
        if Used > Target then
            -- 已经有超出目标容量的物品：这次先不缩，避免引擎把超限物品丢掉
            ugcprint(string.format("[BP_UGCBackpack:AlignBackpackCapacity] 现有 %d 件 > 目标 %d，跳过缩容",
                Used, Target))
            return
        end
        local OkRemove = UGCBackpackSystemV2.RemoveMaxCellCapacity(PlayerController, Current - Target)
        ugcprint(string.format("[BP_UGCBackpack:AlignBackpackCapacity] %d -> %d (缩容) ok=%s",
            Current, Target, tostring(OkRemove)))
        return
    end
    local Ok = UGCBackpackSystemV2.AddMaxCellCapacity(PlayerController, Target - Current)
    ugcprint(string.format("[BP_UGCBackpack:AlignBackpackCapacity] %d -> %d ok=%s", Current, Target, tostring(Ok)))
end

---把背包里已有、但还没进任何槽的物品补进道具栏
---补位理由：老存档/开局自带的物品不经过 OnAddItemV2，不补的话道具栏会空着、东西全挤在背包
function BP_UGCBackpack:FillPropBarFromBackpack()
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return
    end
    local Filled = 0
    for _, DefineID in ipairs(UGCBackpackSystemV2.GetAllItemDefineIDsV2(PlayerController) or {}) do
        local ItemID = tonumber(DefineID.TypeSpecificID) or 0
        local InstanceID = tonumber(DefineID.InstanceID) or 0
        local ItemType = tonumber(DefineID.Type) or 0
        if ItemID > 0 and InstanceID ~= 0
            and self:IsPropBarEligible(ItemID)
            and Weapons.GetItemSlotName(PlayerController, ItemID, InstanceID) == nil then
            if not Weapons.CanFitBar(PlayerController, PlayerState) then
                break
            end
            local SlotName = Weapons.FindFreeCustomSlot(PlayerController)
            if SlotName == nil then
                break
            end
            if self:EquipInstanceToSlot(SlotName, ItemType, ItemID, InstanceID) then
                Filled = Filled + 1
            end
        end
    end
    ugcprint("[BP_UGCBackpack:FillPropBarFromBackpack] 补进槽位 " .. tostring(Filled) .. " 件")
end

---该物品是否带 Tags 列表里的任意一个标签
---列表没配（nil / 不是表）时一律按「没命中」处理
---@param InItemID number @物品配置ID
---@param Tags table|nil @标签列表（如 InventoryConfig.PropBarExcludedTags）
---@return boolean
function BP_UGCBackpack:ItemHasAnyTag(InItemID, Tags)
    if type(InItemID) ~= "number" or InItemID <= 0 then
        return false
    end
    if type(Tags) ~= "table" then
        return false
    end
    for _, Tag in ipairs(Tags) do
        local Ok, bHit = pcall(function()
            return UGCItemSystemV2.ItemHasTagV2(InItemID, Tag)
        end)
        if Ok and bHit == true then
            return true
        end
    end
    return false
end

---该物品是否允许进入道具栏
---命中 InventoryConfig.PropBarExcludedTags 里的标签就不进（默认排除子弹：只消耗、不手持）
---@param InItemID number @物品配置ID
---@return boolean
function BP_UGCBackpack:IsPropBarEligible(InItemID)
    if type(InItemID) ~= "number" or InItemID <= 0 then
        return false
    end
    return not self:ItemHasAnyTag(InItemID, InventoryConfig and InventoryConfig.PropBarExcludedTags)
end

---该物品是否命中 InventoryConfig.BackpackExcludedTags（带这些标签的物品只进道具栏、不进背包）
---@param InItemID number @物品配置ID
---@return boolean
function BP_UGCBackpack:IsBackpackExcludedItem(InItemID)
    return self:ItemHasAnyTag(InItemID, InventoryConfig and InventoryConfig.BackpackExcludedTags)
end

---「只进道具栏」的物品能否全部放进道具栏（一格一件时，件数就是需要的格数）
---MaxPropBarCount 还没同步到时按「放得下」处理，避免把这类物品全部拒掉
---@param PlayerState UGCPlayerState
---@param InItemID number @物品配置ID
---@param InCount number @本次要添加的数量
---@return boolean
function BP_UGCBackpack:CanExcludedItemFitPropBar(PlayerState, InItemID, InCount)
    if PlayerState == nil then
        return true
    end
    local Max = tonumber(PlayerState.MaxPropBarCount) or 0
    if Max <= 0 then
        return true
    end
    local PlayerController = UGCGameSystem.GetPlayerControllerByPlayerState(PlayerState)
    if PlayerController == nil then
        return true
    end
    -- 已占格数 = 非空槽数（手持武器也算一格）
    local Free = Max - Weapons.GetNonEmptySlotCount(PlayerController)
    if Free <= 0 then
        return false
    end
    local MaxStack = tonumber(UGCItemSystemV2.GetItemMaxNumberOfStacksV2(InItemID)) or 1
    if MaxStack <= 1 then
        return InCount <= Free
    end
    -- 可堆叠：有空位就能进（优先并进已在道具栏的那一堆）
    return true
end

---「只进道具栏」的物品（命中 InventoryConfig.BackpackExcludedTags）装不下就提示并拒绝添加，不往背包塞
---@param PlayerController PlayerController
---@param PlayerState UGCPlayerState
---@param InItemID number @物品配置ID
---@param InCount number @本次要添加的数量
---@return boolean @true = 已拒绝（调用方直接返回 0，不要再往背包加）
function BP_UGCBackpack:RejectIfBarCannotFit(PlayerController, PlayerState, InItemID, InCount)
    if not self:IsBackpackExcludedItem(InItemID) then
        return false
    end
    if self:CanExcludedItemFitPropBar(PlayerState, InItemID, InCount) then
        return false
    end
    local Used = 0
    local Max = 0
    if PlayerState ~= nil then
        Max = tonumber(PlayerState.MaxPropBarCount) or 0
    end
    if PlayerController ~= nil then
        Used = Weapons.GetNonEmptySlotCount(PlayerController)
    end
    ugcprint(string.format("[BP_UGCBackpack:RejectIfBarCannotFit] 该物品只进道具栏，装不下 ItemID=%s count=%s bar=%s/%s",
        tostring(InItemID), tostring(InCount), tostring(Used), tostring(Max)))
    if PlayerController ~= nil and UE.IsValid(PlayerController) then
        PlayerController:RPC_Client_PopupTip("道具栏已满，先清理一下吧")
    end
    return true
end

---物品被移除后校正道具栏格数：多出来的格位（实例已经没了）摘掉
---移除回调触发时引擎的数量可能还没扣完，延后一拍再判定，避免误摘
---@param ItemDefineID FItemDefineID @物品实例ID
function BP_UGCBackpack:CleanupPropBar(ItemDefineID)
    if ItemDefineID == nil then
        return
    end
    local ItemID = ItemDefineID.TypeSpecificID
    if type(ItemID) ~= "number" or ItemID <= 0 then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return
    end

    UGCTimerUtility.CreateLuaTimer(0.05, function()
        if not UE.IsValid(self) then
            return
        end
        if not UE.IsValid(PlayerState) or not UE.IsValid(PlayerController) then
            return
        end
        -- 手持记录由槽位委托统一清理，这里只做兜底校正
        PlayerState:EnsureHeldItemValid()
    end, false)
end

---@return boolean @true = 允许引擎自动装备
function BP_UGCBackpack:CanAutoEquip(ItemDefineID)
    local ItemID = 0
    if ItemDefineID ~= nil then
        ItemID = tonumber(ItemDefineID.TypeSpecificID) or 0
    end
    -- 购买整套枪械时由发货事务指定装配目标，避免影响当前手持或同型旧枪。
    if self.DisplayLoadoutItemID == ItemID then return false end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return false
    end
    if not Weapons.CanFitBar(PlayerController, PlayerState) then
        ugcprint(string.format("[BP_UGCBackpack:CanAutoEquip] 道具栏已满，拒绝自动装备 ItemID=%s", tostring(ItemID)))
        return false
    end
    if not self:UnEquipHand() then
        ugcprint(string.format("[BP_UGCBackpack:CanAutoEquip] 收起手持失败，拒绝自动装备 ItemID=%s", tostring(ItemID)))
        return false
    end
    ugcprint(string.format("[BP_UGCBackpack:CanAutoEquip] 已收起手持，放行 ItemID=%s", tostring(ItemID)))
    return true
end

---取武器的默认弹药：子弹 ItemID 与弹匣容量都直接配在物品配置 CDO 上
---@param WeaponItemID number
---@return number, number @弹药 ItemID，默认数量
function BP_UGCBackpack:GetWeaponDefaultAmmo(WeaponItemID)
    local Ok, CDO = pcall(function()
        return UGCItemSystemV2.GetConfigItemHandleCDO(WeaponItemID)
    end)
    if not Ok or CDO == nil then
        return 0, 0
    end
    local AmmoID = tonumber(CDO.BulletID) or 0
    local Clip = math.floor(tonumber(CDO.MaxBulletNumInOneClip) or 0)
    if Clip <= 0 then
        Clip = 30
    end
    return AmmoID, Clip
end

---添加物品的回调：每个新建实例回调一次，入参直接带着 DefineID
---装槽就放在这里——不需要 AddItemV2 的出参，也不需要去背包列表里找实例
---@param ItemDefineID FItemDefineID @物品实例ID
---@param Count number @本次添加数量
function BP_UGCBackpack:OnAddItemV2(ItemDefineID, Count)
    -- 保留引擎/父类行为：这里是被覆写的回调，父类实现不能吞掉
    pcall(function()
        local Super = BP_UGCBackpack.SuperClass
        if Super ~= nil and Super.OnAddItemV2 ~= nil then
            Super.OnAddItemV2(self, ItemDefineID, Count)
        end
    end)
    if not UGCGameSystem.IsServer() then
        return
    end
    if ItemDefineID == nil then
        return
    end
    local ItemID = tonumber(ItemDefineID.TypeSpecificID) or 0
    if ItemID <= 0 then
        return
    end
    -- 容量兜底：所有入口（含项目里十余处直调 AddItemV2 的旁路）都在这里注册一次。
    -- 放在最前面，弹药这类不进道具栏的物品也要兜住；延后检查见 TrimBackpackOverflow。
    self:TrimBackpackOverflow(ItemDefineID, ItemID)
    -- 预装枪先入包，初始装填由事务写入，不能走普通新枪的默认补弹。
    if self.DisplayLoadoutItemID == ItemID then return end
    -- 子弹这类不进道具栏的物品只留在背包
    if not self:IsPropBarEligible(ItemID) then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return
    end
    local InstanceID = tonumber(ItemDefineID.InstanceID) or 0
    local ItemType = tonumber(ItemDefineID.Type) or 0

    -- 武器：装槽交给引擎的自动装备（CanAutoEquip 放行），这里只处理两种落空的情况
    if Weapons.GetSlot(PlayerController, ItemID) ~= nil then
        -- 武器走引擎的自动装备（CanAutoEquip 放行），这里不再手动装
        local ExistingSlot = Weapons.GetItemSlotName(PlayerController, ItemID, InstanceID)
        if ExistingSlot ~= nil then
            ugcprint(string.format("[BP_UGCBackpack:OnAddItemV2] 武器已进槽 ItemID=%s slot=%s",
                tostring(ItemID), tostring(ExistingSlot)))
            return
        end
        -- 不在任何槽 = 道具栏满，只能进项目背包：统一走「武器进项目背包」接口。
        -- 新枪还没成型过，实例上没有弹匣记录，这里通常不会补弹——
        -- 它的那一匣由引擎在第一次装进槽位时给，正好一份，不会再重复
        if not Weapons.CanFitBar(PlayerController, nil) then
            self:SendWeaponToProjectBag(ItemType, ItemID, InstanceID)
        else
            -- 道具栏还有位置却没进槽：说明引擎的自动装备没成功，记一笔方便排查
            ugcprint(string.format("[BP_UGCBackpack:OnAddItemV2] 武器未进任何槽，但道具栏还有空位 ItemID=%s inst=%s",
                tostring(ItemID), tostring(InstanceID)))
        end
        return
    end

    -- 道具：进 Custom 空槽 + 设为手持（道具没有武器实体，不涉及弹药）
    local SlotName = Weapons.GetItemSlotName(PlayerController, ItemID, InstanceID)
    if SlotName == nil then
        -- 只进道具栏的物品（药品）绝不能留在背包：引擎的 AddItemV2 不看标签，
        -- 项目里还有十余处直接调它（宠物、怪物掉落、任务、天赋…），
        -- 所以这里必须兜底，不能只靠入口的 RejectIfBarCannotFit
        local bBarOnly = self:IsBackpackExcludedItem(ItemID)
        -- 道具栏容量口径：所有非空槽（含 Core 手持位）≤ MaxPropBarCount。
        -- 只看 FindFreeCustomSlot 会装出「1 Core + 4 Custom = 5 个」，超过 MaxPropBarCount=4
        -- （2026-11-16 实测：手持 M416 + Custom.Slot1~4 各一件）。
        if not Weapons.CanFitBar(PlayerController, PlayerState) then
            if bBarOnly then
                self:DiscardBackpackOnlyItem(PlayerController, ItemDefineID, ItemID)
            else
                ugcprint(string.format("[BP_UGCBackpack:OnAddItemV2] 道具栏已满，只进背包 ItemID=%s", tostring(ItemID)))
            end
            return
        end
        SlotName = Weapons.FindFreeCustomSlot(PlayerController)
        if SlotName == nil then
            if bBarOnly then
                self:DiscardBackpackOnlyItem(PlayerController, ItemDefineID, ItemID)
            else
                ugcprint(string.format("[BP_UGCBackpack:OnAddItemV2] 道具栏满，只进背包 ItemID=%s", tostring(ItemID)))
            end
            return
        end
        if UGCBackpackSystemV2.EquipItemV2(PlayerController, SlotName, ItemDefineID) ~= true then
            ugcprint(string.format("[BP_UGCBackpack:OnAddItemV2] 装槽失败 ItemID=%s slot=%s",
                tostring(ItemID), tostring(SlotName)))
            if bBarOnly then
                self:DiscardBackpackOnlyItem(PlayerController, ItemDefineID, ItemID)
            end
            return
        end
    end
    self:EquipToHand(SlotName)
    ugcprint(string.format("[BP_UGCBackpack:OnAddItemV2] 道具进栏并手持 ItemID=%s slot=%s", tostring(ItemID), tostring(SlotName)))
end

---只进道具栏的物品（药品）却被放进了背包：移除实例，能丢就丢到地上
---这里在 OnAddItemV2 回调里，立刻删同一实例可能与引擎的添加流程重入，
---所以延后一拍再删（一次性定时器，不做轮询）
---@param PlayerController PlayerController
---@param ItemDefineID FItemDefineID
---@param ItemID number
function BP_UGCBackpack:DiscardBackpackOnlyItem(PlayerController, ItemDefineID, ItemID)
    if self.ShopDeliveryItemID == ItemID then return end
    if PlayerController == nil or ItemDefineID == nil then
        return
    end
    local InstanceID = tostring(ItemDefineID.InstanceID or 0)
    UGCTimerUtility.CreateLuaTimer(0.05, function()
        if PlayerController == nil or not UE.IsValid(PlayerController) then
            return
        end
        local Count = tonumber(UGCBackpackSystemV2.GetItemCountByDefineIDV2(PlayerController, ItemDefineID)) or 0
        if Count <= 0 then
            return
        end
        local Ok, Removed = pcall(function()
            return UGCBackpackSystemV2.RemoveItemByDefineIDV2(PlayerController, ItemDefineID, Count)
        end)
        local n = Ok and (tonumber(Removed) or 0) or 0
        ugcprint(string.format("[BP_UGCBackpack:DiscardBackpackOnlyItem] 只进道具栏的物品进了背包，已移除 ItemID=%s inst=%s count=%s removed=%s",
            tostring(ItemID), InstanceID, tostring(Count), tostring(n)))
        if n > 0 then
            self:DropOverflowToGround(PlayerController, ItemID, n)
        end
    end, false, 'BackpackOnlyCleanup_' .. InstanceID)
end

---容量兜底：落位后引擎背包格数仍超过项目背包上限时，把本次这个新实例移除并丢到地上。
---引擎容量放大到 8+4 后不再替业务挡第 9 件，项目里十余处直调 AddItemV2 的旁路
---（任务 / 怪物掉落 / 宠物 / 天赋 / 武器技能组件 / 弹药退还等）都靠这里收口。
---为什么延后 0.3s：OnAddItemV2 早于引擎自动装备（实测同实例约 50ms 后才 EquipInstanceToSlot），
---此刻中转格还没腾出来，同步看 GetCellItemCount 会把正常「进背包 → 装进道具栏」的物品误判成超量。
---为什么只处理自己：批量发放时每个实例各注册一次，靠实时格数自然收敛，不会把背包压到上限以下；
---已装进装备槽的实例不占引擎格，直接跳过；不可丢弃的物品只告警不移除，避免物品凭空消失。
---@param ItemDefineID FItemDefineID
---@param ItemID number
function BP_UGCBackpack:TrimBackpackOverflow(ItemDefineID, ItemID)
    if self.ShopDeliveryItemID == ItemID then return end
    if ItemDefineID == nil then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    if PlayerController == nil or PlayerState == nil then
        return
    end
    local MaxBag = tonumber(PlayerState.MaxBackpackCount) or 0
    if MaxBag <= 0 then
        return
    end
    local InstanceID = tostring(ItemDefineID.InstanceID or 0)
    UGCTimerUtility.CreateLuaTimer(0.3, function()
        if PlayerController == nil or not UE.IsValid(PlayerController) then
            return
        end
        local Used = tonumber(UGCBackpackSystemV2.GetCellItemCount(PlayerController)) or 0
        if Used <= MaxBag then
            return
        end
        -- 已进装备槽 = 中转成功，不占引擎格
        local OkSlot, SlotName = pcall(function()
            return Weapons.GetItemSlotName(PlayerController, ItemID, tonumber(ItemDefineID.InstanceID) or 0)
        end)
        if OkSlot and SlotName ~= nil then
            return
        end
        local Count = tonumber(UGCBackpackSystemV2.GetItemCountByDefineIDV2(PlayerController, ItemDefineID)) or 0
        if Count <= 0 then
            return
        end
        if UGCItemSystemV2.ItemCanDropV2(ItemID) ~= true then
            ugcprint(string.format("[BP_UGCBackpack:TrimBackpackOverflow] 超出项目背包上限但物品不可丢弃，仅告警 ItemID=%s inst=%s used=%s max=%s",
                tostring(ItemID), InstanceID, tostring(Used), tostring(MaxBag)))
            return
        end
        local Ok, Removed = pcall(function()
            return UGCBackpackSystemV2.RemoveItemByDefineIDV2(PlayerController, ItemDefineID, Count)
        end)
        local n = Ok and (tonumber(Removed) or 0) or 0
        if n > 0 then
            ugcprint(string.format("[BP_UGCBackpack:TrimBackpackOverflow] 超出项目背包上限，已退回地面 ItemID=%s inst=%s used=%s max=%s removed=%s",
                tostring(ItemID), InstanceID, tostring(Used), tostring(MaxBag), tostring(n)))
            self:DropOverflowToGround(PlayerController, ItemID, n)
        end
    end, false, 'BackpackOverflowTrim_' .. InstanceID)
end

-- 说明：进道具栏统一在 OnAddItemV2 回调里完成（引擎对每个新建实例回调一次并带上 DefineID）。
-- 曾经在这里用 AddItemV2 的出参列表、以及延后重试来补装槽，都是绕远路，已移除。

---移除物品的回调（物品可能还有别的堆叠，交给 CleanupPropBar 判断）
---@param ItemDefineID FItemDefineID @物品实例ID
---@param Count number @本次移除数量
function BP_UGCBackpack:OnRemoveItemV2(ItemDefineID, Count)
    pcall(function()
        local Super = BP_UGCBackpack.SuperClass
        if Super ~= nil and Super.OnRemoveItemV2 ~= nil then
            Super.OnRemoveItemV2(self, ItemDefineID, Count)
        end
    end)
    if not UGCGameSystem.IsServer() then
        return
    end
    self:CleanupPropBar(ItemDefineID)
end


local Magazine = UGCGameSystem.UGCRequire("Script.Gameplay.Inventory.WeaponMagazine")
local Grant = UGCGameSystem.UGCRequire("Script.Gameplay.Inventory.InventoryGrant")
for name, method in pairs(Magazine) do BP_UGCBackpack[name] = method end
for name, method in pairs(Grant) do BP_UGCBackpack[name] = method end

return BP_UGCBackpack
