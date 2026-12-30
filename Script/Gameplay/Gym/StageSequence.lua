-- 本文件遵循 EscapeX 项目的授权约定。
-- 为阶段过场建立共享时间轴，并管理各本地玩家控制器上的临时播放器。
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local StageSequence = {}

-- 给复制和本地加载预留时间，使客户端尽量从序列开头同时开始。
local StartLeadSeconds = 0.35

-- 判断序列对象和对应播放器是否仍由引擎持有。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 创建不循环且恢复现场状态的播放器。服务端的测量播放器不限制输入。
local function createPlayer(context, sequence, localPlayback)
    local class = UE.LoadClass('/Script/LevelSequence.LevelSequencePlayer')
    local factory = valid(class) and UGCObjectUtility.GetClassDefaultObject(class)
    if not factory or not valid(factory) then return nil end
    return factory.CreateLevelSequencePlayer(context, sequence, {
        LoopCount=0, PlayRate=1, StartTime=0, bRestoreState=true,
        bDisableMovementInput=localPlayback, bDisableLookAtInput=localPlayback,
    }, nil)
end

-- 返回可复制的时间轴和距结束的秒数。测量后立即回收临时 Actor，配置错误返回 nil。
function StageSequence.BuildTimeline(context, sequence, now)
    local player, actor = createPlayer(context,sequence,false)
    local duration = valid(player) and player:GetLength()
    if valid(actor) then actor:K2_DestroyActor() end
    local path = KismetSystemLibrary.GetPathName(sequence)
    if type(duration)~='number' or not (duration>0 and duration<math.huge)
        or type(path)~='string' or path=='' then return nil end
    local startsAt = now+StartLeadSeconds
    return {Path=path,StartsAt=startsAt,EndsAt=startsAt+duration}, StartLeadSeconds+duration
end

-- 释放指定阶段的本地计时器、输入限制、字幕定时器与播放器。先移除引用以允许回调安全结束。
function StageSequence.ClearLocal(pc, scope)
    local field = scope..'Playback'
    local view = pc[field]
    if not view then return end
    pc[field] = nil
    VoiceOver.ClearSequenceSubtitlesLocal(pc)
    if view.Timer then UGCTimerUtility.RemoveLuaTimer(view.Timer) end
    if valid(view.Player) and view.Player:IsPlaying() then view.Player:Stop() end
    if valid(view.Actor) then view.Actor:K2_DestroyActor() end
end

-- 到达共享时间才播放。复制稍迟时，用序列起始刻度加已过时间定位画面，并按同一偏移同步过场字幕。
local function playLocal(pc, scope, view)
    view.Timer = nil
    if not valid(pc) or pc[scope..'Playback']~=view then return end
    local now = Clock.ApproxServerNow(pc)
    if not now or not valid(view.Player) or now>=view.EndsAt then
        StageSequence.ClearLocal(pc,scope)
        return
    end
    local elapsed = math.max(0,now-view.StartsAt)
    if elapsed>0 then view.Player:JumpToPosition(view.Player:GetPlaybackStartSeconds()+elapsed) end
    view.Player.OnFinished:Add(function(owner)
        if owner[scope..'Playback']==view then StageSequence.ClearLocal(owner,scope) end
    end,pc)
    view.Player:Play()
    VoiceOver.PlaySequenceSubtitlesLocal(pc, view.Path, elapsed)
end

-- 按服务端快照同步本地播放器，nil 表示离开过场。已播过或已到截止时间的快照直接跳过。
function StageSequence.RefreshLocal(pc, scope, timeline)
    if not timeline then StageSequence.ClearLocal(pc,scope); return end
    local playedField = scope..'PlayedAt'
    if pc[playedField]==timeline.StartsAt then return end
    StageSequence.ClearLocal(pc,scope)
    local now = Clock.ApproxServerNow(pc)
    if not now then
        ugcprint('['..scope..'] ERROR: client server-clock unavailable, cannot sync sequence '..tostring(timeline.Path))
        return
    end
    if now>=timeline.EndsAt then return end
    pc[playedField] = timeline.StartsAt
    local sequence = UE.LoadObject(timeline.Path)
    if not valid(sequence) then
        ugcprint('['..scope..'] ERROR: cannot load client sequence '..timeline.Path)
        return
    end
    local player, actor = createPlayer(pc,sequence,true)
    if not valid(player) or not valid(actor) then
        if valid(actor) then actor:K2_DestroyActor() end
        ugcprint('['..scope..'] ERROR: cannot create client sequence player')
        return
    end
    local view = {Player=player,Actor=actor,Path=timeline.Path,StartsAt=timeline.StartsAt,EndsAt=timeline.EndsAt}
    pc[scope..'Playback'] = view
    local delay = timeline.StartsAt-now
    if delay>0 then
        view.Timer = UGCTimerUtility.CreateLuaTimer(delay,function() playLocal(pc,scope,view) end,false)
    else
        playLocal(pc,scope,view)
    end
end

return StageSequence
