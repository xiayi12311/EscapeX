-- 本文件遵循 EscapeX 项目的授权约定。
-- 管理体育馆追逐的两个共享过场、一次性阶段状态以及本地顶部提示。
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local StageSequence = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.StageSequence')
local HUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local GymChase = {}

local StageKey = 'gym-chase'
local PlaybackScope = 'GymChase'
-- 追逐在探索之后接管顶部；进入过场时同优先级的占位会立即收起顶部阶段栏。
local ActiveStage = {Priority=35,Title='追上女孩',Hint='追上女孩，拿回档案袋',HideCount=true}
local CutsceneStage = {Priority=ActiveStage.Priority,Hidden=true}
local RunClassPath = 'Asset/Sequences/Run.Run_C'

-- 判断状态或序列引用在关卡销毁之前是否有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 加载追逐路线 Actor 的类，用于区分通用 AS 触发盒与体育馆路线。
local function runClass()
    return UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(RunClassPath))
end

-- 停止该端已启动的追逐 AS，让它先释放轨道，再切换 LS 或下一个检查点。
local function stopRunSequence(holder)
    local current = holder.GymChaseRunPlayback
    holder.GymChaseRunPlayback = nil
    if current and valid(current.Target) then current.Target:StopPlay() end
end

-- 用和 LS 相同的复制快照同步 AS，避免两条网络消息到达顺序不同而重叠。
local function refreshRunSequence(holder, snapshot, loadedRun)
    local cue = snapshot and snapshot.Phase=='Active' and snapshot.RunCue
    local current = holder.GymChaseRunPlayback
    if cue and current and current.ActorName==cue.ActorName and current.Sequence==cue.Sequence
        and valid(current.Target) then return end
    stopRunSequence(holder)
    if not cue then return end
    local actors = loadedRun and {loadedRun} or UGCActorComponentUtility.GetAllActorsOfClass(holder,runClass())
    for _, actor in pairs(actors or {}) do
        if valid(actor) and KismetSystemLibrary.GetObjectName(actor)==cue.ActorName then
            local target = actor[cue.Sequence]
            if not valid(target) then
                ugcprint('[GYMChase] ERROR: missing Run sequence '..cue.Sequence)
                return
            end
            holder.GymChaseRunPlayback = {ActorName=cue.ActorName,Sequence=cue.Sequence,Target=target}
            target:StopPlay()
            target:StartPlay(0,true)
            return
        end
    end
end

-- 补应用先于 Run 到达的快照。加载其他实例时不切换当前路线。
function GymChase.OnRunLoaded(actor)
    local gs = UGCGameSystem.GetGameState()
    local snapshot = valid(gs) and gs.GymChaseProgress
    local cue = snapshot and snapshot.RunCue
    if not cue or cue.ActorName~=KismetSystemLibrary.GetObjectName(actor) then return end
    local pc = UGCGameSystem.GetLocalPlayerController()
    if valid(pc) then
        StageSequence.ClearLocal(pc,PlaybackScope)
        refreshRunSequence(pc,snapshot,actor)
    elseif gs:HasAuthority() then
        refreshRunSequence(gs,snapshot,actor)
    end
end

-- 先应用本地阶段栏，再同步播放器。控制器和复制通知均可调用。
function GymChase.RefreshLocal(pc, gs)
    if not valid(pc) or pc~=UGCGameSystem.GetLocalPlayerController() then return end
    local snapshot = valid(gs) and gs.GymChaseProgress
    local phase = snapshot and snapshot.Phase
    local cutscene = phase=='StartCutscene' or phase=='EndCutscene'
    if cutscene then
        stopRunSequence(pc)
        HUD.SetStage(pc,StageKey,CutsceneStage,true)
        StageSequence.RefreshLocal(pc,PlaybackScope,snapshot)
    else
        StageSequence.ClearLocal(pc,PlaybackScope)
        refreshRunSequence(pc,snapshot)
        HUD.SetStage(pc,StageKey,phase=='Active' and ActiveStage or nil,true)
    end
end

-- 在本地控制器退出时恢复播放器持有的输入与镜头。
function GymChase.ClearLocal(pc)
    StageSequence.ClearLocal(pc,PlaybackScope)
    stopRunSequence(pc)
end

-- 取消服务器待执行的阶段转换，避免卸载关卡后继续更新。
function GymChase.Shutdown(gs)
    gs.GymChasePendingRunCue = nil
    stopRunSequence(gs)
    if gs.GymChaseTimer then
        UGCTimerUtility.RemoveLuaTimer(gs.GymChaseTimer)
        gs.GymChaseTimer = nil
    end
end

-- 整体替换阶段快照，使现有玩家和后加入玩家读取到同一条时间轴。
local function publish(gs, snapshot)
    gs.GymChaseProgress = snapshot
    if KismetSystemLibrary.IsDedicatedServer(gs) then refreshRunSequence(gs,snapshot) end
    gs:ForceNetUpdate()
    gs:OnRep_GymChaseProgress()
end

-- 接管 Run 的六个追逐检查点。nil 让其他 AS 继续走原来的通用播放入口。
function GymChase.RequestRunSequence(actor, sequenceName)
    if type(sequenceName)~='string' or not sequenceName:match('^ActorSequence0[1-6]$') then return nil end
    local class = runClass()
    if not valid(class) or not UE.IsA(actor,class) then return nil end
    local gs = UGCGameSystem.GetGameState()
    if not valid(gs) or not gs:HasAuthority() then return false end
    local phase = gs.GymChaseProgress.Phase
    local cue = {ActorName=KismetSystemLibrary.GetObjectName(actor),Sequence=sequenceName}
    -- 首个 AS 盒与起点 LS 盒相交，先收到首盒回调时也应在起点过场后播放。
    if phase=='StartCutscene' or (phase=='Idle' and sequenceName=='ActorSequence01') then
        -- 同一过场内多名玩家推进时，队伍从最后触发的检查点继续。
        gs.GymChasePendingRunCue = cue
    elseif phase=='Active' then
        publish(gs,{Phase='Active',RunCue=cue})
    else
        return false
    end
    return true
end

-- 接受有效玩家的服务端重叠。只有进到对应阶段且 LS 可用，才消耗本局触发机会。
function GymChase.Enter(trigger)
    local gs = UGCGameSystem.GetGameState()
    if not valid(gs) or not gs:HasAuthority() then return false end
    local isEnd = trigger.bIsEndTrigger
    local expectedPhase = isEnd and 'Active' or 'Idle'
    local phase = gs.GymChaseProgress.Phase
    local bag = gs.GirlBagPickup
    -- 放置拾取物后，原抢袋起点盒不再自动播放。体育馆起点和追逐终点仍走原逻辑。
    if valid(bag) and not isEnd and trigger~=bag and trigger.CutsceneSequence==bag.CutsceneSequence then return false end
    if phase~=expectedPhase and not (trigger==bag and not isEnd and phase=='Active') then return false end

    local sequence = trigger.CutsceneSequence
    if not valid(sequence) then
        if not trigger.GymChaseMissingSequence then
            ugcprint('[GYMChase] ERROR: '..expectedPhase..' trigger has no CutsceneSequence')
            trigger.GymChaseMissingSequence = true
        end
        return false
    end
    local now = Clock.ServerNow(gs)
    if not now then return false end
    local timeline, secondsUntilEnd = StageSequence.BuildTimeline(trigger,sequence,now)
    if not timeline then
        ugcprint('[GYMChase] ERROR: '..expectedPhase..' trigger has an invalid sequence timeline')
        return false
    end

    local cutscenePhase = isEnd and 'EndCutscene' or 'StartCutscene'
    local nextPhase = isEnd and 'Complete' or 'Active'
    timeline.Phase = cutscenePhase
    publish(gs,timeline)
    gs.GymChaseTimer = UGCTimerUtility.CreateLuaTimer(secondsUntilEnd,function()
        if not valid(gs) or gs.GymChaseProgress.Phase~=cutscenePhase then return end
        gs.GymChaseTimer = nil
        local cue = nextPhase=='Active' and gs.GymChasePendingRunCue or nil
        gs.GymChasePendingRunCue = nil
        publish(gs,{Phase=nextPhase,RunCue=cue})
        -- 起点过场结束进入追逐阶段时向全队播报追女孩台词。
        if nextPhase == 'Active' then
            VoiceOver.PlayAll(gs, 'VO031')
        end
    end,false,'EscapeX.GYMChase')
    return true
end

return GymChase
