---@class UGCPlayerState_C:BP_UGCPlayerState_C
--Edit Below--
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryConfig')
local Weapons = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local State = {
    SchoolGold = Catalog.StartingGold,
    MaxBackpackCount = Config.BackpackCells,
    MaxPropBarCount = Config.PropBarCells,
    CurrentHeldItemID = -1,
    HospitalHandSelection = {-1, 0},
}

-- 首次属性复制可能先于 BeginPlay，委托按玩家实例创建并保留已有订阅。
local function ensureInventoryDelegates(self)
    self.PropBarUpdateDelegate = self.PropBarUpdateDelegate or UGCDelegateUtility.CreateLuaDelegate()
    self.HospitalHandUpdateDelegate = self.HospitalHandUpdateDelegate or UGCDelegateUtility.CreateLuaDelegate()
end

-- 玩家状态可用时重发已有余额，补足登录事件早于状态注册的情况。
function State:ReceiveBeginPlay()
    ensureInventoryDelegates(self)
    State.SuperClass.ReceiveBeginPlay(self)
    if self:HasAuthority() then
        UGCGameSystem.UGCRequire('Script.utils.HospitalShopService').SyncSchoolFunds(
            UGCGameSystem.GetGameMode(), UGCGameSystem.GetPlayerKeyByPlayerState(self), self)
    end
end

function State:GetReplicatedProperties()
    return 'MaxBackpackCount', 'MaxPropBarCount', 'CurrentHeldItemID', 'HospitalHandSelection', 'SchoolGold'
end

function State:OnRep_MaxBackpackCount()
    ensureInventoryDelegates(self)
    self.PropBarUpdateDelegate:Broadcast()
end

function State:SetMaxBackpackCount(count)
    if not self:HasAuthority() then return end
    self.MaxBackpackCount = count
    self:ForceNetUpdate()
end

function State:OnRep_MaxPropBarCount()
    ensureInventoryDelegates(self)
    self.PropBarUpdateDelegate:Broadcast()
end

function State:OnRep_HospitalHandSelection()
    ensureInventoryDelegates(self)
    if UGCGameSystem.GetLocalPlayerState() == self then self.HospitalHandUpdateDelegate:Broadcast() end
end

function State:OnRep_CurrentHeldItemID()
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerState(self)
    if not (pawn and UE.IsValid(pawn)) then
        local key = UGCGameSystem.GetPlayerKeyByPlayerState(self)
        if key and key >= 0 then pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(key) end
    end
    if pawn and UE.IsValid(pawn) then pawn:SetCurrentProp(self.CurrentHeldItemID) end
end

function State:SetCurrentHospitalItem(itemId, slotHint)
    if not self:HasAuthority() then return end
    itemId = tonumber(itemId) or -1
    local slot = 0
    if itemId > 0 then
        local pc = UGCGameSystem.GetPlayerControllerByPlayerState(self)
        if not pc then return end
        local selected = type(slotHint) == 'string' and Weapons.GetSlotItem(pc, slotHint)
        if selected and selected.TypeSpecificID == itemId then
            slot = slotHint
        else
            slot = Weapons.GetItemSlotName(pc, itemId, 0)
        end
        if not slot then return end
    else
        itemId = -1
    end
    if self.HospitalHandSelection[1] == itemId and self.HospitalHandSelection[2] == slot then return end
    self.HospitalHandSelection = {itemId, slot}
    self.CurrentHeldItemID = itemId
    self:OnRep_CurrentHeldItemID()
    self:ForceNetUpdate()
end

function State:EnsureHeldItemValid()
    if not self:HasAuthority() or self.CurrentHeldItemID <= 0 then return end
    local pc = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if not pc then return end
    local item = Weapons.GetSlotItem(pc, self.HospitalHandSelection[2])
    if not item or item.TypeSpecificID ~= self.CurrentHeldItemID or item.Count <= 0 then
        self:SetCurrentHospitalItem(-1)
    end
end

return State
