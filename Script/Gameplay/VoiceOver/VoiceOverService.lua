-- 本文件遵循 EscapeX 项目的授权约定。
-- 统一管理游戏配音（VO）的服务端派发、客户端 3D 播放、排队打断、序列调度与字幕联动。
-- 所有 VO Wwise 事件均采用 3D 模板，必须使用 PlaySoundAtLocation，严禁调用 PlaySound2D。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverConfig')
local GlobalHUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')

local VoiceOver = {}

-- 服务端单调递增的播报序号，用于客户端接收 RPC 时按序去重。
local nextServerSerial = 0

-- 按本地 PlayerController 弱引用保存客户端播放状态，控制器销毁后自动回收。
local localSessions = setmetatable({}, {__mode = 'k'})
-- 缓存已预加载的 AkAudioEvent 对象，避免开场等节点同步 LoadObject 冲刷异步加载造成卡顿。
local preloadedEvents = {}

-- 判断 UE 对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的诊断日志，便于在客户端或服务端日志中快速检索。
local function log(message)
    ugcprint('[VoiceOver] ' .. tostring(message))
end

-- 规范化 VO 编号，支持传入 "VO001"、"vo001"、"VO_001" 或数字 1。
-- 返回标准编号字符串（如 "VO001"），无法识别时返回 nil。
function VoiceOver.NormalizeId(voId)
    if type(voId) == 'number' then
        local n = math.floor(voId)
        if n >= 1 and n <= 999 then
            return string.format('VO%03d', n)
        end
        return nil
    end
    if type(voId) ~= 'string' then return nil end
    local digits = voId:match('^[Vv][Oo]_?(%d+)$') or voId:match('^(%d+)$')
    if not digits then return nil end
    local n = tonumber(digits)
    if not n or n < 1 or n > 999 then return nil end
    return string.format('VO%03d', n)
end

-- 查询并校验单条 VO 配置。
-- 返回配置表与标准编号；不存在或已被废弃时记录错误并返回 nil 及原因码。
function VoiceOver.ResolveEntry(voId, options)
    local id = VoiceOver.NormalizeId(voId)
    if not id then
        log('ERROR: invalid voice-over id: ' .. tostring(voId))
        return nil, 'INVALID_ID'
    end
    local entry = Config.Entries and Config.Entries[id]
    if not entry then
        log('ERROR: voice-over entry not found: ' .. id)
        return nil, 'NOT_FOUND'
    end
    if entry.Status == 'Deprecated' then
        log('ERROR: voice-over ' .. id .. ' is deprecated and blocked from playback')
        return nil, 'DEPRECATED'
    end
    if entry.Status == 'Reserved' and not (options and options.AllowReserved) then
        log('WARN: voice-over ' .. id .. ' is reserved (not wired to gameplay yet)')
    end
    return entry, id
end

-- 获取或创建本地控制器的播报会话。非本地控制器返回 nil。
local function sessionFor(pc)
    if not valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController() then return nil end
    local session = localSessions[pc]
    if not session then
        session = {
            pc = pc,
            lastServerSerial = 0,
            activeSoundId = nil,
            activeEndsAt = 0,
            queue = {},
            queueTimer = nil,
            sequenceTimers = {},
            subtitleTimers = {},
        }
        localSessions[pc] = session
    end
    return session
end

-- 停止当前正在播放的 Wwise 语音句柄，释放音频通道。
local function stopActiveSound(session)
    if session.activeSoundId and session.activeSoundId ~= 0 then
        UGCSoundManagerSystem.StopSoundByID(session.activeSoundId)
    end
    session.activeSoundId = nil
    session.activeEndsAt = 0
end

-- 取消当前排队等待的下一条语音定时器。
local function clearQueueTimer(session)
    if session.queueTimer then
        UGCTimerUtility.RemoveLuaTimer(session.queueTimer)
        session.queueTimer = nil
    end
end

-- 取消由 PlaySequenceLocal 调度的所有延迟播报定时器。
local function clearSequenceTimers(session)
    for _, timer in ipairs(session.sequenceTimers) do
        UGCTimerUtility.RemoveLuaTimer(timer)
    end
    session.sequenceTimers = {}
end

-- 取消由 PlaySequenceSubtitlesLocal 调度的所有待触发纯字幕定时器。
local function clearSubtitleTimers(session)
    for _, timer in ipairs(session.subtitleTimers or {}) do
        UGCTimerUtility.RemoveLuaTimer(timer)
    end
    session.subtitleTimers = {}
end

-- 按配置拼装底部字幕文案，含说话人前缀。
local function formatSubtitle(entry)
    local text = entry.Subtitle
    if type(text) ~= 'string' or text == '' then return nil end
    if type(entry.Speaker) == 'string' and entry.Speaker ~= '' then
        return string.format(Config.Defaults.SubtitleFormat or '%s：%s', entry.Speaker, text)
    end
    return text
end

-- 解析本地播放 3D 音频所使用的空间位置与朝向。
-- 优先取本地角色位置；过场或复活空窗期退回到本地相机，再退回到控制器位置。
local function resolveListenerTransform(pc)
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    if valid(pawn) then
        return pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation()
    end
    local camera = valid(pc) and pc.PlayerCameraManager
    if valid(camera) then
        return camera:GetCameraLocation(), camera:GetCameraRotation()
    end
    if valid(pc) then
        return pc:K2_GetActorLocation(), pc:K2_GetActorRotation()
    end
    return nil, nil
end

-- 加载并校验 AkAudioEvent 资源，优先命中预加载缓存以消除运行时同步加载卡顿。
local function loadAudioEvent(entry)
    local path = entry.EventPath
    if type(path) ~= 'string' or path == '' then
        log('ERROR: empty EventPath for ' .. tostring(entry.Id))
        return nil
    end
    if path:sub(1, 1) ~= '/' then
        path = UGCGameSystem.GetUGCResourcesFullPath(path)
    end
    local cached = preloadedEvents[path]
    local event = valid(cached) and cached or UGCObjectUtility.LoadObject(path)
    local audioClass = UE.LoadClass('/Script/AkAudio.AkAudioEvent')
    if not valid(event) or not valid(audioClass) or not UE.IsA(event, audioClass) then
        log('ERROR: invalid AkAudioEvent for ' .. tostring(entry.Id) .. ' (' .. tostring(path) .. ')')
        return nil
    end
    preloadedEvents[path] = event
    return event
end

local drainQueue

-- 在本地客户端立即执行一次 VO 的 3D 音频播放与字幕显示。
local function playNow(session, entry, options)
    local pc = session.pc
    if not valid(pc) then return false end

    local shouldStop = Config.Defaults.DefaultStopPrevious ~= false
    if entry.StopPrevious ~= nil then shouldStop = entry.StopPrevious == true end
    if options and options.StopPrevious ~= nil then shouldStop = options.StopPrevious == true end
    if shouldStop then
        stopActiveSound(session)
    end

    local event = loadAudioEvent(entry)
    if not event then return false end

    local location, rotation = resolveListenerTransform(pc)
    if not location or not rotation then
        log('ERROR: cannot resolve listener transform for ' .. tostring(entry.Id))
        return false
    end

    -- 全部 VO 事件均为 3D 模板，必须在本地监听者位置调用 PlaySoundAtLocation。
    local playingId = UGCSoundManagerSystem.PlaySoundAtLocation(event, location, rotation)
    if not playingId or playingId == 0 then
        log('ERROR: PlaySoundAtLocation returned 0 for ' .. tostring(entry.Id))
        return false
    end

    local duration = tonumber(entry.AudioDuration) or tonumber(entry.Duration) or Config.Defaults.MinSubtitleSeconds or 2.5
    local now = UGCGameSystem.GetTimeSeconds(pc) or 0
    session.activeSoundId = playingId
    session.activeEndsAt = now + duration

    local showSubtitle = entry.ShowSubtitle ~= false
    if options and options.SkipSubtitle then showSubtitle = false end
    if showSubtitle then
        local subtitle = formatSubtitle(entry)
        if subtitle then
            local subtitleDuration = math.max(
                Config.Defaults.MinSubtitleSeconds or 2.2,
                tonumber(entry.Duration) or duration
            )
            GlobalHUD.Text(pc, subtitle, subtitleDuration, true)
        end
    end

    return true
end

-- 当当前语音播放完毕后，按先进先出顺序消费排队中的后续剧情语音。
drainQueue = function(session)
    clearQueueTimer(session)
    if not valid(session.pc) or localSessions[session.pc] ~= session then return end
    if #session.queue == 0 then return end

    local now = UGCGameSystem.GetTimeSeconds(session.pc) or 0
    local remaining = session.activeEndsAt - now
    if remaining > 0.05 then
        session.queueTimer = UGCTimerUtility.CreateLuaTimer(remaining, function()
            drainQueue(session)
        end, false, 'EscapeX.VoiceOver.Queue')
        return
    end

    local nextItem = table.remove(session.queue, 1)
    playNow(session, nextItem.entry, nextItem.options)
    if #session.queue > 0 then
        local nextWait = math.max(0.1, (tonumber(nextItem.entry.AudioDuration) or tonumber(nextItem.entry.Duration) or 2.0))
        session.queueTimer = UGCTimerUtility.CreateLuaTimer(nextWait, function()
            drainQueue(session)
        end, false, 'EscapeX.VoiceOver.Queue')
    end
end

-- 在本地客户端播放指定 VO。
-- 参数 pc 为本地 PlayerController，serial > 0 时执行服务端序号去重，
-- options 可传 { Queue = true, SkipSubtitle = true, StopPrevious = false, AllowReserved = true }。
function VoiceOver.PlayLocal(pc, voId, serial, options)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return false end
    local session = sessionFor(pc)
    if not session then return false end

    if type(serial) == 'number' and serial > 0 then
        if serial <= session.lastServerSerial then return false end
        session.lastServerSerial = serial
    end

    local entry = VoiceOver.ResolveEntry(voId, options)
    if not entry then return false end

    local queueMode = (options and options.Queue == true) or entry.Queue == true
    local now = UGCGameSystem.GetTimeSeconds(pc) or 0
    if queueMode and (session.activeEndsAt > now + 0.05 or #session.queue > 0) then
        session.queue[#session.queue + 1] = {entry = entry, options = options}
        if not session.queueTimer then
            drainQueue(session)
        end
        return true
    end

    -- 立即打断模式清空残留队列，保证紧急剧情/提示台词实时呈现。
    session.queue = {}
    clearQueueTimer(session)
    return playNow(session, entry, options)
end

-- 在本地客户端按时间偏移依次调度多条语音（例如开场连续广播 VO001 -> VO002 -> VO003）。
-- 参数 steps 为数组，每项为 { Id = 'VO001', Delay = 1.5, Options = {...} }。
function VoiceOver.PlaySequenceLocal(pc, steps)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return false end
    local session = sessionFor(pc)
    if not session or type(steps) ~= 'table' or #steps == 0 then return false end

    clearSequenceTimers(session)
    for _, step in ipairs(steps) do
        local delay = tonumber(step.Delay) or 0
        if delay <= 0 then
            VoiceOver.PlayLocal(pc, step.Id, 0, step.Options)
        else
            local timer
            timer = UGCTimerUtility.CreateLuaTimer(delay, function()
                if not valid(pc) or localSessions[pc] ~= session then return end
                for idx, handle in ipairs(session.sequenceTimers) do
                    if handle == timer then
                        table.remove(session.sequenceTimers, idx)
                        break
                    end
                end
                VoiceOver.PlayLocal(pc, step.Id, 0, step.Options)
            end, false, 'EscapeX.VoiceOver.Seq')
            session.sequenceTimers[#session.sequenceTimers + 1] = timer
        end
    end
    return true
end

-- 异步预加载一批 VO 的 Wwise 事件资产，在开场说明图期间提前暖机，避免过场首播阻塞主线程。
function VoiceOver.PreloadLocal(pc, voIds)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) or type(voIds) ~= 'table' then return end
    for _, voId in ipairs(voIds) do
        local entry = VoiceOver.ResolveEntry(voId)
        local path = entry and entry.EventPath
        if type(path) == 'string' and path ~= '' then
            if path:sub(1, 1) ~= '/' then
                path = UGCGameSystem.GetUGCResourcesFullPath(path)
            end
            if not valid(preloadedEvents[path]) then
                -- AsyncLoadObject 接受字符串资产路径；AsyncLoadObjectBySoftPath 仅接受 FSoftObjectPath 结构体。
                UGCObjectUtility.AsyncLoadObject(path, function(loaded)
                    if valid(loaded) then preloadedEvents[path] = loaded end
                end, nil)
            end
        end
    end
end

-- 仅在本地客户端推送指定 VO 的通用提示字幕而不播音，供自带 Wwise 音轨的 LevelSequence 同步字幕使用。
function VoiceOver.ShowSubtitleLocal(pc, voId, durationOverride)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return false end
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return false end
    local entry = VoiceOver.ResolveEntry(voId)
    if not entry or entry.ShowSubtitle == false then return false end
    local subtitle = formatSubtitle(entry)
    if not subtitle then return false end
    local baseDuration = tonumber(durationOverride) or tonumber(entry.Duration) or tonumber(entry.AudioDuration)
        or Config.Defaults.MinSubtitleSeconds or 2.2
    local subtitleDuration = math.max(Config.Defaults.MinSubtitleSeconds or 2.2, baseDuration)
    GlobalHUD.Text(pc, subtitle, subtitleDuration, true)
    return true
end

-- 从完整资产路径或短名中提取 LevelSequence 短名（如 'LS_GirlFarewell'），便于查表。
local function resolveSequenceKey(sequencePathOrName)
    if type(sequencePathOrName) ~= 'string' or sequencePathOrName == '' then return nil end
    local dotTail = sequencePathOrName:match('%.([^./]+)$')
    if dotTail then return dotTail end
    return sequencePathOrName:match('([^/]+)$') or sequencePathOrName
end

-- 按配置表为自带音轨的 LevelSequence 调度纯字幕，支持传入当前已播放偏移秒数以适配迟同步客户端。
function VoiceOver.PlaySequenceSubtitlesLocal(pc, sequencePathOrName, elapsedSeconds)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return false end
    local session = sessionFor(pc)
    if not session then return false end
    clearSubtitleTimers(session)
    local key = resolveSequenceKey(sequencePathOrName)
    local steps = key and Config.SequenceSubtitles and Config.SequenceSubtitles[key]
    if type(steps) ~= 'table' or #steps == 0 then return false end

    local elapsed = math.max(0, tonumber(elapsedSeconds) or 0)
    for _, step in ipairs(steps) do
        local startAt = tonumber(step.Delay) or 0
        local cueDuration = tonumber(step.Duration)
        local entry = VoiceOver.ResolveEntry(step.Id)
        local fallbackDur = entry and (tonumber(entry.Duration) or tonumber(entry.AudioDuration)) or 2.5
        local effectiveDur = cueDuration or fallbackDur
        local remainingDelay = startAt - elapsed
        if remainingDelay <= 0 then
            -- 迟同步时若当前台词仍在有效显示窗口内，则立即按剩余时长补显字幕。
            local remainingDisplay = effectiveDur - math.max(0, -remainingDelay)
            if remainingDisplay > 0.2 then
                VoiceOver.ShowSubtitleLocal(pc, step.Id, remainingDisplay)
            end
        else
            local timer
            timer = UGCTimerUtility.CreateLuaTimer(remainingDelay, function()
                if not valid(pc) or localSessions[pc] ~= session then return end
                for idx, handle in ipairs(session.subtitleTimers) do
                    if handle == timer then
                        table.remove(session.subtitleTimers, idx)
                        break
                    end
                end
                VoiceOver.ShowSubtitleLocal(pc, step.Id, cueDuration)
            end, false, 'EscapeX.VoiceOver.SubSeq')
            session.subtitleTimers[#session.subtitleTimers + 1] = timer
        end
    end
    return true
end

-- 取消当前尚未触发的过场纯字幕定时器；已显示到屏幕上的当前字幕按原时长自然淡出。
function VoiceOver.ClearSequenceSubtitlesLocal(pc)
    local session = pc and localSessions[pc]
    if not session then return end
    clearSubtitleTimers(session)
end

-- 返回本地控制器当前是否正处于配音播报或排队窗口内，供环境/喘气等音效自动避让对白。
function VoiceOver.IsPlayingLocal(pc)
    local session = pc and localSessions[pc]
    if not session then return false end
    local now = UGCGameSystem.GetTimeSeconds(pc) or 0
    return (session.activeEndsAt or 0) > now or (session.queue and #session.queue > 0)
end

-- 停止当前本地语音并清理所有待执行的排队与序列定时器。
-- 仅在本地控制器退出或显式中止过场序列时调用。
function VoiceOver.StopLocal(pc)
    local session = pc and localSessions[pc]
    if not session then return end
    stopActiveSound(session)
    session.queue = {}
    clearQueueTimer(session)
    clearSequenceTimers(session)
    clearSubtitleTimers(session)
end

-- 向单个服务端玩家控制器派发一次 VO RPC。
local function dispatchToController(pc, id, serial, queueFlag)
    if not valid(pc) then return false end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key) == 'number' and key >= 0 and UGCPlayerStateSystem.IsExit(key) then
        return false
    end
    UnrealNetwork.CallUnrealRPC(pc, pc, 'ClientPlayVoiceOver', id, serial, queueFlag == true)
    return true
end

-- 服务端向全体在线未退局玩家播报指定 VO。
-- 参数 worldContext 为任意具备权威性的服务端 Actor，voId 为编号，options 可选。
-- 返回成功派发的客户端数量；参数无效或无权威性时返回 0。
function VoiceOver.PlayAll(worldContext, voId, options)
    if not valid(worldContext) or not worldContext:HasAuthority() then return 0 end
    local entry, id = VoiceOver.ResolveEntry(voId, options)
    if not entry then return 0 end

    nextServerSerial = nextServerSerial + 1
    local serial = nextServerSerial
    local queueFlag = (options and options.Queue == true) or entry.Queue == true
    local sent = 0
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if dispatchToController(pc, id, serial, queueFlag) then
            sent = sent + 1
        end
    end
    return sent
end

-- 服务端向单个指定玩家播报 VO。
-- 参数 target 可为 PlayerController 对象或非负 PlayerKey 数值。
function VoiceOver.PlayForPlayer(target, voId, options)
    local pc = target
    if type(target) == 'number' then
        if target < 0 then return false end
        pc = UGCGameSystem.GetPlayerControllerByPlayerKey(target)
    end
    if not valid(pc) or not pc:HasAuthority() then return false end
    local entry, id = VoiceOver.ResolveEntry(voId, options)
    if not entry then return false end

    nextServerSerial = nextServerSerial + 1
    local queueFlag = (options and options.Queue == true) or entry.Queue == true
    return dispatchToController(pc, id, nextServerSerial, queueFlag)
end

-- 查询 CharacterSpeech 某个台词组与触发点绑定的默认 VO 编号与配置。
function VoiceOver.GetSpeechCueBinding(profile, cue)
    local group = Config.SpeechCueBindings and Config.SpeechCueBindings[profile]
    local voId = group and group[cue]
    if not voId then return nil, nil end
    local entry = Config.Entries and Config.Entries[voId]
    if not entry or entry.Status == 'Deprecated' then return nil, nil end
    return voId, entry
end

-- 查询课桌随机内容物行名绑定的 VO 编号。
function VoiceOver.GetDeskContentVoiceId(outcomeId)
    if type(outcomeId) ~= 'string' then return nil end
    return Config.DeskContentBindings and Config.DeskContentBindings[outcomeId] or nil
end

return VoiceOver
