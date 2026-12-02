local Inventory = {}
local Backpack = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.Inventory')
local CapacityBonus = 100000
local WeaponCheckSeconds = 0.1

local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

local function restoreGun(pawn)
    local previous = pawn.EscapeXGMAmmoWeapon
    if valid(previous) then UGCGunSystem.EnableInfiniteBullets(previous, pawn.EscapeXGMAmmoOriginal) end
    pawn.EscapeXGMAmmoWeapon, pawn.EscapeXGMAmmoOriginal = nil, nil
end

local function updateGun(pawn, class)
    local gun = UGCWeaponManagerSystem.GetCurrentWeapon(pawn)
    if gun == pawn.EscapeXGMAmmoWeapon then return end
    restoreGun(pawn)
    if valid(gun) and UE.IsA(gun, class) then
        pawn.EscapeXGMAmmoWeapon = gun
        pawn.EscapeXGMAmmoOriginal = gun:GetIsInfiniteBulletNum()
        UGCGunSystem.ForceReloadAndEnableInfiniteBullets(gun, true)
    end
end

local function returnConsumed(pawn, _, _, defineId, count)
    if not pawn.EscapeXGMFreeSupplies or not defineId or count <= 0 then return end
    local id = defineId.TypeSpecificID
    UGCTimerUtility.CreateLuaTimer(0.01, function()
        if valid(pawn) and Backpack.Grant(pawn, id, count) ~= count then
            ugcprint('[EscapeX GM] Could not return consumed item '..tostring(id))
        end
    end, false)
end

function Inventory.StopAmmo(pawn)
    local backpack = pawn.EscapeXGMConsumeBackpack
    if valid(backpack) then backpack.ItemConsumedDelegate:Remove(returnConsumed, pawn) end
    pawn.EscapeXGMConsumeBackpack = nil
    if pawn.EscapeXGMAmmoTimer then
        UGCTimerUtility.RemoveLuaTimer(pawn.EscapeXGMAmmoTimer)
        pawn.EscapeXGMAmmoTimer = nil
    end
    restoreGun(pawn)
end

function Inventory.SetFreeSupplies(pawn, enable)
    if not enable then
        Inventory.StopAmmo(pawn)
        pawn.EscapeXGMFreeSupplies = false
        return true
    end
    local class = UE.LoadClass('/Script/ShadowTrackerExtra.STExtraShootWeapon')
    local backpack = UGCBackPackSystem.GetBackpackComponent(pawn)
    if not valid(class) or not valid(backpack) then return false end
    local timer = UGCTimerUtility.CreateLuaTimer(WeaponCheckSeconds, function()
        if valid(pawn) then updateGun(pawn, class) end
    end, true, 'EscapeX.GM.Ammo')
    if not timer then return false end
    pawn.EscapeXGMAmmoTimer = timer
    pawn.EscapeXGMFreeSupplies = true
    pawn.EscapeXGMConsumeBackpack = backpack
    backpack.ItemConsumedDelegate:Add(returnConsumed, pawn)
    updateGun(pawn, class)
    return true
end

function Inventory.SetCapacityBonus(pawn, enable, controller)
    if enable == (pawn.EscapeXGMCapacityBonus ~= nil) then return true end
    local state = UGCGameSystem.GetPlayerStateByPlayerController(controller)
    if not valid(state) or not Backpack.GetComponent(controller) then
        ugcprint('[EscapeX GM] V2 backpack is unavailable')
        return false
    end

    local pack = UGCBackpackSystemV2
    local before = pack.GetCellCapacity(controller)
    local amount = enable and CapacityBonus or pawn.EscapeXGMCapacityBonus
    if not enable and pack.GetCellItemCount(controller) > state.MaxBackpackCount - amount then
        ugcprint('[EscapeX GM] Reduce carried items before restoring V2 capacity')
        return false
    end
    local change = enable and pack.AddMaxCellCapacity or pack.RemoveMaxCellCapacity
    local delta = enable and amount or -amount
    if not change(controller, amount) or pack.GetCellCapacity(controller) ~= before + delta then
        ugcprint('[EscapeX GM] V2 backpack capacity did not update')
        return false
    end
    state:SetMaxBackpackCount(state.MaxBackpackCount + delta)
    pawn.EscapeXGMCapacityBonus = enable and bonus or nil
    return true
end

return Inventory
