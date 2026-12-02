local Inventory = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.Inventory')
local Weapons = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
local Pack = UGCBackpackSystemV2
local Actions = {}

local function eligible(pc)
    if not pc:HasAuthority() then return false end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key) ~= 'number' or not UGCPlayerStateSystem.IsAlive(key) then return false end
    local gm = UGCGameSystem.GetGameMode()
    local capture = UGCGameSystem.UGCRequire('Script.Gameplay.Capture.CaptureService')
    local pushPull = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullService')
    return not capture.IsBusy(gm, key) and not pushPull.IsBusy(gm, key)
end

local function ownInstance(pc, itemType, itemId, instanceId)
    if type(itemId) ~= 'number' or type(instanceId) ~= 'number' or instanceId <= 0 then return end
    for _, define in ipairs(Pack.GetItemDefineIDsByIDV2(pc, itemId)) do
        if define.Type == itemType and define.InstanceID == instanceId
            and Pack.GetItemCountByDefineIDV2(pc, define) > 0 then
            return define
        end
    end
end

local function allowedSlot(pc, targetSlot)
    if type(targetSlot) ~= 'string' or targetSlot == '' then return false end
    for _, slot in ipairs(Weapons.GetBarSlotNames(pc)) do
        if slot == targetSlot then return true end
    end
    return false
end

function Actions.SelectWeapon(pc, itemType, itemId, instanceId)
    if not eligible(pc) or not ownInstance(pc, itemType, itemId, instanceId) then return false end
    local component = Inventory.GetComponent(pc)
    local slot = Weapons.GetItemSlotName(pc, itemId, instanceId)
    if component and slot then return component:EquipToHand(slot) end
    return false
end

function Actions.SelectItem(pc, itemId, slot)
    if not eligible(pc) or not allowedSlot(pc, slot) then return false end
    local item = Weapons.GetSlotItem(pc, slot)
    if not item or item.TypeSpecificID ~= itemId then return false end
    return Weapons.SelectItem(pc, itemId, slot)
end

function Actions.ReturnToBag(pc, slot, key)
    if not eligible(pc) or not allowedSlot(pc, slot) then return false end
    local item = Weapons.GetSlotItem(pc, slot)
    if not item or Weapons.Key(item) ~= key then return false end
    local component = Inventory.GetComponent(pc)
    return component and component:MoveBarToBag(slot) or false
end

function Actions.PutInBar(pc, slot, itemType, itemId, instanceId, swapKey)
    if not eligible(pc) or not ownInstance(pc, itemType, itemId, instanceId)
        or not Weapons.CanEnterPropBar(itemId) or Weapons.GetItemSlotName(pc, itemId, instanceId) then
        return false
    end
    local component = Inventory.GetComponent(pc)
    if not component then return false end
    if slot == 0 then slot = nil end
    if (slot == nil or slot == '') and type(swapKey) == 'string' and swapKey ~= '' then
        local id, instance = Weapons.ToItemID(swapKey), Weapons.ToInstanceID(swapKey)
        if not id or not instance then return false end
        slot = Weapons.GetItemSlotName(pc, id, instance)
        if not slot then return false end
    end
    if slot ~= nil and slot ~= '' and not allowedSlot(pc, slot) then return false end
    local old = slot and slot ~= '' and Weapons.GetSlotItem(pc, slot)
    if old then
        if not Weapons.CanEnterBackpack(old.TypeSpecificID) then return false end
        if type(swapKey) == 'string' and swapKey ~= '' and Weapons.Key(old) ~= swapKey then return false end
        if Weapons.IsCoreSlot(slot) then return component:SwapBagWithHand(slot, itemType, itemId, instanceId) end
        if not component:SwapBagBar(slot, itemType, itemId, instanceId) then return false end
    elseif slot and Weapons.IsCustomSlot(slot) then
        if not Weapons.CanFitBar(pc) or not component:EquipInstanceToSlot(slot, itemType, itemId, instanceId) then
            return false
        end
    else
        if not component:MoveBagToBar(itemType, itemId, instanceId) then return false end
        slot = Weapons.GetItemSlotName(pc, itemId, instanceId)
    end
    if slot then component:EquipToHand(slot) end
    return true
end

function Actions.Drop(pc, itemType, itemId, instanceId, count)
    if not eligible(pc) or type(count) ~= 'number' or count < 1 or count ~= math.floor(count) then return false end
    local define = ownInstance(pc, itemType, itemId, instanceId)
    if not define or not UGCItemSystemV2.ItemCanDropV2(itemId) then return false end
    count = math.min(count, Pack.GetItemCountByDefineIDV2(pc, define))
    if UGCItemSystemV2.ItemHasTagV2(itemId, 'Item.ShootWeapon') then
        count = 1
        local component = Inventory.GetComponent(pc)
        if not component or not Pack.CanDropItemV2(pc, define, count) then return false end
        component:SettleMagazineBeforeDrop(itemType, itemId, instanceId)
        define = ownInstance(pc, itemType, itemId, instanceId)
        if not define then return false end
    end
    return Pack.DropItemByDefineIDV2(pc, define, count) > 0
end

return Actions
