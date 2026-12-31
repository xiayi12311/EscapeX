-- 本文件遵循 EscapeX 项目的授权约定。
-- 负责校门结局的环境演出：服务端夜转昼天气切换、客户端黑雾平滑消散、天空花瓣粒子生成以及双开门对称开启动画。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingConfig')
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')

local Env = {}

-- 客户端本地环境演出的运行态引用，按 PlayerController 弱引用隔离，控制器销毁后可回收。
local localStates = setmetatable({}, {__mode = 'k'})

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的诊断日志。
local function log(message)
    ugcprint('[EndingEnv] ' .. tostring(message))
end

-- 获取或创建指定本地控制器的环境状态表。
local function stateFor(pc)
    local state = localStates[pc]
    if not state then
        state = {
            fogTimer = nil,
            gateTimer = nil,
            petals = {},
            fogInitial = nil,
        }
        localStates[pc] = state
    end
    return state
end

-- 加载配置的白天天气序列。资源缺失时报告路径，并保留当前天气供定位。
local function loadDayWeatherSequence()
    local path = Config.Assets.DayWeatherPath
    local sequence = UE.LoadObject(path)
    if not valid(sequence) then
        log('ERROR: failed to load day weather sequence: ' .. path)
        return nil
    end
    return sequence, path
end

-- 切换单个玩家的天气。先加载晴天，再卸载当前天气，让新序列接管并沿用其混合时长。
local function switchToDayWeather(pc, sequence, blend)
    local previous = UGCWeatherSystem.GetCurrentWeatherSequence(pc)
    if previous == sequence then return end
    UGCWeatherSystem.LoadWeatherSequence(pc, sequence, blend)
    if valid(previous) then
        UGCWeatherSystem.UnloadWeatherSequence(pc, previous)
    end
end

-- 在服务端为指定玩家加载白天天气序列以触发夜转昼过渡；仅服务器生效。
function Env.ApplyDayWeatherForPlayer(pc, blendSeconds)
    if not valid(pc) or not pc:HasAuthority() then return false end
    local seq, path = loadDayWeatherSequence()
    if not seq then return false end
    local blend = tonumber(blendSeconds)
    if blend == nil or blend < 0 then blend = Config.Cutscene.WeatherBlendSeconds or 4.5 end
    switchToDayWeather(pc, seq, blend)
    log(string.format('LoadWeatherSequence player=%s blend=%.2fs path=%s',
        tostring(UGCGameSystem.GetPlayerKeyByPlayerController(pc)), blend, tostring(path)))
    return true
end

-- 在服务端为当前所有在线未退局玩家触发夜转昼天气过渡；返回成功下发的玩家数。
function Env.ApplyDayWeatherAll(worldContext, blendSeconds)
    if not valid(worldContext) or not worldContext:HasAuthority() then return 0 end
    local seq, path = loadDayWeatherSequence()
    if not seq then return 0 end
    local blend = tonumber(blendSeconds)
    if blend == nil or blend < 0 then blend = Config.Cutscene.WeatherBlendSeconds or 4.5 end
    local count = 0
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            switchToDayWeather(pc, seq, blend)
            count = count + 1
        end
    end
    log(string.format('LoadWeatherSequence broadcast count=%d blend=%.2fs path=%s', count, blend, tostring(path)))
    return count
end

-- 在场景中按 Tag 查找双开门校门蓝图实例（BP_SchoolEndingGate）；未找到返回 nil。
function Env.FindSchoolGate(worldContext)
    if not valid(worldContext) then return nil end
    local actors = GameplayStatics.GetAllActorsWithTag(worldContext, Config.World.GateTag, {})
    for _, actor in pairs(actors or {}) do
        if valid(actor) then return actor end
    end
    return nil
end

-- 在场景中查找关卡主黑雾 Actor（HT_Fog）及其 ExponentialHeightFogComponent。
local function findHeightFogComponent(worldContext)
    if not valid(worldContext) then return nil, nil end
    local cls = UE.LoadClass('/Script/Engine.ExponentialHeightFog')
    if not valid(cls) then return nil, nil end
    local targetName = string.lower(Config.World.FogActorName or 'ht_fog')
    local fallbackActor = nil
    for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(worldContext, cls) or {}) do
        if valid(actor) then
            local name = string.lower(UE.GetName(actor) or '')
            if name == targetName then
                return actor, actor.Component
            end
            if not fallbackActor then fallbackActor = actor end
        end
    end
    if valid(fallbackActor) then
        return fallbackActor, fallbackActor.Component
    end
    return nil, nil
end

-- 在客户端按共享时间轴平滑衰减黑雾密度与不透明度直至归零并隐藏。
function Env.StartFogFadeLocal(pc, startsAt, duration)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return false end
    local state = stateFor(pc)
    if state.fogTimer then
        UGCTimerUtility.RemoveLuaTimer(state.fogTimer)
        state.fogTimer = nil
    end

    local fogActor, fogComp = findHeightFogComponent(pc)
    if not valid(fogComp) then
        log('WARN: ExponentialHeightFog component not found for fog fade')
        return false
    end

    if not state.fogInitial then
        state.fogInitial = {
            actor = fogActor,
            comp = fogComp,
            density = tonumber(fogComp.FogDensity) or 0.08,
            opacity = tonumber(fogComp.FogMaxOpacity) or 0.9,
        }
    end
    local initDensity = state.fogInitial.density
    local initOpacity = state.fogInitial.opacity
    local span = math.max(0.1, tonumber(duration) or Config.Cutscene.FogFadeDurationSeconds or 4.5)

    local function applyStep()
        if not valid(pc) or not valid(fogComp) then
            if state.fogTimer then
                UGCTimerUtility.RemoveLuaTimer(state.fogTimer)
                state.fogTimer = nil
            end
            return
        end
        local now = Clock.ApproxServerNow(pc) or 0
        local t = math.min(1, math.max(0, (now - startsAt) / span))
        local remain = 1 - (t * t * (3 - 2 * t))
        fogComp:SetFogDensity(initDensity * remain)
        fogComp:SetFogMaxOpacity(initOpacity * remain)
        if t >= 1 then
            fogComp:SetVisibility(false, true)
            if state.fogTimer then
                UGCTimerUtility.RemoveLuaTimer(state.fogTimer)
                state.fogTimer = nil
            end
            log('HT_Fog faded to 0 and hidden')
        end
    end

    applyStep()
    if (Clock.ApproxServerNow(pc) or 0) < startsAt + span then
        state.fogTimer = UGCTimerUtility.CreateLuaTimer(0.05, applyStep, true, 'EscapeX.EndingFogFade')
    end
    return true
end

-- 在客户端天空及校门上方生成循环飘落的花瓣粒子，合照阶段保留，离局时统一销毁。
function Env.SpawnPetalsLocal(pc)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return 0 end
    local state = stateFor(pc)
    if #state.petals > 0 then
        return #state.petals
    end
    local template = UE.LoadObject(Config.Assets.PetalParticlePath)
    if not valid(template) then
        log('ERROR: cannot load petal particle template ' .. tostring(Config.Assets.PetalParticlePath))
        return 0
    end
    local spawned = 0
    for _, spec in ipairs(Config.Petals or {}) do
        local loc = spec.Location
        local scl = spec.Scale or {X = 2.5, Y = 2.5, Z = 2.5}
        local comp = GameplayStatics.SpawnEmitterAtLocation(
            pc, template,
            {X = loc.X, Y = loc.Y, Z = loc.Z},
            {Pitch = 0, Yaw = 0, Roll = 0},
            {X = scl.X, Y = scl.Y, Z = scl.Z},
            false
        )
        if valid(comp) then
            state.petals[#state.petals + 1] = comp
            spawned = spawned + 1
        end
    end
    log('Spawned petal emitters count=' .. tostring(spawned))
    return spawned
end

-- 在客户端按共享时间轴逐帧平滑驱动双开门对称向外平开。
function Env.StartGateOpenLocal(pc, startsAt, duration)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return false end
    local state = stateFor(pc)
    -- 标记只作用于本地结局镜头；保留关卡碰撞，离开结局时恢复此前可见的物体。
    if not state.hiddenBackdrop then
        state.hiddenBackdrop = {}
        local actors = GameplayStatics.GetAllActorsWithTag(pc, Config.World.BackdropHideTag, {})
        for _, actor in pairs(actors or {}) do
            if valid(actor) and (actor.bHidden == false or actor.bHidden == 0) then
                actor:SetActorHiddenInGame(true)
                state.hiddenBackdrop[#state.hiddenBackdrop + 1] = actor
            end
        end
        log('Hidden backdrop actors count=' .. tostring(#state.hiddenBackdrop))
    end
    if state.gateTimer then
        UGCTimerUtility.RemoveLuaTimer(state.gateTimer)
        state.gateTimer = nil
    end

    local gate = Env.FindSchoolGate(pc)
    if not valid(gate) or not gate.SetGateOpenProgress then
        log('ERROR: BP_SchoolEndingGate not found on client')
        return false
    end

    local span = math.max(0.1, tonumber(duration) or tonumber(gate.OpenDuration) or Config.Cutscene.GateOpenDurationSeconds or 3.0)

    local function applyStep()
        if not valid(pc) or not valid(gate) then
            if state.gateTimer then
                UGCTimerUtility.RemoveLuaTimer(state.gateTimer)
                state.gateTimer = nil
            end
            return
        end
        local now = Clock.ApproxServerNow(pc) or 0
        local t = math.min(1, math.max(0, (now - startsAt) / span))
        gate:SetGateOpenProgress(t, true)
        if t >= 1 then
            if state.gateTimer then
                UGCTimerUtility.RemoveLuaTimer(state.gateTimer)
                state.gateTimer = nil
            end
            log('Double-door school gate fully opened on client')
        end
    end

    applyStep()
    if (Clock.ApproxServerNow(pc) or 0) < startsAt + span then
        state.gateTimer = UGCTimerUtility.CreateLuaTimer(0.03, applyStep, true, 'EscapeX.EndingGateOpen')
    end
    return true
end

-- 在服务端直接设置双开门开启进度，保证服务端门扇碰撞与旋转与客户端最终状态一致。
function Env.SetGateOpenServer(worldContext, progress)
    if not valid(worldContext) or not worldContext:HasAuthority() then return false end
    local gate = Env.FindSchoolGate(worldContext)
    if not valid(gate) or not gate.SetGateOpenProgress then
        log('ERROR: BP_SchoolEndingGate not found on server')
        return false
    end
    gate:SetGateOpenProgress(progress, true)
    return true
end

-- 释放客户端本地环境演出的全部定时器与花瓣粒子实例；控制器退出关卡时调用。
function Env.CleanupLocal(pc)
    local state = localStates[pc]
    if not state then return end
    localStates[pc] = nil
    if state.fogTimer then
        UGCTimerUtility.RemoveLuaTimer(state.fogTimer)
        state.fogTimer = nil
    end
    if state.gateTimer then
        UGCTimerUtility.RemoveLuaTimer(state.gateTimer)
        state.gateTimer = nil
    end
    for _, actor in ipairs(state.hiddenBackdrop or {}) do
        if valid(actor) then actor:SetActorHiddenInGame(false) end
    end
    for _, comp in ipairs(state.petals or {}) do
        if valid(comp) then
            if comp.DeactivateSystem then comp:DeactivateSystem() end
            if comp.K2_DestroyComponent then comp:K2_DestroyComponent(comp) end
        end
    end
    state.petals = {}
end

return Env
