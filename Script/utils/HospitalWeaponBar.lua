-- Guns remain in the engine backpack. This module only reads and selects them.
local Weapons = {}
local InventoryConfig = UGCGameSystem.UGCRequire("Script.Gameplay.Inventory.InventoryConfig")
local Slots = {
    {Name="EquipmentSlot.Core.MainSlot1",Enum="SWPS_MainShootWeapon1"},
    {Name="EquipmentSlot.Core.MainSlot2",Enum="SWPS_MainShootWeapon2"},
    {Name="EquipmentSlot.Core.SubSlot",Enum="SWPS_SubShootWeapon"}
}
local function Valid(Object) return Object ~= nil and UE.IsValid(Object) end
local ShootWeaponClass
function Weapons.Key(DefineID)
    if not DefineID or not DefineID.InstanceID or DefineID.InstanceID == 0 then return nil end
    return tostring(DefineID.Type)..":"..tostring(DefineID.TypeSpecificID)..":"..tostring(DefineID.InstanceID)
end
-- 返回匹配实例的原生武器及引擎槽位。枪械槽存在但实例尚未就绪时，只返回引擎槽位。
function Weapons.GetEquippedGun(Pawn, SlotName, EquippedKey)
    if not Valid(Pawn) then return end
    for _,Slot in ipairs(Slots) do
        if Slot.Name == tostring(SlotName) then
            local EngineSlot = ESurviveWeaponPropSlot[Slot.Enum]
            if not EquippedKey then return nil, EngineSlot end
            local Weapon = UGCWeaponManagerSystem.GetWeaponBySlot(Pawn, EngineSlot)
            if not Valid(Weapon) or Weapons.Key(Weapon:GetItemDefineID()) ~= EquippedKey then
                return nil, EngineSlot
            end
            return Weapon, EngineSlot
        end
    end
end

-- 读取槽位内指定武器的实弹数，供更换武器时记录。
local function ReadMagazine(Pawn, SlotName, EquippedKey)
    local Weapon = Weapons.GetEquippedGun(Pawn, SlotName, EquippedKey)
    if not Weapon then return end
    local Count = Weapon.CurBulletNumInClip
    if type(Count) ~= "number" or Count ~= Count or Count < 0 or Count == math.huge then return end
    return math.floor(Count)
end
local function RestoreMagazine(Pawn, Weapon, Key)
    local Counts = Pawn.HospitalMagazineCounts
    local Count = Counts and Counts[Key]
    if Count == nil then return true end
    local Capacity = UGCGunSystem.GetMaxBulletNumInOneClip(Weapon)
    if type(Capacity) ~= "number" or Capacity ~= Capacity or Capacity <= 0 or Capacity == math.huge then return false end
    Count = math.min(Count,math.floor(Capacity))
    -- 客户端创建时会先StopFire(0)，之后服务端才清空创建载荷。
    -- 仅改ClipID仍会被创建流程覆盖；保留缓存，等原生创建确认后再恢复一次。
    local CreateData = Weapon.OwnerClientCreateWeaponData
    if not CreateData then return false end
    local CreatingKey = Weapons.Key(CreateData.ID)
    if CreatingKey then
        if CreatingKey == Key then
            CreateData.ClientResetBulletNum = Count
            Weapon:ForceNetUpdate()
        end
        return false
    end
    -- 卸装时引擎已将弹匣退回背包；恢复必须转移弹药，不能凭空设置数量。
    local Entity = Weapon:GetShootWeaponEntityComponent()
    local AmmoID = Entity and Entity.BulletType and Entity.BulletType.TypeSpecificID
    local Current = Weapon.CurBulletNumInClip
    if type(AmmoID) ~= "number" or AmmoID <= 0 or type(Current) ~= "number" or Current < 0 then return false end
    if Current < Count then
        local Removed = UGCBackpackSystemV2.RemoveItemV2(Pawn, AmmoID, Count - Current)
        if type(Removed) ~= "number" then return false end
        Count = Current + Removed
    elseif Current > Count then
        local Added = UGCBackpackSystemV2.AddItemV2(Pawn, AmmoID, Current - Count)
        if type(Added) ~= "number" then return false end
        Count = Current - Added
    end
    Weapon:SetCurrentBulletNumInClipOnServerNew(Count, true, true, true)
    Weapon:ForceNetUpdate()
    Counts[Key] = nil
    ugcprint("[HospitalWeaponBar:RestoreMagazine] CreationConfirmed Instance="..Key.." Count="..tostring(Count))
    return true
end
function Weapons.GetSlot(Player, ItemID)
    for _,Name in ipairs(UGCBackpackSystemV2.GetEquipSlots(Player) or {}) do
        for _,Slot in ipairs(Slots) do
            if tostring(Name) == Slot.Name and UGCBackpackSystemV2.ItemCanEquipToSlot(Player,ItemID,Slot.Name) then return Slot.Name end
        end
    end
end
--#region 槽位驱动的道具栏
--道具栏 = 引擎装备槽的可视化：槽里有东西就占一格，没东西就是空槽
--顺序只在这里定默认值，客户端可以在此基础上自行重排（映射表存在客户端）

---默认显示顺序：手持位在前，存放位在后
local BarSlotOrder = {
    "EquipmentSlot.Core.MainSlot1",
    "EquipmentSlot.Core.SubSlot",
    "EquipmentSlot.Core.MeleeSlot",
    "EquipmentSlot.Custom.Slot1",
    "EquipmentSlot.Custom.Slot2",
    "EquipmentSlot.Custom.Slot3",
    "EquipmentSlot.Custom.Slot4",
}

local function BarSlotOrderIndex(SlotName)
    for Index, Value in ipairs(BarSlotOrder) do
        if Value == SlotName then
            return Index
        end
    end
    return #BarSlotOrder + 1
end

---道具栏涉及的全部槽位名（按默认顺序）
---以引擎的 GetEquipSlots 为准：没配的槽不会出现在这里，也不参与计数
---@param Player UObject PlayerController 或 PlayerState
---@return table @槽位名数组
function Weapons.GetBarSlotNames(Player)
    local Result = {}
    for _, Name in ipairs(UGCBackpackSystemV2.GetEquipSlots(Player) or {}) do
        local SlotName = tostring(Name)
        if SlotName ~= "" then
            table.insert(Result, SlotName)
        end
    end
    table.sort(Result, function(A, B)
        local IA, IB = BarSlotOrderIndex(A), BarSlotOrderIndex(B)
        if IA ~= IB then
            return IA < IB
        end
        return A < B
    end)
    return Result
end

---该槽是不是手持位（Core 槽）
---@param SlotName string
---@return boolean
function Weapons.IsCoreSlot(SlotName)
    return type(SlotName) == "string" and string.find(SlotName, ".Core.", 1, true) ~= nil
end

---该槽是不是存放位（Custom 槽）
---@param SlotName string
---@return boolean
function Weapons.IsCustomSlot(SlotName)
    return type(SlotName) == "string" and string.find(SlotName, ".Custom.", 1, true) ~= nil
end

---某槽里装备着什么；空槽返回 nil
---引擎给的结构体是临时视图，这里当场把标量取出来，不要跨帧持有
---@param Player UObject PlayerController 或 PlayerState
---@param SlotName string
---@return table|nil @{SlotName, Type, TypeSpecificID, InstanceID, Count}
function Weapons.GetSlotItem(Player, SlotName)
    if Player == nil or type(SlotName) ~= "string" or SlotName == "" then
        return nil
    end
    local DefineID = UGCBackpackSystemV2.GetEquippedItemBySlotName(Player, SlotName)
    if DefineID == nil then
        return nil
    end
    local ItemID = tonumber(DefineID.TypeSpecificID) or 0
    local InstanceID = tonumber(DefineID.InstanceID) or 0
    if ItemID <= 0 or InstanceID == 0 then
        return nil
    end
    local Count = tonumber(UGCBackpackSystemV2.GetItemCountByDefineIDV2(Player, DefineID)) or 1
    return {
        SlotName = SlotName,
        Type = tonumber(DefineID.Type) or 0,
        TypeSpecificID = ItemID,
        InstanceID = InstanceID,
        Count = Count,
    }
end

---所有非空槽（数组顺序即默认格位顺序）
---@param Player UObject PlayerController 或 PlayerState
---@return table @{ {SlotName, Type, TypeSpecificID, InstanceID, Count}, ... }
function Weapons.GetNonEmptySlots(Player)
    local Result = {}
    for _, SlotName in ipairs(Weapons.GetBarSlotNames(Player)) do
        local Item = Weapons.GetSlotItem(Player, SlotName)
        if Item ~= nil then
            table.insert(Result, Item)
        end
    end
    return Result
end

---非空槽数量：道具栏「已占格数」的唯一口径（手持武器也算一格）
---@param Player UObject PlayerController 或 PlayerState
---@return number
function Weapons.GetNonEmptySlotCount(Player)
    local Count = 0
    for _, SlotName in ipairs(Weapons.GetBarSlotNames(Player)) do
        if Weapons.GetSlotItem(Player, SlotName) ~= nil then
            Count = Count + 1
        end
    end
    return Count
end

---某物品实例当前装在哪个槽；没装槽返回 nil
---手持记录只存槽位名，槽位名永远由物品实际所在的槽反推，不信任外部传入的格位
---@param Player UObject PlayerController 或 PlayerState
---@param ItemID number
---@param InstanceID number|nil 0/nil 表示同类物品任意实例
---@return string|nil
function Weapons.GetItemSlotName(Player, ItemID, InstanceID)
    local WantItem = tonumber(ItemID) or 0
    if WantItem <= 0 then
        return nil
    end
    local WantInstance = tonumber(InstanceID) or 0
    for _, SlotName in ipairs(Weapons.GetBarSlotNames(Player)) do
        local Item = Weapons.GetSlotItem(Player, SlotName)
        if Item ~= nil and Item.TypeSpecificID == WantItem
            and (WantInstance <= 0 or Item.InstanceID == WantInstance) then
            return SlotName
        end
    end
    return nil
end

---第一个空的 Custom 槽（新物品进道具栏统一落这里）；全满返回 nil
---@param Player UObject PlayerController 或 PlayerState
---@return string|nil
function Weapons.FindFreeCustomSlot(Player)
    for _, SlotName in ipairs(Weapons.GetBarSlotNames(Player)) do
        if Weapons.IsCustomSlot(SlotName) and Weapons.GetSlotItem(Player, SlotName) == nil then
            return SlotName
        end
    end
    return nil
end

---道具栏还能不能再放一格（非空槽数 < MaxPropBarCount）
---@param Player UObject PlayerController 或 PlayerState
---@param PlayerState UGCPlayerState|nil
---@return boolean
function Weapons.CanFitBar(Player, PlayerState)
    local State = PlayerState
    if State == nil and Player ~= nil then
        State = UGCGameSystem.GetPlayerStateByPlayerController(Player)
    end
    local Max = tonumber(State and State.MaxPropBarCount or 0) or 0
    if Max <= 0 then
        return true
    end
    return Weapons.GetNonEmptySlotCount(Player) < Max
end
--#endregion 槽位驱动的道具栏

---道具栏选中引擎背包里的物品（非武器）：收枪后把它设为“手中道具”
---物品模型由 Pawn:SetCurrentProp 按该物品的拾取物模型显示；再点一次同一个＝放下
---@param PC UObject PlayerController
---@param InItemID number 物品ID；-1 表示放下
---@param InSlotKey string|number|nil 点中的槽位名（新）或格位序号（旧，仅作兼容）
function Weapons.SelectItem(PC, InItemID, InSlotKey)
    if not PC:HasAuthority() or not Valid(PC.PlayerState) then return end
    Weapons.CancelSwitch(PC)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not Valid(Pawn) or not UGCGenericCharacterSystem.IsAlive(Pawn) then return end
    local PS = PC.PlayerState
    local ItemID = tonumber(InItemID) or -1
    if ItemID < 1 then ItemID = -1 end
    local SlotIndex = tonumber(InSlotKey) or 0
    if SlotIndex < 1 then SlotIndex = 0 end
    -- 当前手持的就是它：再点一次算放下；传的是槽位名且指向另一个槽，则算切到那一件
    if ItemID > 0 and PS.CurrentHeldItemID == ItemID then
        local Hand = PS.HospitalHandSelection
        local HeldSlotName = type(Hand) == "table" and (Hand[2] or 0) or 0
        local bSameSlot = true
        if type(InSlotKey) == "string" and InSlotKey ~= ""
            and type(HeldSlotName) == "string" and HeldSlotName ~= "" then
            bSameSlot = (HeldSlotName == InSlotKey)
        end
        if bSameSlot then
            ItemID = -1
        end
    end
    if ItemID < 1 then
        SlotIndex = 0
    end
    if ItemID > 0 then
        local Owned = false
        for _, Inst in ipairs(Weapons.GetItemInstances(PC, ItemID)) do
            if Inst.Count > 0 then
                Owned = true
                break
            end
        end
        if not Owned then return PC:RPC_Client_PopupTip("该物品已不在背包中") end
        Weapons.Holster(Pawn)
    end
    PS:SetCurrentHospitalItem(ItemID, InSlotKey)
    ugcprint("[HospitalWeaponBar:SelectItem] Item="..tostring(ItemID).." slot="..tostring(SlotIndex))
end

---把各种形式的物品标识归一成 ItemID（配置ID）
---接受数字、DefineID 结构、Weapons.Key 字符串（"类型:物品ID[:实例]"）
---@param InValue number|table|string
---@return number|nil
function Weapons.ToItemID(InValue)
    if type(InValue) == "number" then
        return InValue > 0 and InValue or nil
    end
    if type(InValue) == "table" then
        return tonumber(InValue.TypeSpecificID)
    end
    if type(InValue) == "string" then
        local First = string.find(InValue, ":", 1, true)
        if First == nil then
            return tonumber(InValue)
        end
        local Second = string.find(InValue, ":", First + 1, true)
        local Segment = Second and string.sub(InValue, First + 1, Second - 1) or string.sub(InValue, First + 1)
        return tonumber(Segment)
    end
    return nil
end

---把各种形式的物品标识归一成实例ID（"类型:物品ID:实例" 的第三段）
---@param InValue number|table|string
---@return number|nil
function Weapons.ToInstanceID(InValue)
    if type(InValue) == "table" then
        return tonumber(InValue.InstanceID)
    end
    if type(InValue) == "string" then
        local First = string.find(InValue, ":", 1, true)
        local Second = First and string.find(InValue, ":", First + 1, true)
        if Second == nil then
            return nil
        end
        return tonumber(string.sub(InValue, Second + 1))
    end
    return nil
end

---把 PlayerState 也统一成 PlayerController（引擎的背包接口只吃 PC）
---@param Player UObject PlayerController 或 PlayerState
---@return UObject|nil
local function AsPlayerController(Player)
    if Player == nil then
        return nil
    end
    if Player.MaxPropBarCount ~= nil then
        return UGCGameSystem.GetPlayerControllerByPlayerState(Player)
    end
    return Player
end

---背包里该物品的有效实例（按实例ID升序；道具栏的第 k 格对应第 k 个实例）
---@param Player UObject PlayerController 或 PlayerState
---@param InItemID number 物品配置ID
---@return table @{ {Type, ItemID, InstanceID, Count}, ... }
function Weapons.GetItemInstances(Player, InItemID)
    local Result = {}
    if type(InItemID) ~= "number" or InItemID <= 0 then
        return Result
    end
    local PlayerController = AsPlayerController(Player)
    if PlayerController == nil or not Valid(PlayerController) then
        return Result
    end
    for _, DefineID in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(PlayerController, InItemID) or {}) do
        local Count = UGCBackpackSystemV2.GetItemCountByDefineIDV2(Player, DefineID)
        if type(Count) == "number" and Count > 0 then
            table.insert(Result, {
                Type = DefineID.Type,
                ItemID = DefineID.TypeSpecificID,
                InstanceID = DefineID.InstanceID,
                Count = Count,
            })
        end
    end
    table.sort(Result, function(A, B) return (A.InstanceID or 0) < (B.InstanceID or 0) end)
    return Result
end

---物品是否带 Tags 里的任意一个标签（Tags 未配置时一律按“没命中”处理）
---@param ItemID number
---@param Tags table|nil
---@return boolean
function Weapons.ItemHasAnyTag(ItemID, Tags)
    if type(ItemID) ~= "number" or ItemID <= 0 or type(Tags) ~= "table" then
        return false
    end
    for _, Tag in ipairs(Tags) do
        local Ok, bHit = pcall(function()
            return UGCItemSystemV2.ItemHasTagV2(ItemID, Tag)
        end)
        if Ok and bHit == true then
            return true
        end
    end
    return false
end

---该物品能否放进道具栏：命中 InventoryConfig.PropBarExcludedTags（默认子弹）就不行
---拖拽落点的许可统一走这里，不再按物品类型写死
---@param ItemID number
---@return boolean
function Weapons.CanEnterPropBar(ItemID)
    local Tags = (InventoryConfig ~= nil) and InventoryConfig.PropBarExcludedTags or nil
    if type(Tags) ~= "table" then
        -- 配置没读到就按「不排除」处理：不能因为读配置失败把所有物品都判成禁拖
        return true
    end
    return not Weapons.ItemHasAnyTag(ItemID, Tags)
end

---该物品能否放进背包：命中 InventoryConfig.BackpackExcludedTags（如药品）就只能待在道具栏
---@param ItemID number
---@return boolean
function Weapons.CanEnterBackpack(ItemID)
    local Tags = (InventoryConfig ~= nil) and InventoryConfig.BackpackExcludedTags or nil
    if type(Tags) ~= "table" then
        return true
    end
    return not Weapons.ItemHasAnyTag(ItemID, Tags)
end

local function WithOwned(Player, Type, ItemID, InstanceID, Callback)
    -- Consume the native struct within the query scope; never capture it in a timer/UI.
    for _,DefineID in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(Player,ItemID) or {}) do
        if DefineID.Type == Type and DefineID.TypeSpecificID == ItemID and DefineID.InstanceID == InstanceID
            and Weapons.GetSlot(Player,ItemID) and UGCBackpackSystemV2.GetItemCountByDefineIDV2(Player,DefineID) > 0 then
            if Callback then Callback(DefineID) end
            return true
        end
    end
    return false
end
function Weapons.GetCurrentKey(Pawn)
    if not Valid(Pawn) then return nil end
    local Weapon = UGCWeaponManagerSystem.GetCurrentWeapon(Pawn)
    return Valid(Weapon) and Weapons.Key(Weapon:GetItemDefineID()) or nil
end
function Weapons.RefreshGMInfiniteBullets(Pawn)
    local Previous = Pawn.GMInfiniteBulletWeapon
    local Current = Pawn.bGMInfiniteBullets and UGCWeaponManagerSystem.GetCurrentWeapon(Pawn) or nil
    if Previous == Current then return end

    Pawn.GMInfiniteBulletWeapon = nil
    if Valid(Previous) then UGCGunSystem.EnableInfiniteBullets(Previous, false) end
    if not Valid(Current) then return end
    ShootWeaponClass = ShootWeaponClass or UE.LoadClass("/Script/ShadowTrackerExtra.STExtraShootWeapon")
    if not Valid(ShootWeaponClass) then
        ugcprint("[GM] 无法加载射击武器类型，未启用无限子弹")
        return
    end
    if not UE.IsA(Current, ShootWeaponClass) or Current:GetIsInfiniteBulletNum() then return end
    if Current.CurBulletNumInClip == 0 then
        UGCGunSystem.ForceReloadAndEnableInfiniteBullets(Current, true)
    else
        UGCGunSystem.EnableInfiniteBullets(Current, true)
    end
    Pawn.GMInfiniteBulletWeapon = Current
end

function Weapons.SetGMInfiniteBullets(Pawn, bEnabled)
    if not Valid(Pawn) or not Pawn:HasAuthority() then return end
    Pawn.bGMInfiniteBullets = bEnabled
    Weapons.RefreshGMInfiniteBullets(Pawn)
end

function Weapons.CancelSwitch(PC)
    PC.HospitalWeaponSwitchSerial = (PC.HospitalWeaponSwitchSerial or 0)+1
    if PC.HospitalWeaponSwitchTimer then UGCTimerUtility.RemoveLuaTimer(PC.HospitalWeaponSwitchTimer) PC.HospitalWeaponSwitchTimer = nil end
end
function Weapons.Holster(Pawn, bImmediate)
    if not Valid(Pawn) then return end
    local Weapon = UGCWeaponManagerSystem.GetCurrentWeapon(Pawn)
    if not Valid(Weapon) then return end
    local NoneSlot = (ESurviveWeaponPropSlot and ESurviveWeaponPropSlot.SWPS_None) or 0
    if bImmediate then
        UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn, NoneSlot, false)
        return
    end
    local Now,Key = UGCGameSystem.GetTimeSeconds(Pawn),Weapons.Key(Weapon:GetItemDefineID())
    -- Repeated selections must not restart the same in-progress holster animation.
    if Pawn.HospitalHolsterKey == Key and (Pawn.HospitalHolsterUntil or 0) > Now then return end
    local Duration = Weapon:GetSwitchFromIdleToBackpackTime(true)
    if type(Duration) ~= "number" or Duration ~= Duration or Duration < 0 or Duration == math.huge then
        ugcprint("[HospitalWeaponBar:Holster] Invalid animation duration="..tostring(Duration))
        Duration = 0.5
    end
    Pawn.HospitalHolsterKey,Pawn.HospitalHolsterUntil = Key,Now+Duration
    -- 收枪必须切到「空手」槽：CurrentWeaponAttachToBack 只播"收到背后"的动作，
    -- 当前武器仍然是枪，引擎继续把枪挂在手上 —— 看着就是"同时拿着药品和枪"
    local Ok, Err = pcall(function()
        UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn, NoneSlot, true)
    end)
    if not Ok then
        ugcprint("[HospitalWeaponBar:Holster] 切空手失败，退回仅收枪表现："..tostring(Err))
        UGCWeaponManagerSystem.CurrentWeaponAttachToBack(Pawn)
    end
end
function Weapons.SelectGun(PC, Type, ItemID, InstanceID)
    if not PC:HasAuthority() or not Valid(PC.PlayerState) then return end
    Weapons.CancelSwitch(PC)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not Valid(Pawn) or not UGCGenericCharacterSystem.IsAlive(Pawn) then return end
    if not WithOwned(PC,Type,ItemID,InstanceID) then return PC:RPC_Client_PopupTip("该武器已不在背包中") end
    local Key = Weapons.Key({Type=Type,TypeSpecificID=ItemID,InstanceID=InstanceID})
    if Weapons.GetCurrentKey(Pawn) == Key then
        PC.PlayerState:SetCurrentHospitalItem(-1)
        Weapons.Holster(Pawn)
        return
    end
    local Serial,PS = PC.HospitalWeaponSwitchSerial,PC.PlayerState
    local function IsSelectionCurrent()
        if not Valid(PC) or Serial ~= PC.HospitalWeaponSwitchSerial then return false end
        if not Valid(Pawn) or PC.PlayerState ~= PS or UGCGameSystem.GetPlayerPawnByPlayerController(PC) ~= Pawn
            or not UGCGenericCharacterSystem.IsAlive(Pawn) then Weapons.CancelSwitch(PC) return false end
        return true
    end
    local function BeginDraw()
        if not IsSelectionCurrent() then return end
        if not WithOwned(PC,Type,ItemID,InstanceID) then Weapons.CancelSwitch(PC) return end
        local SlotName
        WithOwned(PC,Type,ItemID,InstanceID,function(DefineID)
            SlotName = UGCBackpackSystemV2.GetItemEquippingSlot(PC,DefineID)
        end)
        -- 武器可能还待在道具栏的 Custom 槽里：先卸下来，下面才能把它装进 Core 槽。
        -- 不卸的话 GetItemEquippingSlot 返回的槽不在武器槽表里，会被判成「无法装备」。
        if SlotName and tostring(SlotName) ~= "" then
            local bCore = false
            for _,Slot in ipairs(Slots) do
                if Slot.Name == tostring(SlotName) then bCore = true end
            end
            if not bCore then
                -- 统一走背包组件的卸载入口：它会在卸下前把弹匣记进实例并清零
                local BackpackComp = UGCBackpackSystemV2.GetBackpackComponentV2(PC)
                if BackpackComp == nil or BackpackComp.UnloadSlot == nil
                    or BackpackComp:UnloadSlot(tostring(SlotName)) ~= true then
                    return PC:RPC_Client_PopupTip("暂时无法装备该武器")
                end
                SlotName = nil
            end
        end
        if not SlotName or tostring(SlotName) == "" then
            local EmptySlot,OccupiedSlot
            -- Use only configured slots. Prefer empty; otherwise let EquipItemV2 return the old gun to the backpack.
            for _,Name in ipairs(UGCBackpackSystemV2.GetEquipSlots(PC) or {}) do
                for _,Slot in ipairs(Slots) do
                    if tostring(Name) == Slot.Name and UGCBackpackSystemV2.ItemCanEquipToSlot(PC,ItemID,Slot.Name) then
                        local Equipped = UGCBackpackSystemV2.GetEquippedItemBySlotName(PC,Slot.Name)
                        if Weapons.Key(Equipped) then OccupiedSlot = OccupiedSlot or Slot.Name else EmptySlot = EmptySlot or Slot.Name end
                    end
                end
            end
            local TargetSlot = EmptySlot or OccupiedSlot
            if TargetSlot then
                local Equipped = UGCBackpackSystemV2.GetEquippedItemBySlotName(PC,TargetSlot)
                local EquippedKey = Weapons.Key(Equipped)
                local Count = ReadMagazine(Pawn,TargetSlot,EquippedKey)
                WithOwned(PC,Type,ItemID,InstanceID,function(DefineID)
                    if UGCBackpackSystemV2.EquipItemV2(PC,TargetSlot,DefineID) then
                        SlotName = TargetSlot
                        if Count ~= nil then
                            -- Re-equipping respawns used guns with zero rounds. Commit only after a successful replacement.
                            -- Keep scalar counts per item on this Pawn; a respawn must not inherit them.
                            Pawn.HospitalMagazineCounts = Pawn.HospitalMagazineCounts or {}
                            Pawn.HospitalMagazineCounts[EquippedKey] = Count
                        end
                    end
                end)
            end
        end
        local EngineSlot
        for _,Slot in ipairs(Slots) do if Slot.Name == tostring(SlotName) then EngineSlot = ESurviveWeaponPropSlot[Slot.Enum] end end
        if not EngineSlot then return PC:RPC_Client_PopupTip("暂时无法装备该武器") end
        local Attempts = 0
        local SwitchTimer
        local function TrySwitch()
            if not Valid(PC) or Serial ~= PC.HospitalWeaponSwitchSerial then
                if SwitchTimer then UGCTimerUtility.RemoveLuaTimer(SwitchTimer) end
                return true
            end
            if not Valid(Pawn) or PC.PlayerState ~= PS or UGCGameSystem.GetPlayerPawnByPlayerController(PC) ~= Pawn
                or not UGCGenericCharacterSystem.IsAlive(Pawn) then Weapons.CancelSwitch(PC) return true end
            if not WithOwned(PC,Type,ItemID,InstanceID) then Weapons.CancelSwitch(PC) return true end
            local Weapon = UGCWeaponManagerSystem.GetWeaponBySlot(Pawn,EngineSlot)
            if Valid(Weapon) and Weapons.Key(Weapon:GetItemDefineID()) == Key and RestoreMagazine(Pawn,Weapon,Key) then
                Weapons.CancelSwitch(PC)
                PS:SetCurrentHospitalItem(-1)
                UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn,EngineSlot,true)
                ugcprint("[HospitalWeaponBar:SelectGun] Switch Instance="..Key)
                return true
            end
            Attempts = Attempts+1
            if Attempts >= 100 then
                Weapons.CancelSwitch(PC)
                PC:RPC_Client_PopupTip("武器尚未就绪，请再试一次")
                return true
            end
            return false
        end
        if not TrySwitch() then
            SwitchTimer = UGCTimerUtility.CreateLuaTimer(0.05,TrySwitch,true)
            PC.HospitalWeaponSwitchTimer = SwitchTimer
        end
    end
    -- Do not replace the old gun's slot until its holster animation has finished.
    if Weapons.GetCurrentKey(Pawn) and Weapons.Holster(Pawn) == false then return end
    local Remaining = (Pawn.HospitalHolsterUntil or 0)-UGCGameSystem.GetTimeSeconds(Pawn)
    if Remaining > 0 then
        local HolsterTimer
        HolsterTimer = UGCTimerUtility.CreateLuaTimer(Remaining,function()
            if HolsterTimer then UGCTimerUtility.RemoveLuaTimer(HolsterTimer) end
            if not IsSelectionCurrent() then return end
            PC.HospitalWeaponSwitchTimer = nil
            BeginDraw()
        end,false)
        PC.HospitalWeaponSwitchTimer = HolsterTimer
        ugcprint("[HospitalWeaponBar:SelectGun] Holster before draw Instance="..Key.." Wait="..tostring(Remaining))
    else
        BeginDraw()
    end
end
return Weapons
