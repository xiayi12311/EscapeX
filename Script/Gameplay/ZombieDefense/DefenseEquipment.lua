-- EscapeX 项目源码。保存每局喷射器领取资格，并事务化发放装备和燃料。
local Delivery = UGCGameSystem.UGCRequire('Script.utils.HospitalShopDelivery')
local Team = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTeamPolicy')
local Equipment = {}

-- 发布仍可领取的队员列表。客户端只用它决定交互提示和箱顶展示。
local function publish(run)
    local keys = {}
    for key in pairs(run.FlamethrowerClaims) do keys[#keys + 1] = key end
    table.sort(keys)
    run.StartPoint:SetDefenseRewardState({RunId = run.Session.InstanceId, Keys = keys})
end

-- 在第五波之前记录当时在线且存活的参战者。计划中的物品和数量以服务端配置为准。
function Equipment.Unlock(gm, encounterId, run, config)
    run.FlamethrowerClaims = {}
    local gun = UGCItemSystemV2.GetConfigItemHandleCDO(config.WeaponItemId)
    local fuel = UGCItemSystemV2.GetConfigItemHandleCDO(config.FuelItemId)
    if not KismetSystemLibrary.IsValid(gun) or not KismetSystemLibrary.IsValid(fuel)
        or gun.BulletID ~= config.FuelItemId then
        ugcprint('[ZombieDefense] Invalid flamethrower reward configuration: ' .. encounterId)
        return
    end
    run.FlamethrowerPlan = {{ItemID = config.WeaponItemId, ItemNum = 1},
        {ItemID = config.FuelItemId, ItemNum = config.FuelCount}}
    for _, key in ipairs(Team.GetLivingKeys(gm, encounterId)) do
        run.FlamethrowerClaims[key] = {}
    end
    publish(run)
end

-- 关闭本局尚未领取的补给。供团灭和重置路径调用。
function Equipment.Close(run)
    if not run.FlamethrowerClaims then return end
    run.FlamethrowerClaims = nil
    if KismetSystemLibrary.IsValid(run.StartPoint) then run.StartPoint:SetDefenseRewardState({}) end
end

-- 在玩家背包内同时交付两类物品。失败回滚到申请前的实例数量，成功后消费资格。
function Equipment.Claim(run, key, pawn)
    local claim = run.FlamethrowerClaims and run.FlamethrowerClaims[key]
    if not claim then return false, 'REWARD_UNAVAILABLE' end
    if claim.Busy then return false, 'REWARD_BUSY' end
    claim.Busy = true
    local ok, before = pcall(Delivery.Snapshot, pawn, run.FlamethrowerPlan)
    if not ok then
        claim.Busy = false
        ugcprint('[ZombieDefense] Reward snapshot failed: player=' .. key .. ' reason=' .. tostring(before))
        return false, 'REWARD_INVENTORY_UNAVAILABLE'
    end
    local given, reason = pcall(Delivery.Give, pawn, run.FlamethrowerPlan)
    if given then
        run.FlamethrowerClaims[key] = nil
        publish(run)
        return true, 'REWARD_RECEIVED'
    end
    local restored, restoreError = pcall(Delivery.Rollback, pawn, before)
    if not restored then
        run.FlamethrowerClaims[key] = nil
        publish(run)
        ugcprint('[ZombieDefense] Reward rollback failed: player=' .. key .. ' grant=' .. tostring(reason)
            .. ' rollback=' .. tostring(restoreError))
        return false, 'REWARD_INVENTORY_UNAVAILABLE'
    end
    claim.Busy = false
    ugcprint('[ZombieDefense] Reward delivery refunded: player=' .. key .. ' reason=' .. tostring(reason))
    return false, 'REWARD_NO_SPACE'
end

return Equipment
