-- 许可沿用 EscapeX 项目。客户端背景音乐总控：按已复制玩法状态维护唯一曲目，并处理循环、续播和离场清理。
-- 音频一律附在本机 PlayerController 上播放；该控制器上的 BGM 由本模块独占并统一停止。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.BGM.BgmConfig')
local Bgm = {}
local states = setmetatable({}, {__mode = 'k'})
local eventCache = {}
local classCache = {}

-- 判断引擎对象引用是否仍有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出统一的 BGM 运行日志，便于 PIE 对齐各阶段开始、停止和循环时间。
local function log(message)
    ugcprint('[BGM] ' .. tostring(message))
end

-- 按曲目编号加载并缓存 Wwise 事件。路径错误直接报错，不静默跳过。
local function eventFor(key)
    local cached = eventCache[key]
    if cached ~= nil then return cached or nil end
    local track = Config.Tracks[key]
    if not track or type(track.EventPath) ~= 'string' then
        log('ERROR: unknown track ' .. tostring(key))
        eventCache[key] = false
        return nil
    end
    local event = UE.LoadObject(UGCGameSystem.GetUGCResourcesFullPath(track.EventPath))
    if not valid(event) then
        log('ERROR: event unavailable ' .. tostring(track.EventPath))
        eventCache[key] = false
        return nil
    end
    eventCache[key] = event
    return event
end

-- 按资源路径加载并缓存守点启动点蓝图类，供客户端读取已复制的防守 HUD 状态。
local function classFor(path)
    if type(path) ~= 'string' then return nil end
    local cached = classCache[path]
    if cached ~= nil then return cached or nil end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(path))
    classCache[path] = class or false
    return class or nil
end

-- 使用客户端实时时间作为播放时钟；音效仍在运行，不依赖可能暂停的玩法时间。
local function realNow(pc)
    return GameplayStatics.GetRealTimeSeconds(pc)
end

-- 计算当前曲目（或续播片段）已播放到的毫秒位置，供窗边过场短停后续播。
local function currentOffsetMilliseconds(state, now)
    local current = state.Current
    if not current or current.Ended then return 0 end
    local elapsed = math.max(0, (now - current.StartedAt) * 1000)
    if current.Mode == 'loop' then
        local duration = Config.Tracks[current.Key].DurationMilliseconds
        return math.floor((current.StartMilliseconds + elapsed) % duration)
    end
    return math.floor(current.StartMilliseconds + elapsed)
end

-- 停止本客户端当前的 BGM。仅 BGM 依附 PlayerController，避免影响角色脚步和空间语音。
local function stopCurrent(pc, state, reason)
    local current = state.Current
    if not current then return end
    if not current.Ended then
        local ok, err = pcall(UGCSoundManagerSystem.StopSoundByActor, pc)
        if not ok then log('ERROR: stop failed track=' .. tostring(current.Key) .. ' detail=' .. tostring(err)) end
        log('stop ' .. tostring(current.Id) .. ' reason=' .. tostring(reason))
    end
    state.Current = nil
end

-- 立即开始一个曲目或区间。loopResume 表示从暂停点播完余下部分后转为原生循环。
local function startCue(pc, state, cue, now)
    local track = Config.Tracks[cue.Key]
    local event = eventFor(cue.Key)
    if not track or not event then return false end
    stopCurrent(pc, state, 'switch')

    local duration = track.DurationMilliseconds
    local startMs = math.max(0, math.floor(tonumber(cue.StartMilliseconds) or 0))
    local endMs = math.min(duration, math.floor(tonumber(cue.EndMilliseconds) or duration))
    if startMs >= endMs then
        log('ERROR: invalid range track=' .. tostring(cue.Key) .. ' start=' .. startMs .. ' end=' .. endMs)
        return false
    end

    local mode = track.Playback
    local appliedMode = mode
    local ok, err
    if mode == 'loop' and startMs == 0 and not cue.RepeatRange then
        ok, err = pcall(UGCSoundManagerSystem.PlaySoundWithLoop, event, pc)
        if ok then
            state.Current = {
                Id = cue.Id, Key = cue.Key, Mode = 'loop', StartedAt = now,
                StartMilliseconds = 0, EndMilliseconds = duration, Ended = false,
            }
        end
    else
        ok, err = pcall(UGCSoundManagerSystem.PlaySoundWithRange, event, pc, startMs, endMs, 0)
        if ok then
            local playbackMode = 'once'
            if cue.RepeatRange then
                playbackMode = 'range-loop'
            elseif mode == 'loop' and startMs > 0 then
                playbackMode = 'loop-resume'
            end
            appliedMode = playbackMode
            state.Current = {
                Id = cue.Id, Key = cue.Key, Mode = playbackMode, StartedAt = now,
                StartMilliseconds = startMs, EndMilliseconds = endMs, Ended = false,
            }
        end
    end
    if not ok then
        log('ERROR: start failed track=' .. tostring(cue.Key) .. ' detail=' .. tostring(err))
        return false
    end
    if cue.Key == 'BGM01' then state.LobbyResumeMilliseconds = nil end
    log(string.format('start %s startMs=%d endMs=%d mode=%s', tostring(cue.Id), startMs, endMs, appliedMode))
    return true
end

-- 推进当前曲目状态：区间曲目结束后停止，分段曲目回卷，暂停续播结束后切回原生循环。
local function updateCurrent(pc, state, now)
    local current = state.Current
    if not current or current.Ended or current.Mode == 'loop' then return end
    local duration = (current.EndMilliseconds - current.StartMilliseconds) / 1000
    if now - current.StartedAt < duration then return end

    if current.Mode == 'range-loop' then
        startCue(pc, state, {
            Id = current.Id, Key = current.Key, RepeatRange = true,
            StartMilliseconds = current.StartMilliseconds, EndMilliseconds = current.EndMilliseconds,
        }, now)
    elseif current.Mode == 'loop-resume' then
        startCue(pc, state, {Id = current.Id, Key = current.Key}, now)
    else
        current.Ended = true
        log('ended ' .. tostring(current.Id))
    end
end

-- 获取守点启动点并读取复制 HUD 状态；同一局内复用 Actor，失效或重开时再扫描。
local function findDefenseHud(pc, state)
    local point = state.DefensePoint
    if not valid(point) then
        point = nil
        state.DefensePoint = nil
        local class = classFor(Config.DefenseStartPointClassPath)
        if not class then
            if not state.WarnedDefenseClass then
                state.WarnedDefenseClass = true
                log('ERROR: defense start point class unavailable ' .. tostring(Config.DefenseStartPointClassPath))
            end
            return nil
        end
        for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, class) or {}) do
            if valid(actor) and actor.Enabled ~= false then
                point = actor
                state.DefensePoint = actor
                break
            end
        end
    end
    if not valid(point) then return nil end
    local hud = point.DefenseHUDState
    if type(hud) == 'table' or type(hud) == 'userdata' then return hud end
    return nil
end

-- 生成 M_Boss 的指定半段；区间仅取有效战斗段落，循环由 updateCurrent 负责。
local function bossCue(state, phase)
    local track = Config.Tracks.MBoss
    local id = 'MBoss:Phase' .. tostring(phase)
    if phase == 1 then
        return {Id = id, Key = 'MBoss', RepeatRange = true,
            StartMilliseconds = track.Phase1StartMilliseconds,
            EndMilliseconds = track.Phase1EndMilliseconds}
    end
    return {Id = id, Key = 'MBoss', RepeatRange = true,
        StartMilliseconds = track.Phase2StartMilliseconds,
        EndMilliseconds = track.Phase2EndMilliseconds}
end

-- 从当前复制状态解析本客户端应播放的唯一曲目。优先级为结局、Boss、守点、逃跑、体育馆、走廊。
local function resolveCue(pc, state, now)
    if state.EndingActive then
        return {Id = 'MEnd', Key = 'MEnd'}
    end
    local gs = UGCGameSystem.GetGameState()
    if not valid(gs) then return nil end

    local hud = findDefenseHud(pc, state)
    local bossState = hud and hud.BossState or nil
    if bossState == 'SpawningPhase1' or bossState == 'Phase1Active' then
        state.BossTransitionStartedAt = nil
        return bossCue(state, 1)
    elseif bossState == 'Transitioning' then
        if not state.BossTransitionStartedAt then state.BossTransitionStartedAt = now end
        if now - state.BossTransitionStartedAt < Config.BossTransitionSilenceSeconds then return nil end
        return bossCue(state, 2)
    elseif bossState == 'Phase2Active' or bossState == 'Active' then
        state.BossTransitionStartedAt = nil
        return bossCue(state, 2)
    end
    state.BossTransitionStartedAt = nil

    local phase = hud and hud.Phase or nil
    if phase ~= 'Fighting' and phase ~= 'Preparing' then
        state.DefenseRunId = nil
        state.DefenseOffsetMilliseconds = nil
    end
    if phase == 'Fighting' then
        local runId = tostring(hud.RunId or 'current')
        if state.DefenseRunId ~= runId then
            state.DefenseRunId = runId
            local percent = math.max(0, math.min(1, tonumber(hud.Percent) or 0))
            state.DefenseOffsetMilliseconds = math.floor(percent * Config.DefenseCombatSeconds * 1000)
        end
        local startMs = state.DefenseOffsetMilliseconds or 0
        local duration = Config.Tracks.MDef.DurationMilliseconds
        if startMs < duration then
            return {Id = 'MDef:' .. runId, Key = 'MDef', StartMilliseconds = startMs, EndMilliseconds = duration}
        end
    end

    local class2 = gs.Class2GymProgress
    local chasePhase = class2 and class2.Phase or 'Idle'
    if chasePhase == 'Idle' or chasePhase == 'Complete' then
        state.ChaseStoppedReason = nil
    end
    if chasePhase == 'Chasing' and not state.ChaseStoppedReason then
        local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
        local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
        -- PlayerStateSystem 的存活查询仅限服务器，客户端用角色状态判断本地玩家是否仍可追逐。
        if type(key) == 'number' and key >= 0 and valid(pawn)
            and UGCGenericCharacterSystem.IsAlive(pawn) then
            return {Id = 'MChase', Key = 'MChase'}
        end
    end

    local gymState = tonumber(gs.GymExplorationState) or 0
    local gymChase = gs.GymChaseProgress
    local gymChasePhase = gymChase and gymChase.Phase or 'Idle'
    if gymChasePhase ~= 'EndCutscene' and gymChasePhase ~= 'Complete'
        and (gymState ~= 0 or gymChasePhase ~= 'Idle') then
        return {Id = 'MGym', Key = 'MGym'}
    end

    if state.OpeningFinished and not state.LobbyPaused and chasePhase == 'Idle' then
        return {Id = 'BGM01', Key = 'BGM01',
            StartMilliseconds = state.LobbyResumeMilliseconds or 0}
    end
    return nil
end

-- 将结算出的曲目与当前播放状态同步；同一曲目只在首次进入时起播，避免轮询反复重置。
local function sync(pc, state)
    local now = realNow(pc)
    updateCurrent(pc, state, now)
    local desired = resolveCue(pc, state, now)
    local current = state.Current
    if desired and current and current.Id == desired.Id then return end
    if not desired then
        stopCurrent(pc, state, 'stage')
        return
    end
    startCue(pc, state, desired, now)
end

-- 事件回调中执行同步，任何脚本错误都带调用来源输出并停止本控制器的后续轮询。
local function syncNow(pc, source)
    local state = states[pc]
    if not state or not valid(pc) then return false end
    local ok, err = xpcall(function() sync(pc, state) end, debug.traceback)
    if not ok then
        log('ERROR: sync failed source=' .. tostring(source) .. ' detail=' .. tostring(err))
        if state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer); state.Timer = nil end
        stopCurrent(pc, state, 'script-error')
        return false
    end
    return true
end

-- 在本地玩家控制器入场后启动背景音乐调度；专用服务器与非本地控制器直接忽略。
function Bgm.Begin(pc)
    if not valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController()
        or KismetSystemLibrary.IsDedicatedServer(pc) then
        return
    end
    if states[pc] then Bgm.End(pc) end
    local state = {
        OpeningFinished = pc.StartSequenceEnabled == false,
        LobbyPaused = false,
        LobbyResumeMilliseconds = 0,
        ChaseStoppedReason = nil,
        EndingActive = false,
        DefenseRunId = nil,
        DefenseOffsetMilliseconds = nil,
        BossTransitionStartedAt = nil,
        DefensePoint = nil,
        Current = nil,
        Timer = nil,
    }
    states[pc] = state
    state.Timer = UGCTimerUtility.CreateLuaTimer(Config.RefreshSeconds, function()
        if not valid(pc) or states[pc] ~= state then return end
        syncNow(pc, 'tick')
    end, true, 'EscapeX.BGM')
    syncNow(pc, 'begin')
end

-- 在开场广播结束后允许走廊/教室音乐进入；由 StartSequence 的本地结束回调触发。
function Bgm.NotifyOpeningFinished(pc)
    local state = states[pc]
    if not state or state.OpeningFinished then return end
    state.OpeningFinished = true
    syncNow(pc, 'opening-finished')
end

-- 在班主任贴窗过场开始前短停 BGM01，结束后从原位置继续；由本地过场触发器和释放回调成对调用。
function Bgm.SetLobbyPaused(pc, paused)
    local state = states[pc]
    if not state then return end
    paused = paused == true
    if state.LobbyPaused == paused then return end
    if paused then
        local current = state.Current
        if current and current.Key == 'BGM01' and not current.Ended then
            state.LobbyResumeMilliseconds = currentOffsetMilliseconds(state, realNow(pc))
        else
            state.LobbyResumeMilliseconds = 0
        end
    end
    state.LobbyPaused = paused
    syncNow(pc, paused and 'lobby-pause' or 'lobby-resume')
end

-- 处理本客户端玩家在逃亡中已安全到达、被抓或淘汰的通知，只停止该玩家当前的 MChase。
function Bgm.NotifyChaseStopped(pc, reason)
    local state = states[pc]
    if not state then return end
    state.ChaseStoppedReason = tostring(reason or 'stopped')
    log('chase stopped local player reason=' .. state.ChaseStoppedReason)
    syncNow(pc, 'chase-stop')
end

-- 向指定玩家的客户端发送个人逃亡结束通知；服务器在通过、被抓、死亡或淘汰时调用。
function Bgm.ServerStopChaseForPlayer(playerKey, reason)
    if type(playerKey) ~= 'number' or playerKey < 0 or not UGCGameSystem.IsServer() then return false end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerKey(playerKey)
    if not valid(controller) then return false end
    UnrealNetwork.CallUnrealRPC(controller, controller, 'ClientBgmChaseStopped', tostring(reason or 'stopped'))
    return true
end

-- 在结局片段开始时切入 MEnd；供校门结局实现到位后调用。
function Bgm.NotifyEndingStarted(pc)
    local state = states[pc]
    if not state then return end
    state.EndingActive = true
    syncNow(pc, 'ending-start')
end

-- 在合影结束时切掉 MEnd；后续取消结局展示时也可调用以恢复按阶段选曲。
function Bgm.NotifyEndingFinished(pc)
    local state = states[pc]
    if not state then return end
    state.EndingActive = false
    syncNow(pc, 'ending-finish')
end

-- 停止本客户端 BGM 调度并释放所有定时器；控制器离场或模块重载时调用。
function Bgm.End(pc)
    local state = states[pc]
    if not state then return end
    states[pc] = nil
    if state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer) end
    stopCurrent(pc, state, 'end-play')
end

return Bgm
