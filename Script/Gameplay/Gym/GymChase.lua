-- 本文件遵循 EscapeX 项目的授权约定。
-- 管理体育馆追逐的两个共享过场、一次性阶段状态以及本地顶部提示。
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local StageSequence = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.StageSequence')
local HUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local GymChase = {}

local StageKey = 'gym-chase'
local PlaybackScope = 'GymChase'
-- 追逐在探索之后接管顶部；进入过场时同优先级的占位会立即收起顶部阶段栏。
local ActiveStage = {Priority=35,Title='追上女孩',Hint='追上女孩，拿回档案袋',HideCount=true}
local CutsceneStage = {Priority=ActiveStage.Priority,Hidden=true}

-- 判断状态或序列引用在关卡销毁之前是否有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 先应用本地阶段栏，再同步播放器。控制器和复制通知均可调用。
function GymChase.RefreshLocal(pc, gs)
    if not valid(pc) or pc~=UGCGameSystem.GetLocalPlayerController() then return end
    local snapshot = valid(gs) and gs.GymChaseProgress
    local phase = snapshot and snapshot.Phase
    local cutscene = phase=='StartCutscene' or phase=='EndCutscene'
    if cutscene then
        HUD.SetStage(pc,StageKey,CutsceneStage,true)
        StageSequence.RefreshLocal(pc,PlaybackScope,snapshot)
    else
        StageSequence.ClearLocal(pc,PlaybackScope)
        HUD.SetStage(pc,StageKey,phase=='Active' and ActiveStage or nil,true)
    end
end

-- 在本地控制器退出时恢复播放器持有的输入与镜头。
function GymChase.ClearLocal(pc)
    StageSequence.ClearLocal(pc,PlaybackScope)
end

-- 取消服务器待执行的阶段转换，避免卸载关卡后继续更新。
function GymChase.Shutdown(gs)
    if gs.GymChaseTimer then
        UGCTimerUtility.RemoveLuaTimer(gs.GymChaseTimer)
        gs.GymChaseTimer = nil
    end
end

-- 整体替换阶段快照，使现有玩家和后加入玩家读取到同一条时间轴。
local function publish(gs, snapshot)
    gs.GymChaseProgress = snapshot
    gs:ForceNetUpdate()
    gs:OnRep_GymChaseProgress()
end

-- 接受有效玩家的服务端重叠。只有进到对应阶段且 LS 可用，才消耗本局触发机会。
function GymChase.Enter(trigger)
    local gs = UGCGameSystem.GetGameState()
    if not valid(gs) or not gs:HasAuthority() then return false end
    local isEnd = trigger.bIsEndTrigger
    local expectedPhase = isEnd and 'Active' or 'Idle'
    if gs.GymChaseProgress.Phase~=expectedPhase then return false end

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
        publish(gs,{Phase=nextPhase})
    end,false,'EscapeX.GYMChase')
    return true
end

return GymChase
