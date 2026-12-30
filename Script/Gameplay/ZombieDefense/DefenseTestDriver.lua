-- Automatic wave driver; server roster owns player elimination policy.
local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local Team = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTeamPolicy')
local M = {}
M.Config = {
    Enabled = true,
    TickSeconds = 0.2,
}
local owners = setmetatable({}, {__mode='k'})
local fail
local function valid(o) return o and KismetSystemLibrary.IsValid(o) end
local function enabledFor(gm, encounter)
    return M.Config.Enabled and encounter ~= nil and Catalog.EncounterFor(gm) == encounter
end
function M.Stop(gm)
    local runs = owners[gm]
    if not runs then return end
    for _, run in pairs(runs) do UGCTimerUtility.RemoveLuaTimer(run.Timer) end
    owners[gm] = nil
end
-- 生成守点阶段显示数据。排队、颜色和布局由客户端 HUD 决定。
local function publish(point, snapshot, reason, now)
    if not valid(point) then return end
    local text
    local bossState = snapshot and snapshot.BossState
    local inside = snapshot and snapshot.PlaygroundInsideCount
    local total = snapshot and snapshot.PlaygroundTotalCount
    if reason then
        local Interaction = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseStartInteraction')
        text = '波次错误: '..Interaction.ErrorText(reason)
    elseif (snapshot.State == 'Fighting' or snapshot.State == 'Succeeded') and bossState == 'WaitingPlayground' then
        text = (total and total > 0)
            and string.format('等待全员进入操场 (%d/%d)', inside or 0, total)
            or '等待全员进入操场'
    elseif snapshot.State == 'Preparing' then
        text = '准备 '..math.max(0,math.ceil(snapshot.ReadyAt-now))..'秒'
    elseif snapshot.State == 'Fighting' then
        if snapshot.ReadyAt then
            text = '下一波 '..math.max(0,math.ceil(snapshot.ReadyAt-now))..'秒'
        else
            text = '剩余 '..snapshot.RemainingEnemies..' 只'
        end
    elseif snapshot.State == 'Succeeded' then
        if bossState == 'Phase1Active' then
            text = '班主任已出现'
        elseif bossState == 'Transitioning' then
            text = '班主任正在异变…'
        elseif bossState == 'Phase2Active' or bossState == 'Active' then
            text = '变异班主任已出现'
        else
            text = '全部波次完成'
        end
    elseif snapshot.State == 'Failed' then text = '已失败' end
    text=text or snapshot.State
    point.DefenseStatusText=text
    local phase=reason and 'Error' or snapshot.State
    local event=nil
    if (phase=='Fighting' or phase=='Succeeded') and bossState=='WaitingPlayground' then
        event='PlaygroundGather'
    elseif phase=='Succeeded' then
        if bossState=='Phase1Active' then event='BossPhase1Appeared'
        elseif bossState=='Transitioning' then event='BossTransitioning'
        elseif bossState=='Phase2Active' or bossState=='Active' then event='BossAppeared'
        elseif bossState~='Cancelled' then event='Completed' end
    elseif phase=='Failed' then
        event='Failed'
    end
    local runId=snapshot and snapshot.InstanceId
    local ratio=snapshot and snapshot.ChargePercent
    local fractions=snapshot and snapshot.WaveStartFractions
    local reached=snapshot and snapshot.ReachedWaves
    local previous=point.DefenseHUDState
    if not previous or previous.CountText~=text or previous.Percent~=ratio or previous.Phase~=phase
        or previous.RunId~=runId or previous.Event~=event or previous.BossState~=bossState
        or previous.PlaygroundInside~=inside or previous.PlaygroundTotal~=total
        or previous.WaveStartFractions~=fractions or previous.ReachedWaves~=reached then
        point:SetDefenseHUDState({Phase=phase,RunId=runId,CountText=text,Percent=ratio,Event=event,
            BossState=bossState,PlaygroundInside=inside,PlaygroundTotal=total,
            WaveStartFractions=fractions,ReachedWaves=reached})
    end
end

-- 收集当前在线且存活参战玩家的实时坐标，供操场全员进场判定使用。
local function collectLivingPlaygroundEntries(gm, encounter)
    local entries = {}
    for _, key in ipairs(Team.GetLivingKeys(gm, encounter)) do
        local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(key)
        local pos = valid(pawn) and pawn:K2_GetActorLocation() or nil
        entries[#entries + 1] = {Key = key, Position = pos}
    end
    return entries
end
function M.Start(gm, point, instanceId, count)
    assert(valid(gm) and gm:HasAuthority(), 'DEFENSE_SERVER_ONLY')
    -- The driver only runs the automatic test flow on the configured test map. Refuse
    -- instead of half-starting: capturing a roster and marking the point started here
    -- would freeze that encounter with no timer, no result, and no way to relaunch it.
    local encounter = Catalog.EncounterFor(point)
    if not enabledFor(gm, encounter) then
        return false, 'DRIVER_DISABLED'
    end
    local keys, reason = Team.Capture(gm,count)
    if not keys then return false, reason end
    local ok; ok, reason = gm:StartZombieDefense(encounter,instanceId,count)
    if not ok then return ok, reason end
    Team.Attach(gm,encounter,keys)
    owners[gm] = owners[gm] or {}
    local run = {Point=point}
    owners[gm][encounter] = run
    local function tick()
        -- Another callback may already have settled or stopped this run (a direct kill
        -- failure removes the timer and the owner entry). A queued tick must then bow out
        -- instead of stepping an encounter whose roster is gone.
        if not owners[gm] or owners[gm][encounter] ~= run then return end
        if not valid(gm) or not gm:HasAuthority() then M.Stop(gm);return end
        if not enabledFor(gm, encounter) then
            -- Reached only when the setting/map changes mid-run. Stop advancing and say
            -- so; the encounter keeps its roster and can be settled by an explicit
            -- ShutdownZombieDefense. No fake victory/failure is invented here.
            if valid(point) and point.DefenseStatusText~='自动推进已停止，需重开遭遇' then
                point.DefenseStatusText='自动推进已停止，需重开遭遇'
                local previous=point.DefenseHUDState or {}
                point:SetDefenseHUDState({Phase='Stopped',RunId=previous.RunId,CountText=point.DefenseStatusText,
                    Percent=previous.Percent,WaveStartFractions=previous.WaveStartFractions,
                    ReachedWaves=previous.ReachedWaves})
            end
            M.Stop(gm);return
        end
        -- Authoritative team result is evaluated before the offline pause: a roster
        -- that is fully eliminated must still settle even when nobody is connected.
        local teamFailed = Team.TeamFailed(gm,encounter)
        -- Nobody connected means nobody can fight: hold the wave instead of spawning
        -- more enemies onto an empty map. The encounter stays open for the reconnect,
        -- which is what the approved disconnect rule asks for.
        if not teamFailed and Team.Online(gm,encounter) == 0 then
            if valid(point) and point.DefenseStatusText~='等待玩家重连' then
                point.DefenseStatusText='等待玩家重连'
                local previous=point.DefenseHUDState or {}
                point:SetDefenseHUDState({Phase='Paused',RunId=previous.RunId,CountText=point.DefenseStatusText,
                    Percent=previous.Percent,WaveStartFractions=previous.WaveStartFractions,
                    ReachedWaves=previous.ReachedWaves})
            end
            return
        end
        -- Consume final deaths first, but only commit victory on a later timer tick
        -- after sampling the roster again. Killed may fail immediately in between.
        local waitForRevive = Team.WaitingForPaidRevive(gm, encounter)
        local snapshot, err
        if run.WaitingPlayground then
            -- 守点波次已清场，持续轮询在线存活参战玩家是否全部进入操场。
            if teamFailed then
                if gm.ZombieDefenseService then gm.ZombieDefenseService:CancelPlaygroundBoss(encounter) end
                snapshot = gm.ZombieDefenseService and gm.ZombieDefenseService:Snapshot(encounter)
                publish(point, snapshot, nil, KismetSystemLibrary.GetGameTimeInSeconds(gm))
                UGCTimerUtility.RemoveLuaTimer(run.Timer)
                owners[gm][encounter] = nil
                return
            end
            local entries = collectLivingPlaygroundEntries(gm, encounter)
            snapshot, err = gm.ZombieDefenseService:StepPlaygroundBoss(encounter, entries, waitForRevive)
            if snapshot and not err then err = snapshot.Error or snapshot.AdapterError end
            publish(point, snapshot, err or (not snapshot and 'MISSING_SNAPSHOT' or nil), KismetSystemLibrary.GetGameTimeInSeconds(gm))
            if err or not snapshot or snapshot.BossState ~= 'WaitingPlayground' then
                UGCTimerUtility.RemoveLuaTimer(run.Timer)
                owners[gm][encounter] = nil
            end
            return
        end
        snapshot, err = gm:StepZombieDefense(encounter,teamFailed,waitForRevive or not run.VictoryCandidate)
        if snapshot then
            run.VictoryCandidate = snapshot.State=='Fighting' and snapshot.ReadyForVictory
                and not snapshot.AdapterError
        end
        if snapshot and not err then err = snapshot.Error or snapshot.AdapterError end
        if not err and snapshot and snapshot.BossState == 'WaitingPlayground' then
            if snapshot.State == 'Succeeded' then run.WaitingPlayground = true end
            -- 最后一波充能满或清场后均立即检测全员操场集结，让顶部「前往操场 (x/N)」与进门刷 Boss 不被小怪阻塞。
            local entries = collectLivingPlaygroundEntries(gm, encounter)
            snapshot, err = gm.ZombieDefenseService:StepPlaygroundBoss(encounter, entries, waitForRevive)
            if snapshot and not err then err = snapshot.Error or snapshot.AdapterError end
        end
        publish(point,snapshot,err or (not snapshot and 'MISSING_SNAPSHOT' or nil),KismetSystemLibrary.GetGameTimeInSeconds(gm))
        if err or not snapshot or snapshot.State == 'Failed'
            or (snapshot.State == 'Succeeded' and snapshot.BossState ~= 'WaitingPlayground') then
            UGCTimerUtility.RemoveLuaTimer(run.Timer)
            owners[gm][encounter] = nil
        end
    end
    run.Tick = tick
    run.Timer = UGCTimerUtility.CreateLuaTimer(M.Config.TickSeconds,tick,true)
    publish(point,gm.ZombieDefenseService:Snapshot(encounter),nil,KismetSystemLibrary.GetGameTimeInSeconds(gm))
    return true
end
-- Submit failure outside the timer/map gate: a resolved team must settle even when
-- the automatic wave driver is disabled.
local function fail(gm,encounter)
    local run=owners[gm] and owners[gm][encounter]
    local service=gm.ZombieDefenseService
    if not service then return end
    local before=service:Snapshot(encounter)
    if not before or before.State=='Succeeded' or before.State=='Failed' then return end
    local snapshot, err=gm:StepZombieDefense(encounter,true)
    if run then
        publish(run.Point,snapshot,err,KismetSystemLibrary.GetGameTimeInSeconds(gm))
        UGCTimerUtility.RemoveLuaTimer(run.Timer)
        owners[gm][encounter]=nil
    end
end
function M.OnKilled(gm,key)
    local encounters = Team.OnKilled(gm,key)
    if #encounters == 0 then
        -- The victim's key could not be resolved, so OnKilled could not attribute the
        -- death. Re-check every roster with the same authoritative rule instead of
        -- assuming nobody died; without it a wipe is missed while the timer is gated.
        encounters = Team.Encounters(gm)
    end
    for _, encounter in ipairs(encounters) do
        if Team.TeamFailed(gm,encounter) then fail(gm,encounter) end
    end
end
-- A disconnect never fails the encounter by itself. If the players still online are
-- wiped, it fails now; if every remaining member is offline but alive, the team
-- waits for a reconnect instead of failing.
function M.OnExit(gm,key)
    Team.OnExit(gm,key)
    for _, encounter in ipairs(Team.Encounters(gm)) do
        if Team.TeamFailed(gm,encounter) then fail(gm,encounter) end
    end
end
-- 所有复活机会用完时立即检查团灭，不必等待下一次波次计时器。
function M.ResolveElimination(gm)
    for _, encounter in ipairs(Team.Encounters(gm)) do
        if Team.TeamFailed(gm,encounter) then fail(gm,encounter) end
    end
end
function M.OnLogin(gm,key,knownAlive) Team.OnLogin(gm,key,knownAlive) end
return M
