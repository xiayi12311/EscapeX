-- 管理教室到体育馆的共享阶段、过场时间轴与追逐班主任。过场只在本地客户端实际播放。
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local StageSequence = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.StageSequence')
local HUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local Teacher = UGCGameSystem.UGCRequire('Script.AI.HeadTeacher.HTCommon')
local Desk = UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local BgmService = UGCGameSystem.UGCRequire('Script.Gameplay.BGM.BgmService')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local Class2Gym = {}

-- 体育馆探索的优先级为 30，使第一个到达入口的玩家切换到探索提示。
local StageKey = 'class2gym'
local StageInfo = {Priority=25, Title='逃往体育馆', TitleOnly=true}
local ChaseSpeed = 400
local DisabledRouteGroup = 'HT_Route1'
local UpdateSeconds = 0.1

-- 写入可按阶段定位的诊断，避免在追逐轮询中重复记录同一错误。
local function log(text)
    ugcprint('[Class2GYM] '..text)
end

-- 释放本地过场资源，供玩家控制器离开时调用。
function Class2Gym.ClearLocal(pc)
    StageSequence.ClearLocal(pc,'Class2Gym')
end

-- 从复制状态恢复当前客户端的过场或顶部提示，可从 BeginPlay 和 OnRep 调用。
function Class2Gym.RefreshLocal(pc, gs)
    if not Teacher.valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    local phase = Teacher.valid(gs) and gs.Class2GymProgress
    HUD.SetStage(pc, StageKey, phase and phase.Phase=='Chasing'
        and gs.GymExplorationState==0 and StageInfo or nil)
    if phase and phase.Phase == 'Cutscene' and not pc.Class2GymLookBackPlayed then
        pc.Class2GymLookBackPlayed = true
        Sfx.PlayLocal(pc, 'S_LookBack')
    end
    StageSequence.RefreshLocal(pc,'Class2Gym',phase and phase.Phase=='Cutscene' and phase or nil)
end

-- 替换不同阶段的原子快照，晚加入者也能读取整个时间轴。
local function publish(gs, value)
    gs.Class2GymProgress = value
    gs:ForceNetUpdate()
    gs:OnRep_Class2GymProgress()
end

-- 遍历实际参赛控制器，保留暂时没有 Pawn 或正在等复活的玩家。
local function roster(gm)
    local active = {}
    local eliminated = gm.Class2GymEliminated or {}
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if Teacher.valid(pc) then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(key)=='number' and key>=0 and not eliminated[key] and not UGCPlayerStateSystem.IsExit(key) then
                active[key] = true
            end
        end
    end
    return active
end

-- 停止本阶段专用定时器，并销毁本阶段持有的普通班主任实例。
function Class2Gym.Shutdown(gm)
    gm.Class2GymPendingTriggers = nil
    local run = gm.Class2GymRun
    gm.Class2GymRun = nil
    if not run then return end
    if run.Timer then UGCTimerUtility.RemoveLuaTimer(run.Timer) end
    if Teacher.valid(run.Teacher) then run.Teacher:K2_DestroyActor() end
end

-- 在刷怪点选择最近的存活参赛玩家，等距时按 PlayerKey 保持结果确定。
local function nearest(location, active)
    local best, bestKey, bestDistance
    for key in pairs(active) do
        local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(key)
        if UGCPlayerStateSystem.IsAlive(key) and Teacher.alive(pawn) then
            local distance = Teacher.distance(location,pawn:K2_GetActorLocation())
            if not best or distance<bestDistance or (distance==bestDistance and key<bestKey) then
                best,bestKey,bestDistance = pawn,key,distance
            end
        end
    end
    return best,bestKey
end

-- 借用原行为树的锁定入口。黑板可能在 SpawnMob 后一帧才可用，初始化仅执行一次。
local function startTeacher(run, active)
    if run.Locked then return end
    local target,key = nearest(run.SpawnLocation,active)
    if not target then return end
    if not run.Teacher then
        if run.SpawnFailed then return end
        local mob = UGCMobPawnSystem.SpawnMob(run.World,run.TeacherClass,run.SpawnLocation,run.SpawnRotation)
        if not Teacher.valid(mob) then
            run.SpawnFailed = true
            log('ERROR: failed to spawn chase teacher')
            return
        end
        run.Teacher = mob
        -- 标记为追击阶段班主任，抓人时走 VO027 而非教室的 VO016。
        mob.HTIsClass2GymChase = true
        mob.HTChaseSpeed = ChaseSpeed
        UGCGenericCharacterSystem.SetMaxSpeed(mob,ChaseSpeed,0)
        if not Teacher.setGroupEnabled(mob,DisabledRouteGroup,false) then
            log('ERROR: cannot find patrol group '..DisabledRouteGroup)
        end
    end
    local mob = run.Teacher
    if not Teacher.valid(mob) then return end
    local blackboard = Teacher.bb(mob)
    if not Teacher.valid(blackboard) then return end
    blackboard:SetValueAsBool('CatchReady',false)
    blackboard:SetValueAsInt('ChaseSequenceId',blackboard:GetValueAsInt('ChaseSequenceId')+1)
    blackboard:SetValueAsObject('LockedTarget',target)
    mob.HTClass2GymInitialChase = true
    mob.HTDetectionEnabled = false
    Teacher.publishVision(mob,{},key)
    run.Locked = true
    log('teacher locked player '..key)
end

-- 检查过场截止和全员通过。退局、观战或淘汰后无需等下一次重叠即可结算。
local function update(gm, gs, run)
    if not Teacher.valid(gm) or gm.Class2GymRun~=run or not Teacher.valid(gs) then return end
    local phase = gs.Class2GymProgress.Phase
    if phase=='Cutscene' then
        local now = Clock.ServerNow(gs)
        if not now or now<run.EndsAt then return end
        publish(gs,{Phase='Chasing'})
        -- 过场结束镜头回正、开始追击的瞬间向全队播报跳窗提示。
        VoiceOver.PlayAll(gs, 'VO025')
    end
    local active = roster(gm)
    for key in pairs(active) do
        if not run.Passed[key] then startTeacher(run,active); return end
    end
    publish(gs,{Phase='Complete'})
    Class2Gym.Shutdown(gm)
    log('all remaining players passed; chase finished')
end

-- 注册本局一次过场。缺少 LS、空时间轴或未通关时保留下一次触发机会。
function Class2Gym.Start(trigger)
    local gm,gs = UGCGameSystem.GetGameMode(),UGCGameSystem.GetGameState()
    if not Teacher.valid(gm) or not Teacher.valid(gs) or not gs:HasAuthority()
        or gs.Class2GymProgress.Phase~='Idle' then return false end
    if not gs.ClassAirWallsRemoved then
        gm.Class2GymPendingTriggers = gm.Class2GymPendingTriggers or {}
        gm.Class2GymPendingTriggers[trigger] = true
        return false
    end
    if not gs.ClassroomSearchProgress.Completed then return false end
    local sequence = trigger.CutsceneSequence
    if not Teacher.valid(sequence) then
        if not trigger.Class2GymMissingLS then log('CutsceneSequence is not configured') end
        trigger.Class2GymMissingLS = true
        return false
    end
    local point = trigger.TeacherSpawnPoint
    local teacherClass = Teacher.valid(gm.DeskTeacherClass) and gm.DeskTeacherClass or UE.LoadClass(Desk.TeacherClassPath)
    local now = Clock.ServerNow(gs)
    if not Teacher.valid(point) or not Teacher.valid(teacherClass) or not now then
        log('ERROR: spawn point, teacher class or server clock unavailable')
        return false
    end
    local timeline = StageSequence.BuildTimeline(trigger,sequence,now)
    if not timeline then
        log('ERROR: invalid cutscene length or path')
        return false
    end
    local run = {World=gm,TeacherClass=teacherClass,EndsAt=timeline.EndsAt,Passed={},
        SpawnLocation=point:K2_GetComponentLocation(),SpawnRotation=point:K2_GetComponentRotation()}
    gm.Class2GymRun = run
    timeline.Phase = 'Cutscene'
    publish(gs,timeline)
    run.Timer = UGCTimerUtility.CreateLuaTimer(UpdateSeconds,function() update(gm,gs,run) end,true,'EscapeX.Class2GYM')
    return true
end

-- 开门不会为已经在盒内的玩家再次发出 BeginOverlap。仅重新检查本局曾提前触发的盒体。
function Class2Gym.OnExitOpened(gm)
    local pending = gm.Class2GymPendingTriggers
    gm.Class2GymPendingTriggers = nil
    if not pending then return end
    local players = UGCGameSystem.GetAllPlayerPawn() or {}
    for trigger in pairs(pending) do
        if Teacher.valid(trigger) and Teacher.valid(trigger.TriggerArea) then
            for _, pawn in pairs(players) do
                if Teacher.valid(pawn) and trigger.TriggerArea:IsOverlappingActor(pawn) then
                    trigger:OnPlayerEnter(trigger.TriggerArea, pawn)
                    if gm.Class2GymRun then return end
                end
            end
        end
    end
end

-- 首次通过记在 PlayerKey 上，复活或重复碰撞不会清掉已通过的记录。
function Class2Gym.Pass(key)
    local gm,gs = UGCGameSystem.GetGameMode(),UGCGameSystem.GetGameState()
    local run = Teacher.valid(gm) and gm.Class2GymRun
    if not run or not Teacher.valid(gs) or not gs:HasAuthority() or gs.Class2GymProgress.Phase~='Chasing'
        or run.Passed[key] then return false end
    run.Passed[key] = true
    -- 每个玩家到达安全点后立即停掉自己的逃跑音乐，不等队友结束整段追逐。
    BgmService.ServerStopChaseForPlayer(key, 'safe')
    update(gm,gs,run)
    return true
end

-- 仅记录已确定淘汰的玩家。有计划复活的死亡仍留在参赛名单。
function Class2Gym.SetEliminated(gm,key,eliminated)
    if type(key)~='number' or key<0 then return end
    gm.Class2GymEliminated = gm.Class2GymEliminated or {}
    gm.Class2GymEliminated[key] = eliminated and true or nil
    if eliminated then
        BgmService.ServerStopChaseForPlayer(key, 'eliminated')
    end
end

return Class2Gym
