---@class UGCPlayerPawn_C:BP_UGCPlayerPawn_C
---@field Flashlight BP_FlashlightComponent_C
---@field CurrentPropMesh UStaticMeshComponent
---@field DefaultSceneRoot1 USceneComponent
--Edit Below--
local UGCPlayerPawn = {EscapeXGMFlight = false, bFlashlightBeamOn = false}
local Flight = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMFlight')
local InventoryConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryConfig')
local WeaponDamage = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.SchoolWeaponDamage')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local SfxMonitor = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxMonitor')
local WaterSplashEffect = '/Game/Arts_Effect/ParticleSystems/Share/P_Water_down_01.P_Water_down_01'
local WaterSplashMinFallSpeed = 120
local waterSplash

-- 处理原生触水边沿。一次入水只播一次，普通涉水和持续游泳不播。
local function onTouchWater(pawn, entering)
    if not entering then
        pawn.WaterSplashTouching = false
        return
    end
    if pawn.WaterSplashTouching then return end
    pawn.WaterSplashTouching = true
    if not pawn.CharacterMovement:IsFalling() and pawn:GetVelocity().Z > -WaterSplashMinFallSpeed then return end
    local water = pawn.swimComponet:GetWaterObject()
    if not UE.IsValid(water) then
        ugcprint('[SchoolWater] Native water object unavailable for splash')
        return
    end
    local position, surface = pawn:K2_GetActorLocation(), water:K2_GetActorLocation()
    position.Z = surface.Z + water.WaterSufaceOffset
    UGCGameSystem.SpawnEmitterAtLocation(pawn, waterSplash, position,
        {Pitch=0,Yaw=0,Roll=0}, {X=1,Y=1,Z=1}, true)
    -- 触水瞬间定位播放落水大水花音（S_Splash），并立即停掉本地玩家的高空下落风声（S_Fall）。
    Sfx.PlayAtLocation(pawn, 'S_Splash', position)
    if pawn == UGCGameSystem.GetLocalPlayerPawn() then
        SfxMonitor.NotifyWaterSplash(UGCGameSystem.GetLocalPlayerController())
    end
end

-- 在有画面的端订阅触水委托，粒子不走额外的网络 RPC。
local function bindWaterSplash(pawn)
    if KismetSystemLibrary.IsDedicatedServer(pawn) then return end
    local swim = pawn.swimComponet
    if not UE.IsValid(swim) or not swim.OnPlayerTouchWater then
        ugcprint('[SchoolWater] Native water delegate unavailable')
        return
    end
    if not UE.IsValid(waterSplash) then waterSplash = UE.LoadObject(WaterSplashEffect) end
    if not UE.IsValid(waterSplash) then
        ugcprint('[SchoolWater] Splash particle unavailable: ' .. WaterSplashEffect)
        return
    end
    swim.OnPlayerTouchWater:Add(onTouchWater, pawn)
    pawn.WaterSplashSwim = swim
end

function UGCPlayerPawn:ReceiveBeginPlay()
    self.bVaultIsOpen = true
    UGCPlayerPawn.SuperClass.ReceiveBeginPlay(self)
    bindWaterSplash(self)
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
    if UE.IsValid(self.WaterSplashSwim) then
        self.WaterSplashSwim.OnPlayerTouchWater:Remove(onTouchWater, self)
        self.WaterSplashSwim = nil
    end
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
    return {"__SubObjectRepList", "Lazy"}, 'EscapeXGMFlight', 'bFlashlightBeamOn'
end

-- 新进入可见范围时组件会直接读当前值，关闭通知同时清理已显示的远端光束。
function UGCPlayerPawn:OnRep_bFlashlightBeamOn()
    if UGCGameSystem.IsServer() then return end
    if not self.bFlashlightBeamOn and self.Flashlight and UE.IsValid(self.Flashlight) then
        self.Flashlight:ClearRemoteBeam()
    end
end

function UGCPlayerPawn:OnRep_EscapeXGMFlight()
    Flight.Apply(self, self.EscapeXGMFlight)
end


return UGCPlayerPawn
