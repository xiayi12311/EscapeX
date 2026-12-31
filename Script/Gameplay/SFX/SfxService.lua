-- 本文件遵循 EscapeX 项目的授权约定。
-- 统一管理游戏音效（SFX）的服务端派发、客户端 3D 播放、限频合并、同区并发控制与独立循环通道。
--
-- 运行时核心不变量：
-- 1. 全部 113 个 Wwise 事件均为 3D 模板，严禁调用 PlaySound2D。
--    本地/全场音效一律在本地玩家或相机位置调用 PlaySoundAtLocation。
-- 2. BgmService 独占 PlayerController 的 Actor 声道（切歌会调用 StopSoundByActor(pc)）。
--    本模块严禁对 PlayerController 调用 PlaySoundWithLoop 或 StopSoundByActor；
--    所有循环音效统一通过定时器续播并保存 soundId，停止时仅调用 StopSoundByID。
-- 3. 资产缺失、编号非法或播放返回 0 时必须显式输出 [SFX] ERROR: 日志，不写静默兜底。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxConfig')

local Sfx = {}

-- 缓存已加载或已确认失败的 UAkAudioEvent（false 表示路径已验证失败，避免每帧重复同步报错）。
local eventCache = {}
-- 客户端每条音效最近一次成功播放的时间戳，用于冷却限频（Cooldown）。
local lastPlayedAt = {}
-- 客户端每条音效当前仍在播放窗口内的到期时间列表，用于同区并发控制（MaxConcurrent）。
local activeWindows = {}
-- 按本地 PlayerController 弱引用保存循环通道与惊吓窗口状态，控制器销毁后自动回收。
local localSessions = setmetatable({}, {__mode = 'k'})

-- 判断 UE 对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的诊断日志，便于在客户端或服务端日志中按 [SFX] 检索。
local function log(message)
    ugcprint('[SFX] ' .. tostring(message))
end

-- 取得当前本地客户端 PlayerController；专用服务器或无本地控制器时返回 nil。
local function resolveLocalController(pc)
    if valid(pc) then
        if KismetSystemLibrary.IsDedicatedServer(pc) then return nil end
        if pc == UGCGameSystem.GetLocalPlayerController() then return pc end
        return nil
    end
    local localPc = UGCGameSystem.GetLocalPlayerController()
    if valid(localPc) and not KismetSystemLibrary.IsDedicatedServer(localPc) then
        return localPc
    end
    return nil
end

-- 读取客户端实时秒数作为冷却与循环调度时钟（不受暂停影响）。
local function realNow(context)
    if valid(context) then
        local ok, value = pcall(GameplayStatics.GetRealTimeSeconds, context)
        if ok and type(value) == 'number' and value == value then
            return value
        end
    end
    return os.clock()
end

-- 解析本地监听位置与朝向（优先本地 Pawn，其次相机，再退回控制器位置），用于无衰减的本地/全场 3D 播放。
local function resolveLocalTransform(pc)
    if not valid(pc) then return nil, nil end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    if valid(pawn) then
        return pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation()
    end
    if valid(pc.PlayerCameraManager) then
        return pc.PlayerCameraManager:GetCameraLocation(), pc.PlayerCameraManager:GetCameraRotation()
    end
    return pc:K2_GetActorLocation(), pc:K2_GetActorRotation()
end

-- 获取或创建本地控制器的循环与状态会话。
local function sessionFor(pc)
    local localPc = resolveLocalController(pc)
    if not localPc then return nil end
    local session = localSessions[localPc]
    if not session then
        session = {
            pc = localPc,
            loops = {},
            horrorUntil = 0,
        }
        localSessions[localPc] = session
    end
    return session
end

-- 规范化音效编号，支持带下划线（S_ClassBegin）、去下划线（SClassBegin）及大小写混写。
-- 返回标准编号字符串；无法识别时返回 nil。
function Sfx.NormalizeId(sfxId)
    if type(sfxId) ~= 'string' then return nil end
    local trimmed = sfxId:match('^%s*(.-)%s*$')
    if trimmed == '' then return nil end
    return Config.Lookup[trimmed:lower()]
end

-- 查询并校验单条音效配置。
-- options 可选：{ AllowReserved = true, AllowNative = true }。
-- 返回配置表与标准编号；不存在时记录错误并返回 nil 及原因码。
function Sfx.ResolveEntry(sfxId, options)
    local id = Sfx.NormalizeId(sfxId)
    if not id then
        log('ERROR: invalid sfx id: ' .. tostring(sfxId))
        return nil, 'INVALID_ID'
    end
    local entry = Config.Entries[id]
    if not entry then
        log('ERROR: sfx entry not found: ' .. tostring(id))
        return nil, 'NOT_FOUND'
    end
    if entry.Status == 'Reserved' and not (options and options.AllowReserved) then
        log('WARN: sfx ' .. id .. ' is reserved (gameplay not wired yet)')
        return nil, 'RESERVED'
    end
    if entry.Status == 'Native' and not (options and options.AllowNative) then
        return nil, 'NATIVE'
    end
    return entry, id
end

-- 加载并缓存音效对应的 UAkAudioEvent 资源对象。
-- 路径无效或对象类型错误时显式记录错误并返回 nil。
function Sfx.LoadEvent(sfxId, options)
    local entry, idOrReason = Sfx.ResolveEntry(sfxId, options)
    if not entry then return nil, idOrReason end
    local id = idOrReason
    local cached = eventCache[id]
    if cached ~= nil then
        if cached == false then return nil, 'LOAD_FAILED' end
        if valid(cached) then return cached, entry end
        eventCache[id] = nil
    end
    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(entry.EventPath)
    local event = UE.LoadObject(fullPath)
    if not valid(event) then
        log('ERROR: event unavailable id=' .. id .. ' path=' .. tostring(fullPath))
        eventCache[id] = false
        return nil, 'LOAD_FAILED'
    end
    eventCache[id] = event
    return event, entry
end

-- 异步预加载一组音效事件，用于开场说明图期间消除首播同步加载卡顿。
function Sfx.PreloadLocal(pc, sfxIds)
    local localPc = resolveLocalController(pc)
    if not localPc or type(sfxIds) ~= 'table' then return end
    for _, rawId in ipairs(sfxIds) do
        local entry, id = Sfx.ResolveEntry(rawId, {AllowReserved = true, AllowNative = true})
        if entry and eventCache[id] == nil then
            local fullPath = UGCGameSystem.GetUGCResourcesFullPath(entry.EventPath)
            UGCObjectUtility.AsyncLoadObject(fullPath, function(loaded)
                if valid(loaded) then
                    eventCache[id] = loaded
                else
                    log('ERROR: async preload failed id=' .. id .. ' path=' .. tostring(fullPath))
                end
            end, nil)
        end
    end
end

-- 检查限频（Cooldown）与并发上限（MaxConcurrent），通过后登记本次播放窗口。
local function tryAcquireSlot(entry, now, options)
    if options and options.IgnoreRateLimit then return true end
    local id = entry.Id
    local cooldown = (options and options.Cooldown) or entry.Cooldown
    if type(cooldown) == 'number' and cooldown > 0 then
        local last = lastPlayedAt[id]
        if last and (now - last) < cooldown then
            return false
        end
    end
    local maxConcurrent = (options and options.MaxConcurrent) or entry.MaxConcurrent
    if type(maxConcurrent) == 'number' and maxConcurrent > 0 then
        local list = activeWindows[id]
        if not list then
            list = {}
            activeWindows[id] = list
        end
        local writeIdx = 1
        for readIdx = 1, #list do
            if list[readIdx] > now then
                list[writeIdx] = list[readIdx]
                writeIdx = writeIdx + 1
            end
        end
        for clearIdx = writeIdx, #list do
            list[clearIdx] = nil
        end
        if #list >= maxConcurrent then
            return false
        end
        local duration = math.max(0.15, tonumber(entry.Duration) or 0.5)
        list[#list + 1] = now + duration
    end
    lastPlayedAt[id] = now
    return true
end

-- 停止单个正在播放的音效句柄；传入 nil 或 0 时安全忽略。
function Sfx.StopSound(soundId)
    if type(soundId) == 'number' and soundId ~= 0 then
        UGCSoundManagerSystem.StopSoundByID(soundId)
    end
end

-- 在本地客户端无衰减播放本地或全场音效（内部使用 3D PlaySoundAtLocation 贴身播放）。
-- 返回非零 soundId 表示播放成功；被限频、无效或播放失败时返回 0。
function Sfx.PlayLocal(pc, sfxId, options)
    local localPc = resolveLocalController(pc)
    if not localPc then return 0 end
    local event, entry = Sfx.LoadEvent(sfxId, options)
    if not event then return 0 end
    local now = realNow(localPc)
    if not tryAcquireSlot(entry, now, options) then return 0 end
    local loc, rot = resolveLocalTransform(localPc)
    if not loc then
        log('ERROR: local transform unavailable for ' .. entry.Id)
        return 0
    end
    local playingId = UGCSoundManagerSystem.PlaySoundAtLocation(event, loc, rot or {Pitch = 0, Yaw = 0, Roll = 0})
    if type(playingId) ~= 'number' or playingId == 0 then
        log('ERROR: PlaySoundAtLocation returned 0 for local sfx ' .. entry.Id)
        return 0
    end
    return playingId
end

-- 在客户端指定世界坐标播放 3D 定位音效。专用服务器上直接忽略并返回 0。
function Sfx.PlayAtLocation(worldContext, sfxId, location, rotation, options)
    if not valid(worldContext) or KismetSystemLibrary.IsDedicatedServer(worldContext) then return 0 end
    if type(location) ~= 'table' and type(location) ~= 'userdata' then
        log('ERROR: invalid location for sfx ' .. tostring(sfxId))
        return 0
    end
    local event, entry = Sfx.LoadEvent(sfxId, options)
    if not event then return 0 end
    local now = realNow(worldContext)
    if not tryAcquireSlot(entry, now, options) then return 0 end
    local rot = rotation or {Pitch = 0, Yaw = 0, Roll = 0}
    local playingId = UGCSoundManagerSystem.PlaySoundAtLocation(event, location, rot)
    if type(playingId) ~= 'number' or playingId == 0 then
        log('ERROR: PlaySoundAtLocation returned 0 for world sfx ' .. entry.Id)
        return 0
    end
    return playingId
end

-- 在客户端依附指定 Actor 播放 3D 定位音效（Actor 销毁时自动停止）。
-- 严禁传入本地 PlayerController，避免与 BgmService 声道混用。
function Sfx.PlayAttachActor(actor, sfxId, options)
    if not valid(actor) or KismetSystemLibrary.IsDedicatedServer(actor) then return 0 end
    if actor == UGCGameSystem.GetLocalPlayerController() then
        log('ERROR: PlayAttachActor forbids PlayerController (owned by BgmService): ' .. tostring(sfxId))
        return 0
    end
    local event, entry = Sfx.LoadEvent(sfxId, options)
    if not event then return 0 end
    local now = realNow(actor)
    if not tryAcquireSlot(entry, now, options) then return 0 end
    local playingId = UGCSoundManagerSystem.PlaySoundAttachActor(event, actor, true)
    if type(playingId) ~= 'number' or playingId == 0 then
        log('ERROR: PlaySoundAttachActor returned 0 for sfx ' .. entry.Id)
        return 0
    end
    return playingId
end

-- 触发一次循环通道的音频段，优先附着目标 Actor 或本地 Pawn 以跟随移动不衰减。
local function playLoopBeat(localPc, loop)
    local event = loop.event
    if not valid(event) then return 0 end
    local playingId = 0
    if loop.attachMode == 'LocalPawn' then
        local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(localPc)
        if valid(pawn) then
            playingId = UGCSoundManagerSystem.PlaySoundAttachActor(event, pawn, true)
        else
            local loc, rot = resolveLocalTransform(localPc)
            if loc then
                playingId = UGCSoundManagerSystem.PlaySoundAtLocation(event, loc, rot or {Pitch = 0, Yaw = 0, Roll = 0})
            end
        end
    elseif loop.attachMode == 'Actor' then
        if not valid(loop.attachActor) then
            return nil
        end
        playingId = UGCSoundManagerSystem.PlaySoundAttachActor(event, loop.attachActor, true)
    elseif loop.location then
        playingId = UGCSoundManagerSystem.PlaySoundAtLocation(event, loop.location, {Pitch = 0, Yaw = 0, Roll = 0})
    else
        local loc, rot = resolveLocalTransform(localPc)
        if loc then
            playingId = UGCSoundManagerSystem.PlaySoundAtLocation(event, loc, rot or {Pitch = 0, Yaw = 0, Roll = 0})
        end
    end
    if type(playingId) ~= 'number' or playingId == 0 then
        log('ERROR: loop beat failed key=' .. tostring(loop.key) .. ' sfx=' .. tostring(loop.sfxId))
        return 0
    end
    -- 仅保留最近两段句柄以支持微小重叠无缝衔接，同时释放更早句柄。
    loop.soundIds[#loop.soundIds + 1] = playingId
    while #loop.soundIds > 2 do
        table.remove(loop.soundIds, 1)
    end
    return playingId
end

-- 在本地客户端启动或维持一个独立循环音效通道。
-- 参数 loopKey 为通道唯一键；options 可选：{ AttachActor = actor|'LocalPawn', Location = vec, AllowReserved = bool, AllowNative = bool }。
-- 同一 loopKey 已播放相同音效时幂等返回 true，不会重复叠加。
function Sfx.StartLoop(pc, loopKey, sfxId, options)
    local session = sessionFor(pc)
    if not session or type(loopKey) ~= 'string' or loopKey == '' then return false end
    local event, entry = Sfx.LoadEvent(sfxId, options)
    if not event then return false end

    local existing = session.loops[loopKey]
    local attachOpt = options and options.AttachActor
    if existing and existing.sfxId == entry.Id then
        if attachOpt == nil or existing.attachActor == attachOpt
            or (attachOpt == 'LocalPawn' and existing.attachMode == 'LocalPawn') then
            return true
        end
    end
    if existing then
        Sfx.StopLoop(session.pc, loopKey)
    end

    local attachMode = 'LocalPawn'
    local attachActor = nil
    local location = nil
    if attachOpt == 'LocalPawn' or attachOpt == nil then
        if options and options.Location then
            attachMode = 'Location'
            location = options.Location
        else
            attachMode = 'LocalPawn'
        end
    else
        if attachOpt == session.pc then
            log('ERROR: StartLoop forbids attaching to PlayerController: ' .. loopKey)
            return false
        end
        if not valid(attachOpt) then
            log('ERROR: StartLoop invalid AttachActor for key=' .. loopKey)
            return false
        end
        attachMode = 'Actor'
        attachActor = attachOpt
    end

    local overlap = Config.Defaults.LoopOverlapSeconds or 0.12
    local minInterval = Config.Defaults.MinLoopIntervalSeconds or 0.50
    local interval = math.max(minInterval, (tonumber(entry.Duration) or 6.0) - overlap)
    local loop = {
        key = loopKey,
        sfxId = entry.Id,
        event = event,
        attachMode = attachMode,
        attachActor = attachActor,
        location = location,
        soundIds = {},
        timer = nil,
    }
    local firstId = playLoopBeat(session.pc, loop)
    if firstId == nil or firstId == 0 then
        return false
    end
    session.loops[loopKey] = loop
    loop.timer = UGCTimerUtility.CreateLuaTimer(interval, function()
        if not valid(session.pc) or localSessions[session.pc] ~= session or session.loops[loopKey] ~= loop then
            return
        end
        local id = playLoopBeat(session.pc, loop)
        if id == nil then
            Sfx.StopLoop(session.pc, loopKey)
        end
    end, true, 'EscapeX.SFX.Loop.' .. loopKey)
    return true
end

-- 停止指定循环通道并精确释放其所有在播 soundId，绝不影响 BGM 或其他音效。
function Sfx.StopLoop(pc, loopKey)
    local localPc = resolveLocalController(pc)
    local session = localPc and localSessions[localPc]
    if not session or type(loopKey) ~= 'string' then return false end
    local loop = session.loops[loopKey]
    if not loop then return false end
    session.loops[loopKey] = nil
    if loop.timer then
        UGCTimerUtility.RemoveLuaTimer(loop.timer)
        loop.timer = nil
    end
    for _, soundId in ipairs(loop.soundIds) do
        Sfx.StopSound(soundId)
    end
    loop.soundIds = {}
    return true
end

-- 查询指定循环通道当前是否处于活跃状态。
function Sfx.IsLoopActive(pc, loopKey)
    local localPc = resolveLocalController(pc)
    local session = localPc and localSessions[localPc]
    return session ~= nil and session.loops[loopKey] ~= nil
end

-- 停止本地控制器的全部 SFX 循环通道并清理会话（供 PlayerController:ReceiveEndPlay 与 GM stop 调用）。
function Sfx.StopAllLoops(pc)
    local localPc = resolveLocalController(pc)
    local session = localPc and localSessions[localPc]
    if not session then return 0 end
    local keys = {}
    for key in pairs(session.loops) do
        keys[#keys + 1] = key
    end
    for _, key in ipairs(keys) do
        Sfx.StopLoop(localPc, key)
    end
    return #keys
end

-- 销毁本地控制器的 SFX 会话表引用（在控制器退出关卡时调用）。
function Sfx.ClearLocal(pc)
    if not pc then return end
    Sfx.StopAllLoops(pc)
    localSessions[pc] = nil
end

-- 记录一次贴脸惊吓音的结束时间，用于抑制短时间内的任务提示音（S_Task）。
function Sfx.MarkHorrorPlayed(pc, durationSeconds)
    local session = sessionFor(pc)
    if not session then return end
    local span = tonumber(durationSeconds) or Config.Defaults.HorrorSuppressTaskSeconds or 1.5
    session.horrorUntil = realNow(session.pc) + span
end

-- 返回当前是否仍处于惊吓避让窗口内。
function Sfx.IsInHorrorWindow(pc)
    local localPc = resolveLocalController(pc)
    local session = localPc and localSessions[localPc]
    if not session then return false end
    return realNow(localPc) < (session.horrorUntil or 0)
end

-- 内部工具：向单个有效未退局玩家控制器派发一次 ClientPlaySfx RPC。
local function dispatchToController(pc, id, mode, hasLoc, x, y, z, allowExtra)
    if not valid(pc) then return false end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key) == 'number' and key >= 0 and UGCPlayerStateSystem.IsExit(key) then
        return false
    end
    UnrealNetwork.CallUnrealRPC(pc, pc, 'ClientPlaySfx', id, mode, hasLoc == true, x or 0, y or 0, z or 0, allowExtra == true)
    return true
end

-- 服务端向全体在线未退局玩家派发全场音效（无衰减，在各客户端贴身 3D 播放）。
-- 返回成功派发的客户端数量。
function Sfx.PlayAll(worldContext, sfxId, options)
    if not valid(worldContext) or not worldContext:HasAuthority() then return 0 end
    local entry, id = Sfx.ResolveEntry(sfxId, options)
    if not entry then return 0 end
    local allowExtra = options and (options.AllowReserved == true or options.AllowNative == true)
    local sent = 0
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if dispatchToController(pc, id, 'Global', false, 0, 0, 0, allowExtra) then
            sent = sent + 1
        end
    end
    return sent
end

-- 服务端向全体在线未退局玩家派发 3D 世界定位音效（带空间方向与衰减）。
function Sfx.PlayAtLocationAll(worldContext, sfxId, location, options)
    if not valid(worldContext) or not worldContext:HasAuthority() then return 0 end
    if type(location) ~= 'table' and type(location) ~= 'userdata' then
        log('ERROR: PlayAtLocationAll invalid location for ' .. tostring(sfxId))
        return 0
    end
    local entry, id = Sfx.ResolveEntry(sfxId, options)
    if not entry then return 0 end
    local allowExtra = options and (options.AllowReserved == true or options.AllowNative == true)
    local sent = 0
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if dispatchToController(pc, id, 'Location', true, location.X or 0, location.Y or 0, location.Z or 0, allowExtra) then
            sent = sent + 1
        end
    end
    return sent
end

-- 服务端向单个指定玩家派发本地音效；target 可为 PlayerController 或非负 PlayerKey。
function Sfx.PlayForPlayer(target, sfxId, options)
    local pc = target
    if type(target) == 'number' then
        if target < 0 then return false end
        pc = UGCGameSystem.GetPlayerControllerByPlayerKey(target)
    end
    if not valid(pc) or not pc:HasAuthority() then return false end
    local entry, id = Sfx.ResolveEntry(sfxId, options)
    if not entry then return false end
    local allowExtra = options and (options.AllowReserved == true or options.AllowNative == true)
    return dispatchToController(pc, id, 'Local', false, 0, 0, 0, allowExtra)
end

-- 服务端通知全体在线客户端停止指定循环音效槽；loopKey 为 'ALL' 时停止全部 SFX 循环。
function Sfx.StopLoopAll(worldContext, loopKey)
    if not valid(worldContext) or not worldContext:HasAuthority() then return 0 end
    local sent = 0
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            UnrealNetwork.CallUnrealRPC(pc, pc, 'ClientStopSfx', tostring(loopKey or 'ALL'))
            sent = sent + 1
        end
    end
    return sent
end

-- 服务端通知单个客户端停止指定循环音效槽。
function Sfx.StopLoopForPlayer(target, loopKey)
    local pc = target
    if type(target) == 'number' then
        if target < 0 then return false end
        pc = UGCGameSystem.GetPlayerControllerByPlayerKey(target)
    end
    if not valid(pc) or not pc:HasAuthority() then return false end
    UnrealNetwork.CallUnrealRPC(pc, pc, 'ClientStopSfx', tostring(loopKey or 'ALL'))
    return true
end

-- 客户端消费服务端 ClientPlaySfx RPC 的统一入口。
function Sfx.HandleClientPlayRpc(pc, sfxId, mode, hasLoc, x, y, z, allowExtra)
    local localPc = resolveLocalController(pc)
    if not localPc then return 0 end
    local opts = allowExtra and {AllowReserved = true, AllowNative = true} or nil
    if mode == 'Location' and hasLoc then
        return Sfx.PlayAtLocation(localPc, sfxId, {X = x or 0, Y = y or 0, Z = z or 0}, nil, opts)
    end
    return Sfx.PlayLocal(localPc, sfxId, opts)
end

-- 客户端消费服务端 ClientStopSfx RPC 的统一入口。
function Sfx.HandleClientStopRpc(pc, loopKey)
    local localPc = resolveLocalController(pc)
    if not localPc then return end
    if loopKey == 'ALL' or loopKey == '' then
        Sfx.StopAllLoops(localPc)
    else
        Sfx.StopLoop(localPc, loopKey)
    end
end

-- 预留接口：供后续校门结局接入 S_Open / S_ClassEnd / S_Day / S_Photo / S_Win。
function Sfx.PlayEndingSfx(pc, sfxId, location)
    local opts = {AllowReserved = true}
    if sfxId == 'S_Day' then
        return Sfx.StartLoop(pc, 'EndingDay', 'S_Day', opts)
    end
    if location then
        return Sfx.PlayAtLocation(pc, sfxId, location, nil, opts)
    end
    return Sfx.PlayLocal(pc, sfxId, opts)
end

-- 预留接口：校门合影结束时停止天亮循环底噪（S_Day）。
function Sfx.StopEndingDayLoop(pc)
    return Sfx.StopLoop(pc, 'EndingDay')
end

return Sfx
