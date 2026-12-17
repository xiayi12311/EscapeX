---@class UGCPlayerPawn_C:BP_UGCPlayerPawn_C
---@field CurrentPropMesh UStaticMeshComponent
---@field DefaultSceneRoot1 USceneComponent
--Edit Below--
local Flight = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMFlight')
local InventoryConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryConfig')
local WeaponDamage = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.SchoolWeaponDamage')
local UGCPlayerPawn = {EscapeXGMFlight = false}

function UGCPlayerPawn:ReceiveBeginPlay()
    self.bVaultIsOpen = true
    self.IsOpenShovelAbility = true
    UGCPlayerPawn.SuperClass.ReceiveBeginPlay(self)
    local Loadout = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestLoadout')
    Loadout.Schedule(self)
    WeaponDamage.Bind(self)
    if not UGCGameSystem.IsServer() then
        local state = UGCGameSystem.GetPlayerStateByPlayerPawn(self)
        if state and UE.IsValid(state) then self:SetCurrentProp(state.CurrentHeldItemID) end
    end
end

-- 只在玩家承伤的服务端钩子应用波次怪倍率，木板和其他怪物走各自结算。
function UGCPlayerPawn:UGC_TakeDamageOverrideEvent(damage, damageType, instigator, causer, hit)
    local Engine = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEngineAdapter')
    return damage * Engine.GetPlayerDamageMultiplier(causer, instigator)
end

function UGCPlayerPawn:SetCurrentProp(itemId)
    if UGCGameSystem.IsServer() then return end
    local component = self.CurrentPropMesh
    if not (component and UE.IsValid(component)) then
        ugcprint('[SchoolInventory] pawn display component unavailable')
        return
    end
    -- 快速换道具时只应用最近一次异步加载。
    self.HeldItemVisualRevision = (self.HeldItemVisualRevision or 0) + 1
    local revision = self.HeldItemVisualRevision
    component:SetStaticMesh(nil)
    if not itemId or itemId <= 0 then return end
    local path = UGCItemSystemV2.GetPickupWrapperMeshPathV2(itemId)
    if type(path) ~= 'string' or path == '' then return end
    UGCObjectUtility.AsyncLoadObject(path, function(mesh)
        if not UE.IsValid(self) or revision ~= self.HeldItemVisualRevision or not UE.IsValid(component) then return end
        if not (mesh and UE.IsValid(mesh)) then
            ugcprint('[SchoolInventory] held item mesh unavailable for '..tostring(itemId))
            return
        end
        local camera = UGCGameSystem.GetLocalPlayerPawn() == self and self:GetActiveCamera()
        local onCamera = camera and UE.IsValid(camera)
        local parent = onCamera and camera or self.RootComponent
        if not parent or not component:K2_AttachToComponent(parent,'',2,2,0,false) then
            ugcprint('[SchoolInventory] could not attach held item '..tostring(itemId))
            return
        end
        local offset = onCamera and InventoryConfig.HeldItemViewOffset or InventoryConfig.HeldItemBodyOffset
        component:K2_SetRelativeLocation(offset,false,{},true)
        component:SetStaticMesh(mesh)
    end)
end

function UGCPlayerPawn:ReceiveEndPlay(Reason)
    Flight.StopInput(self)
    WeaponDamage.Clear(self)
    if self.EscapeXGMAmmoTimer then
        UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMInventory').StopAmmo(self)
    end
    local Loadout = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestLoadout')
    Loadout.Cancel(self)
    UGCPlayerPawn.SuperClass.ReceiveEndPlay(self, Reason)
end

--[[
function UGCPlayerPawn:ReceiveTick(DeltaTime)
    UGCPlayerPawn.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function UGCPlayerPawn:ReceiveEndPlay()
    UGCPlayerPawn.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function UGCPlayerPawn:GetAvailableServerRPCs()
    return
end
--]]

function UGCPlayerPawn:GetReplicatedProperties()
    return {"__SubObjectRepList", "Lazy"}, 'EscapeXGMFlight'
end

function UGCPlayerPawn:OnRep_EscapeXGMFlight()
    Flight.Apply(self, self.EscapeXGMFlight)
end


return UGCPlayerPawn
