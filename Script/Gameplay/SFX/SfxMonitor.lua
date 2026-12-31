-- 本文件遵循 EscapeX 项目的授权约定。
-- 客户端环境循环与状态边沿音效监测器：挂在本地 UGCPlayerController 生命周期上，
-- 以统一低频轮询驱动环境循环（S_Electric/S_Gym/S_Wind）、玩家体感边沿（S_Breath/S_Fall/S_Hurt/S_Down/S_Chalk）、
-- 保安室伪人声场（S_Mob/S_MobStep）与变异巨怪脚步（S_Giant），避免在大量 Actor 上各自开定时器。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local DefenseCatalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')

local Monitor = {}

local LOOP_ELECTRIC = 'Env_CorridorElectric'
local LOOP_GYM = 'Env_GymEcho'
local LOOP_WIND = 'Env_OutdoorWind'

local states = setmetatable({}, {__mode = 'k'})
local classCache = {}

-- 判断引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 加载并缓存蓝图类，用于枚举场上的黑板、普通僵尸与变异巨怪。
local function cachedClass(path)
    local cached = classCache[path]
    if cached ~= nil then return cached or nil end
    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(path)
    local cls = UE.LoadClass(fullPath)
    classCache[path] = valid(cls) and cls or false
    return classCache[path] or nil
end

-- 计算两点的三维距离平方。
local function distSq(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return dx * dx + dy * dy + dz * dz
end

-- 计算水平二维距离。
local function horizDist(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

-- 判断坐标是否位于操场安全包围盒内（用于驱动操场户外夜风 S_Wind）。
local function isInsidePlayground(pos)
    local bossSpec = DefenseCatalog.BossEncounters and DefenseCatalog.BossEncounters.DefenseMainTest
    local bounds = bossSpec and bossSpec.Playground and bossSpec.Playground.Bounds
    if not bounds or not pos then return false end
    return pos.X >= bounds.MinX and pos.X <= bounds.MaxX
        and pos.Y >= bounds.MinY and pos.Y <= bounds.MaxY
        and pos.Z >= bounds.MinZ and pos.Z <= bounds.MaxZ
end

-- 读取本地玩家当前的存活状态与生命值。
local function readPawnHealth(pawn)
    if not valid(pawn) then return false, 0 end
    local alive = UGCGenericCharacterSystem.IsAlive(pawn)
    local hp = UGCAttributeSystem.GetGameAttributeValue(pawn, 'Health')
    if type(hp) ~= 'number' then hp = alive and 100 or 0 end
    return alive and hp > 0, hp
end

-- 同步环境循环音：走廊日光灯电流、体育馆空馆回声、户外/操场校园夜风。
local function updateEnvironmentLoops(pc, state, pawn)
    local gs = UGCGameSystem.GetGameState()
    -- 校门结局启动后由天亮底噪（S_Day）与 MEnd 接管氛围，立即关闭全部旧阶段环境循环音。
    local endingActive = valid(gs) and gs.EndingState and gs.EndingState.Phase ~= nil and gs.EndingState.Phase ~= 'Idle'
    if endingActive then
        state.electricOn = false
        Sfx.StopLoop(pc, LOOP_ELECTRIC)
        Sfx.StopLoop(pc, LOOP_GYM)
        Sfx.StopLoop(pc, LOOP_WIND)
        return
    end
    local gymActive = valid(gs) and gs.GymExplorationState == 1
    local classChase = valid(gs) and gs.Class2GymProgress and gs.Class2GymProgress.Phase == 'Chasing'
    local roofChase = valid(gs) and gs.GymChaseProgress and gs.GymChaseProgress.Phase == 'Active'
    local inPlayground = valid(pawn) and isInsidePlayground(pawn:K2_GetActorLocation())

    -- 教室搜查完成或进入追击/体育馆后，强制关闭走廊日光灯电流残留。
    if state.electricOn and valid(gs) and (gs.ClassAirWallsRemoved or gymActive or classChase) then
        state.electricOn = false
        Sfx.StopLoop(pc, LOOP_ELECTRIC)
    end

    if gymActive then
        Sfx.StartLoop(pc, LOOP_GYM, 'S_Gym', {AttachActor = 'LocalPawn'})
    else
        Sfx.StopLoop(pc, LOOP_GYM)
    end

    -- 户外追击、屋顶追逐或操场区域播放校园夜风，进入体育馆室内时停止。
    local windActive = (not gymActive) and (classChase or roofChase or inPlayground)
    if windActive then
        Sfx.StartLoop(pc, LOOP_WIND, 'S_Wind', {AttachActor = 'LocalPawn'})
    else
        Sfx.StopLoop(pc, LOOP_WIND)
    end
end

-- 监测本地玩家冲刺喘气（S_Breath）、高空下落（S_Fall）、受伤（S_Hurt）与倒地（S_Down）。
local function updatePlayerStateEdges(pc, state, pawn, dt)
    if pawn ~= state.watchedPawn then
        state.watchedPawn = pawn
        state.sprintSeconds = 0
        state.fallingSeconds = 0
        if state.fallSoundId then
            Sfx.StopSound(state.fallSoundId)
            state.fallSoundId = nil
        end
        local alive, hp = readPawnHealth(pawn)
        state.lastAlive = alive
        state.lastHealth = hp
        return
    end
    if not valid(pawn) then return end

    local cfg = Config.Monitor
    local alive, hp = readPawnHealth(pawn)
    if state.lastAlive and not alive then
        if state.fallSoundId then
            Sfx.StopSound(state.fallSoundId)
            state.fallSoundId = nil
        end
        Sfx.PlayLocal(pc, 'S_Down')
    elseif alive and state.lastAlive and state.lastHealth and (state.lastHealth - hp) >= 1 then
        Sfx.PlayLocal(pc, 'S_Hurt')
    end
    state.lastAlive = alive
    state.lastHealth = hp
    if not alive then
        state.sprintSeconds = 0
        state.fallingSeconds = 0
        return
    end

    local vel = pawn:GetVelocity()
    local move = pawn.CharacterMovement
    local isFalling = valid(move) and move:IsFalling()

    -- 高处下落风声：持续下落达阈值且下坠速度足够时起播，落地或入水立即停。
    if isFalling then
        state.fallingSeconds = (state.fallingSeconds or 0) + dt
        if not state.fallSoundId and state.fallingSeconds >= cfg.FallMinSeconds
            and vel and (vel.Z or 0) <= -cfg.FallMinDownSpeed then
            local sid = Sfx.PlayLocal(pc, 'S_Fall')
            if sid ~= 0 then state.fallSoundId = sid end
        end
    else
        state.fallingSeconds = 0
        if state.fallSoundId then
            Sfx.StopSound(state.fallSoundId)
            state.fallSoundId = nil
        end
    end

    -- 急促喘气：持续高速奔跑满阈值后降速停步触发，遇配音对白自动避让。
    local speed2D = vel and math.sqrt((vel.X or 0) ^ 2 + (vel.Y or 0) ^ 2) or 0
    if not isFalling and speed2D >= cfg.SprintSpeedThreshold then
        state.sprintSeconds = (state.sprintSeconds or 0) + dt
    elseif speed2D <= cfg.BreathStopSpeedThreshold then
        if (state.sprintSeconds or 0) >= cfg.SprintMinSeconds then
            state.sprintSeconds = 0
            if not VoiceOver.IsPlayingLocal(pc) then
                Sfx.PlayLocal(pc, 'S_Breath')
            end
        else
            state.sprintSeconds = 0
        end
    end
end

-- 本局首次近距离注视教室黑板时，在黑板位置定位播放一次粉笔划过声（S_Chalk）。
local function updateBlackboardGaze(pc, state, pawn)
    if state.chalkPlayed or not valid(pawn) or not valid(pc.PlayerCameraManager) then return end
    local cls = cachedClass(Config.Monitor.BlackboardClassPath)
    if not cls then return end
    local camLoc = pc.PlayerCameraManager:GetCameraLocation()
    local camRot = pc.PlayerCameraManager:GetCameraRotation()
    local forward = KismetMathLibrary.GetForwardVector(camRot)
    if not camLoc or not forward then return end
    local maxDistSq = Config.Monitor.BlackboardViewDistance ^ 2
    local minDot = Config.Monitor.BlackboardViewDot
    for _, board in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, cls) or {}) do
        if valid(board) then
            local loc = board:K2_GetActorLocation()
            local d2 = distSq(camLoc, loc)
            if d2 <= maxDistSq and d2 > 1 then
                local inv = 1 / math.sqrt(d2)
                local dot = ((loc.X - camLoc.X) * forward.X + (loc.Y - camLoc.Y) * forward.Y + (loc.Z - camLoc.Z) * forward.Z) * inv
                if dot >= minDot then
                    state.chalkPlayed = true
                    Sfx.PlayAtLocation(pc, 'S_Chalk', loc)
                    return
                end
            end
        end
    end
end

-- 采样附近存活普通僵尸，以同区并发上限 2 统一播放低吼（S_Mob）与拖步（S_MobStep）。
local function updateZombieAmbience(pc, state, pawn, now)
    local cfg = Config.Monitor
    if now < (state.nextZombieSampleAt or 0) then return end
    state.nextZombieSampleAt = now + cfg.ZombieSampleInterval
    if not valid(pawn) then return end
    local cls = cachedClass(cfg.ZombieClassPath)
    if not cls then return end

    local playerLoc = pawn:K2_GetActorLocation()
    local maxDistSq = cfg.ZombieHearDistance ^ 2
    local nearby = {}
    for _, zombie in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, cls) or {}) do
        if valid(zombie) and UGCGenericCharacterSystem.IsAlive(zombie) then
            local loc = zombie:K2_GetActorLocation()
            local d2 = distSq(playerLoc, loc)
            if d2 <= maxDistSq then
                nearby[#nearby + 1] = {actor = zombie, loc = loc, d2 = d2}
            end
        end
    end
    if #nearby == 0 then
        state.zombieTracks = {}
        return
    end
    table.sort(nearby, function(a, b) return a.d2 < b.d2 end)

    -- 定期挑选附近 1 只僵尸低吼（S_Mob 内置 MaxConcurrent = 2）。
    if now >= (state.nextGroanAt or 0) then
        local span = cfg.ZombieGroanMaxInterval - cfg.ZombieGroanMinInterval
        state.nextGroanAt = now + cfg.ZombieGroanMinInterval + math.random() * math.max(0.1, span)
        local pickCount = math.min(#nearby, 4)
        local chosen = nearby[math.random(1, pickCount)]
        if chosen then
            Sfx.PlayAtLocation(pc, 'S_Mob', chosen.loc)
        end
    end

    -- 跟踪最近若干只僵尸的地面移动步距，触发拖步声（S_MobStep 内置 MaxConcurrent = 2 与 Cooldown）。
    local tracks = state.zombieTracks or {}
    local seen = {}
    local limit = math.min(#nearby, cfg.ZombieMaxTrackedWalkers)
    for i = 1, limit do
        local item = nearby[i]
        local actor = item.actor
        seen[actor] = true
        local track = tracks[actor]
        if not track then
            tracks[actor] = {pos = item.loc, dist = 0}
        else
            local moved = horizDist(track.pos, item.loc)
            track.pos = item.loc
            if moved > 3 and moved < 350 then
                track.dist = track.dist + moved
                if track.dist >= cfg.ZombieStepStride then
                    track.dist = track.dist % cfg.ZombieStepStride
                    Sfx.PlayAtLocation(pc, 'S_MobStep', item.loc)
                end
            end
        end
    end
    for actor in pairs(tracks) do
        if not seen[actor] then tracks[actor] = nil end
    end
    state.zombieTracks = tracks
end

-- 采样二阶段变异班主任的水平位移，按步距在脚底定位播放沉重脚步（S_Giant）。
local function updateMutatedBossFootsteps(pc, state)
    local cfg = Config.Monitor
    local cls = cachedClass(cfg.MutatedBossClassPath)
    if not cls then return end
    local tracks = state.bossTracks or {}
    local seen = {}
    for _, boss in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, cls) or {}) do
        if valid(boss) and UGCGenericCharacterSystem.IsAlive(boss) then
            seen[boss] = true
            local pos = boss:K2_GetActorLocation()
            local track = tracks[boss]
            if not track then
                tracks[boss] = {pos = pos, dist = cfg.GiantStepStride * 0.5}
            else
                local moved = horizDist(track.pos, pos)
                track.pos = pos
                local move = boss.CharacterMovement
                local onGround = (not valid(move)) or move:IsMovingOnGround()
                if onGround and moved >= cfg.GiantMinMove and moved < 400 then
                    track.dist = track.dist + moved
                    if track.dist >= cfg.GiantStepStride then
                        track.dist = track.dist % cfg.GiantStepStride
                        local halfH = valid(boss.CapsuleComponent) and boss.CapsuleComponent:GetScaledCapsuleHalfHeight() or 120
                        Sfx.PlayAtLocation(pc, 'S_Giant', {X = pos.X, Y = pos.Y, Z = pos.Z - halfH})
                    end
                elseif moved < cfg.GiantMinMove then
                    track.dist = cfg.GiantStepStride * 0.5
                end
            end
        end
    end
    for boss in pairs(tracks) do
        if not seen[boss] then tracks[boss] = nil end
    end
    state.bossTracks = tracks
end

-- 主轮询入口：在错误时记录日志并安全退出本次采样，防止异常阻断后续节拍。
local function tick(pc, state)
    if not valid(pc) or states[pc] ~= state then return end
    local now = GameplayStatics.GetRealTimeSeconds(pc)
    local dt = state.lastTickAt and math.max(0, math.min(0.5, now - state.lastTickAt)) or Config.Monitor.TickSeconds
    state.lastTickAt = now
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    updateEnvironmentLoops(pc, state, pawn)
    updatePlayerStateEdges(pc, state, pawn, dt)
    updateBlackboardGaze(pc, state, pawn)
    updateZombieAmbience(pc, state, pawn, now)
    updateMutatedBossFootsteps(pc, state)
end

-- 在本地控制器入场时启动客户端音效监测器。专用服务器与非本地控制器直接忽略。
function Monitor.Begin(pc)
    if not valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController()
        or KismetSystemLibrary.IsDedicatedServer(pc) then
        return
    end
    if states[pc] then Monitor.End(pc) end
    local state = {
        electricOn = false,
        chalkPlayed = false,
        watchedPawn = nil,
        lastAlive = false,
        lastHealth = 0,
        sprintSeconds = 0,
        fallingSeconds = 0,
        fallSoundId = nil,
        nextZombieSampleAt = 0,
        nextGroanAt = 0,
        zombieTracks = {},
        bossTracks = {},
        lastTickAt = GameplayStatics.GetRealTimeSeconds(pc),
        timer = nil,
    }
    states[pc] = state
    state.timer = UGCTimerUtility.CreateLuaTimer(Config.Monitor.TickSeconds, function()
        local ok, err = xpcall(function() tick(pc, state) end, debug.traceback)
        if not ok then
            ugcprint('[SFX] ERROR: monitor tick failed: ' .. tostring(err))
        end
    end, true, 'EscapeX.SFX.Monitor')
end

-- 开场启动走廊日光灯电流底噪（S_Electric）。
function Monitor.StartCorridorElectric(pc)
    local state = pc and states[pc]
    if not state then return end
    state.electricOn = true
    Sfx.StartLoop(pc, LOOP_ELECTRIC, 'S_Electric', {AttachActor = 'LocalPawn'})
end

-- 班主任出现时立即掐断走廊日光灯电流底噪（S_Electric）。
function Monitor.StopCorridorElectric(pc)
    local state = pc and states[pc]
    if state then state.electricOn = false end
    Sfx.StopLoop(pc, LOOP_ELECTRIC)
end

-- 触水瞬间立即停止正在播放的高处下落风声（S_Fall）。
function Monitor.NotifyWaterSplash(pc)
    local state = pc and states[pc]
    if not state then return end
    state.fallingSeconds = 0
    if state.fallSoundId then
        Sfx.StopSound(state.fallSoundId)
        state.fallSoundId = nil
    end
end

-- 在控制器离场时停止监测定时器、下落句柄及全部环境循环。
function Monitor.End(pc)
    local state = pc and states[pc]
    if not state then return end
    states[pc] = nil
    if state.timer then
        UGCTimerUtility.RemoveLuaTimer(state.timer)
        state.timer = nil
    end
    if state.fallSoundId then
        Sfx.StopSound(state.fallSoundId)
        state.fallSoundId = nil
    end
    Sfx.StopLoop(pc, LOOP_ELECTRIC)
    Sfx.StopLoop(pc, LOOP_GYM)
    Sfx.StopLoop(pc, LOOP_WIND)
end

return Monitor
