-- 许可沿用所属项目。将展示商品的枪械预装配置转换为一笔可回滚的背包发放。
local Loadout = {}
local Rules = UGCGameSystem.UGCRequire('Script.utils.HospitalShopRandom')
local Delivery = UGCGameSystem.UGCRequire('Script.utils.HospitalShopDelivery')
local Inventory = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.Inventory')

-- 为指定商品读取弹量和配件配置。没有预装行的普通展示商品继续直接发货。
function Loadout.BuildPlan(commodity)
    local plan = Delivery.BuildPlan(commodity)
    local base, attachments, slots = nil, {}, {}
    for _, row in pairs(UGCGameSystem.GetTableData('Data/Table/Customized/YX_DisplayWeaponLoadoutTable')) do
        if row.CommodityID == commodity.CommodityID then
            if row.AttachmentItemID == 0 then
                assert(not base, 'duplicate display weapon base row')
                base = row
            else
                local slot, id = row.AttachmentSlot, row.AttachmentItemID
                assert(type(slot) == 'string' and slot ~= '' and not slots[slot]
                    and Rules.IsInteger(id, 1) and UGCItemSystemV2.ItemHasTagV2(id, 'Item.Attachments'),
                    'invalid or duplicate display weapon attachment slot: '..tostring(slot))
                slots[slot] = true
                attachments[#attachments + 1] = {ItemID = id, ItemNum = 1, Slot = slot}
            end
        end
    end
    if not base and #attachments == 0 then return plan end
    assert(base and commodity.ItemType == 2 and commodity.ItemNum == 1
        and Rules.IsInteger(base.InitialClip, 0) and Rules.IsInteger(base.ReserveAmmo, 0),
        'a display weapon preset requires one gun and valid ammo counts')

    local gun = UGCItemSystemV2.GetConfigItemHandleCDO(commodity.ItemID)
    assert(gun and Rules.IsInteger(gun.BulletID, 1)
        and Rules.IsInteger(gun.MaxBulletNumInOneClip, 1) and base.InitialClip <= gun.MaxBulletNumInOneClip,
        'invalid ammo or initial clip exceeds the base magazine')
    plan.InitialClip = base.InitialClip
    if base.ReserveAmmo > 0 then
        plan[#plan + 1] = {ItemID = gun.BulletID, ItemNum = base.ReserveAmmo}
    end
    table.sort(attachments, function(a,b) return a.Slot < b.Slot end)
    for _, attachment in ipairs(attachments) do plan[#plan + 1] = attachment end
    return plan
end

-- 发放一件不可堆叠的枪或配件，保存实例编号，避免跨原生调用持有临时 DefineID。
local function grantGear(pawn, component, item)
    local previous = component.DisplayLoadoutItemID
    component.DisplayLoadoutItemID = item.ItemID
    local ok, added, ids = pcall(Inventory.Grant, pawn, item.ItemID, 1)
    component.DisplayLoadoutItemID = previous
    assert(ok, added)
    local instance = ids and #ids == 1 and tonumber(ids[1].InstanceID)
    assert(added == 1 and instance and instance > 0,
        'could not add a distinct display gear instance: '..item.ItemID)
    return instance
end

-- 发放预装枪和备用弹，使用实际新建实例装配。记录本次绑定供事务失败时撤销。
function Loadout.Give(pawn, plan, transaction)
    local component = assert(Inventory.GetComponent(pawn))
    local pc = assert(UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(component))
    local weaponItemID = plan[1].ItemID
    local weaponID = grantGear(pawn, component, plan[1])
    transaction.WeaponInstanceID = weaponID
    transaction.AttachedSlots = {}
    local parts = {}
    for index = 2, #plan do
        local item = plan[index]
        if item.Slot then
            parts[#parts + 1] = {ItemID = item.ItemID, Slot = item.Slot, InstanceID = grantGear(pawn, component, item)}
        else
            Delivery.Give(pawn, {item})
        end
    end
    -- 先确认每个新物品都能落位，部分装配失败时仍有足够的槽位退回配件。
    for _, item in ipairs(parts) do
        local weapon = component:FindDefineIDByInstance(pc, weaponItemID, weaponID)
        local part = component:FindDefineIDByInstance(pc, item.ItemID, item.InstanceID)
        assert(weapon and part and UGCBackpackSystemV2.AttachEquipmentToTargetItem(pc, part, weapon, item.Slot),
            'could not attach purchased part to slot '..item.Slot)
        transaction.AttachedSlots[#transaction.AttachedSlots + 1] = item.Slot
    end
    local weapon = component:FindDefineIDByInstance(pc, weaponItemID, weaponID)
    assert(weapon and component:SetRecordedMagazine(weapon, plan.InitialClip), 'could not store purchased clip ammo')
end

-- 在成交后为未持武器的玩家切到本次购买的枪，沿用背包的武器切换和弹匣恢复流程。
function Loadout.EquipIfUnarmed(pc, pawn, transaction)
    local current = UGCWeaponManagerSystem.GetCurrentWeapon(pawn)
    if (current and UE.IsValid(current)) or pc.HospitalWeaponSwitchTimer then return end

    local itemID = transaction.DeliveryPlan[1].ItemID
    local instanceID = transaction.WeaponInstanceID
    local component = assert(Inventory.GetComponent(pawn))
    local weapon = assert(component:FindDefineIDByInstance(pc, itemID, instanceID),
        'could not find purchased weapon instance: '..instanceID)
    local weaponType = weapon.Type
    local weapons = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
    weapons.SelectGun(pc, weaponType, itemID, instanceID)
end

-- 先解除这笔交易安装的配件，再按实例快照撤销全部新增物品。
function Loadout.Rollback(pawn, before, transaction)
    local restored = true
    if transaction.WeaponInstanceID then
        local component = assert(Inventory.GetComponent(pawn))
        local pc = assert(UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(component))
        local weaponID = transaction.DeliveryPlan[1].ItemID
        for index = #transaction.AttachedSlots, 1, -1 do
            local weapon = component:FindDefineIDByInstance(pc, weaponID, transaction.WeaponInstanceID)
            if not weapon or not UGCBackpackSystemV2.DetachEquipmentToTargetItem(pc, weapon, transaction.AttachedSlots[index]) then
                restored = false
            end
        end
    end
    Delivery.Rollback(pawn, before)
    assert(restored, 'could not detach a purchased weapon attachment')
end

return Loadout
