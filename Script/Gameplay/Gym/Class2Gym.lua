-- 管理教室到体育馆的共享阶段、过场时间轴与追逐班主任。过场只在本地客户端实际播放。
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local HUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local Teacher = UGCGameSystem.UGCRequire('Script.AI.HeadTeacher.HTCommon')
local Desk = UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local Class2Gym = {}

-- 体育馆探索的优先级为 30，使第一个到达入口的玩家切换到探索提示。
local StageKey = 'class2gym'
local StageInfo = {Priority=25, Title='逃往体育馆', TitleOnly=true}
local ChaseSpeed = 400
local DisabledRouteGroup = 'HT_Route1'
local StartLeadSeconds = 0.35
local UpdateSeconds = 0.1

-- 写入可按阶段定位的诊断，避免在追逐轮询中重复记录同一错误。
local function log(text)
    ugcprint('[Class2GYM] '..text)
end

-- 创建可测量的序列播放器。只给目标客户端的播放器启用过场输入限制。
local function createPlayer(context, sequence, localPlayback)
    local class = UE.LoadClass('/Script/LevelSequence.LevelSequencePlayer')
    local factory = Teacher.valid(class) and UGCObjectUtility.GetClassDefaultObject(class)
    if not Teacher.valid(factory or nil) then return nil end
    return factory.CreateLevelSequencePlayer(context, sequence, {
        LoopCount=0, PlayRate=1, StartTime=0, bRestoreState=true,
        bDisableMovementInput=localPlayback, bDisableLookAtInput=localPlayback,
    }, nil)
end

-- 回收本地延时和播放器。先清空引用，避免播放器停止时回调重复销毁。
function Class2Gym.ClearLocal(pc)
    local view = pc.Class2GymPlayback
    if not view then return end
    pc.Class2GymPlayback = nil
    if view.Timer then UGCTimerUtility.RemoveLuaTimer(view.Timer) end
    if Teacher.valid(view.Player) and view.Player:IsPlaying() then view.Player:Stop() end
    if Teacher.valid(view.Actor) then view.Actor:K2_DestroyActor() end
end

-- 自然播完即恢复本地过场输入与镜头，玩法转换仍使用共享状态。
function Class2Gym.OnLocalFinished(pc)
    Class2Gym.ClearLocal(pc)
end

-- 根据服务器开始时间播放或追帧。较晚接到复制的客户端从余下时间继续播放。
local function playLocal(pc, view)
    view.Timer = nil
    if not Teacher.valid(pc) or pc.Class2GymPlayback ~= view then return end
    local now = Clock.ApproxServerNow(pc)
    if not now or not Teacher.valid(view.Player) or now >= view.EndsAt then
        Class2Gym.ClearLocal(pc)
        return
    end
    local elapsed = math.max(0, now-view.StartsAt)
    if elapsed > 0 then view.Player:JumpToPosition(view.Player:GetPlaybackStartSeconds()+elapsed) end
    view.Player.OnFinished:Add(Class2Gym.OnLocalFinished, pc)
    view.Player:Play()
end

-- 从复制状态恢复当前客户端的过场或顶部提示，可从 BeginPlay 和 OnRep 调用。
function Class2Gym.RefreshLocal(pc, gs)
    if not Teacher.valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    local phase = Teacher.valid(gs) and gs.Class2GymProgress
    HUD.SetStage(pc, StageKey, phase and phase.Phase=='Chasing'
        and gs.GymExplorationState==0 and StageInfo or nil)
    if not phase or phase.Phase~='Cutscene' then Class2Gym.ClearLocal(pc); return end
    if pc.Class2GymPlayedAt == phase.StartsAt then return end
    local now = Clock.ApproxServerNow(pc)
    if not now or now >= phase.EndsAt then return end
    pc.Class2GymPlayedAt = phase.StartsAt
    local sequence = UE.LoadObject(phase.Path)
    if not Teacher.valid(sequence) then log('ERROR: cannot load client sequence '..phase.Path); return end
    local player, actor = createPlayer(pc, sequence, true)
    if not Teacher.valid(player) or not Teacher.valid(actor) then
        if Teacher.valid(actor) then actor:K2_DestroyActor() end
        log('ERROR: cannot create client sequence player')
        return
    end
    local view = {Player=player,Actor=actor,StartsAt=phase.StartsAt,EndsAt=phase.EndsAt}
    pc.Class2GymPlayback = view
    local delay = phase.StartsAt-now
    if delay > 0 then
        view.Timer = UGCTimerUtility.CreateLuaTimer(delay,function() playLocal(pc,view) end,false)
    else
        playLocal(pc,view)
    end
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
        or gs.Class2GymProgress.Phase~='Idle' or not gs.ClassAirWallsRemoved
        or not gs.ClassroomSearchProgress.Completed then return false end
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
    local player, actor = createPlayer(trigger,sequence,false)
    local length = Teacher.valid(player) and player:GetLength()
    if Teacher.valid(actor) then actor:K2_DestroyActor() end
    local path = KismetSystemLibrary.GetPathName(sequence)
    if type(length)~='number' or not (length>0 and length<math.huge) or type(path)~='string' or path=='' then
        log('ERROR: invalid cutscene length or path')
        return false
    end
    local starts = now+StartLeadSeconds
    local run = {World=gm,TeacherClass=teacherClass,EndsAt=starts+length,Passed={},
        SpawnLocation=point:K2_GetComponentLocation(),SpawnRotation=point:K2_GetComponentRotation()}
    gm.Class2GymRun = run
    publish(gs,{Phase='Cutscene',Path=path,StartsAt=starts,EndsAt=run.EndsAt})
    run.Timer = UGCTimerUtility.CreateLuaTimer(UpdateSeconds,function() update(gm,gs,run) end,true,'EscapeX.Class2GYM')
    return true
end

-- 首次通过记在 PlayerKey 上，复活或重复碰撞不会清掉已通过的记录。
function Class2Gym.Pass(key)
    local gm,gs = UGCGameSystem.GetGameMode(),UGCGameSystem.GetGameState()
    local run = Teacher.valid(gm) and gm.Class2GymRun
    if not run or not Teacher.valid(gs) or not gs:HasAuthority() or gs.Class2GymProgress.Phase~='Chasing'
        or run.Passed[key] then return false end
    run.Passed[key] = true
    update(gm,gs,run)
    return true
end

-- 仅记录已确定淘汰的玩家。有计划复活的死亡仍留在参赛名单。
function Class2Gym.SetEliminated(gm,key,eliminated)
    if type(key)~='number' or key<0 then return end
    gm.Class2GymEliminated = gm.Class2GymEliminated or {}
    gm.Class2GymEliminated[key] = eliminated and true or nil
end

return Class2Gym
