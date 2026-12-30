-- 本文件遵循 EscapeX 项目的授权约定。
-- 管理最终 Boss 二阶段腐蚀毒雨召唤小怪的生成、名额统计与清理，保持 DefenseService 职责清晰且行数受控。
local Engine = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEngineAdapter')
local BossConfig = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.BossDualPhaseConfig')

local Summon = {}

-- 统一销毁当前对局中由二阶段腐蚀毒雨召唤的全部存活小怪，并停止其周期锁敌刷新定时器。
function Summon.Clear(run)
    Engine.StopBossSummonTargeting(run)
    if not run or not run.BossSummons then return end
    for actor in pairs(run.BossSummons) do
        Engine.Release(actor)
        if KismetSystemLibrary.IsValid(actor) then actor:K2_DestroyActor() end
    end
    run.BossSummons = {}
end

-- 在毒雨投射物落点尝试召唤普通僵尸并绑定锁敌刷新；受 Boss 二阶段存活与最大同场数量约束。
function Summon.SpawnAtImpact(service, impactLocation)
    if not service or service.Closed or type(impactLocation) ~= 'table' then
        return false, 'SERVICE_UNAVAILABLE'
    end
    local summonCfg = BossConfig.Phase2 and BossConfig.Phase2.PoisonRainSummon
    if not summonCfg then return false, 'SUMMON_CONFIG_MISSING' end
    local countPerProj = tonumber(summonCfg.CountPerProjectile) or 1
    local maxAlive = tonumber(summonCfg.MaxAliveSummons) or 10
    local extent = summonCfg.NavProjectExtent or {X = 250, Y = 250, Z = 400}
    local zOffset = tonumber(summonCfg.SpawnZOffset) or 88

    local targetRun = nil
    for _, run in pairs(service.Runs) do
        if run.BossState == 'Phase2Active' and KismetSystemLibrary.IsValid(run.Boss)
            and UGCGenericCharacterSystem.IsAlive(run.Boss) then
            targetRun = run
            break
        end
    end
    if not targetRun or not targetRun.BossPlan or not targetRun.BossPlan.SummonClass then
        return false, 'PHASE2_BOSS_NOT_ACTIVE'
    end

    targetRun.BossSummons = targetRun.BossSummons or {}
    -- 先清理已销毁或已阵亡的无效引用，确保名额统计准确。
    local aliveCount = 0
    for actor in pairs(targetRun.BossSummons) do
        if KismetSystemLibrary.IsValid(actor) and UGCGenericCharacterSystem.IsAlive(actor) then
            aliveCount = aliveCount + 1
        else
            targetRun.BossSummons[actor] = nil
        end
    end
    if aliveCount >= maxAlive then return false, 'SUMMON_CAP_REACHED' end

    local spawnLoc = impactLocation
    local onNav, projected = UGCNavigationSystem.ProjectPointToNavigation(service.Context, impactLocation, extent)
    if onNav and projected then
        spawnLoc = {X = projected.X, Y = projected.Y, Z = projected.Z + zOffset}
    else
        spawnLoc = {X = impactLocation.X, Y = impactLocation.Y, Z = (impactLocation.Z or 0) + zOffset}
    end

    local spawned = 0
    for _ = 1, countPerProj do
        if aliveCount >= maxAlive then break end
        local mob, err = Engine.SpawnBossSummon(service.Context, targetRun.BossPlan.SummonClass,
            spawnLoc, {Pitch = 0, Yaw = math.random(0, 359), Roll = 0},
            function(deadMob)
                if targetRun.BossSummons then
                    targetRun.BossSummons[deadMob] = nil
                end
            end)
        if mob then
            targetRun.BossSummons[mob] = true
            aliveCount = aliveCount + 1
            spawned = spawned + 1
        else
            ugcprint('[ZombieDefense] ERROR: poison rain summon failed: ' .. tostring(err))
        end
    end
    -- 场上存在召唤小怪时启动周期锁敌刷新，确保原目标倒地/退局后自动切锁最近存活玩家。
    if spawned > 0 then
        Engine.EnsureBossSummonTargeting(targetRun, function()
            return not service.Closed and targetRun.BossState == 'Phase2Active'
        end, summonCfg.TargetRefreshSeconds)
    end
    return spawned > 0, spawned
end

return Summon
