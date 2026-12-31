local Session = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseSession')
local WorldPoints = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWorldPoints')
local Engine = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEngineAdapter')
local PlaygroundGate = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefensePlaygroundGate')
local GroundRoute = UGCGameSystem.UGCRequire('Script.Gameplay.Route.GroundRouteService')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local BossConfig = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.BossDualPhaseConfig')
local BossSummon = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBossSummon')
local Service = {}
Service.__index = Service
local active = setmetatable({}, {__mode = 'k'})
local encounterOwners = setmetatable({}, {__mode = 'k'})

local function publishBoardSlots(window, clear)
    local actor = window.Actor
    if not KismetSystemLibrary.IsValid(actor) then return end
    local entries = {}
    if not clear then
        for index, slot in ipairs(window.VisualSlots) do
            local fraction = window.Boards[index] / window.Config.BoardDurability
            entries[index] = slot .. ':' .. fraction .. ':' .. (window.InstalledSlots[slot] and '1' or '0')
        end
    end
    local slots = table.concat(entries, ',')
    if actor.DefenseBoardSlots ~= slots then actor:SetDefenseBoardSlots(slots) end
end

local function playBoardDamage(actor, hit)
    if KismetSystemLibrary.IsValid(actor) then
        UnrealNetwork.CallUnrealRPC_Multicast(actor, 'Multicast_PlayDefenseBoardDamage', hit.Slot, hit.Destroyed > 0)
    end
end

-- 同步所有窗点的补板交互可用状态；出口窗开放后通过 blockedWindowName 禁止再次封上出口。
local function publishBoardInteraction(barricade, enabled, blockedWindowName)
    if not barricade then return end
    for _, window in ipairs(barricade.List) do
        local actor = window.Actor
        if KismetSystemLibrary.IsValid(actor) then
            local isExitBlocked = blockedWindowName ~= nil
                and KismetSystemLibrary.GetObjectName(actor) == blockedWindowName
            local installer = enabled and not isExitBlocked and window.Installer or nil
            local available = enabled and not isExitBlocked and actor.Enabled == true and installer == nil
                and #window.Climbers == 0 and window.CrossingCount == 0
                and #window.Boards < window.Config.BoardsPerWindow
            local old = actor.DefenseBoardInteractionState
            if not old or old.Available ~= available or old.Installer ~= installer then
                actor.DefenseBoardInteractionState = {Available = available, Installer = installer}
            end
        end
    end
end

local function stopWindowCombat(run)
    if not run.Barricade or run.WindowCombatStopped then return end
    run.WindowCombatStopped = true
    run.Barricade.Assault:InterruptAll()
    for _, window in ipairs(run.Barricade.List) do window.Climbers, window.CrossingCount = {}, 0 end
    for _, actor in pairs(run.Actors) do
        Engine.StopVault(actor, false)
        Engine.StopBoardAttack(actor, true)
    end
    publishBoardInteraction(run.Barricade, true)
end

-- 只切换学校正式防守的大门，不影响测试场次或其他空气墙。
local function setDefenseGate(service, encounterId, closed)
    local gate = service.Catalog.DefenseGate
    if not gate or gate.Encounter ~= encounterId then return end
    local state = UGCGameSystem.GetGameState()
    if not KismetSystemLibrary.IsValid(state) then
        ugcprint('[ZombieDefense] Defense gate GameState unavailable: ' .. encounterId)
        return
    end
    state:SetDefenseGateClosed(closed)
end

-- 控制操场 Boss 入口空气墙的开关；Boss 刷新后保持封锁，仅 GM 重置时恢复通行。
local function setPlaygroundBossGate(service, encounterId, closed)
    local gate = service.Catalog.PlaygroundBossGate
    if not gate or gate.Encounter ~= encounterId then return end
    local state = UGCGameSystem.GetGameState()
    if not KismetSystemLibrary.IsValid(state) then
        ugcprint('[ZombieDefense] Playground boss gate GameState unavailable: ' .. encounterId)
        return
    end
    state:SetPlaygroundBossGateClosed(closed)
end

-- 控制守点北侧出口窗空气墙；守点启动时封锁，守点成功或 GM 重置时解除。
local function setDefenseExitGate(service, encounterId, closed)
    local gate = service.Catalog.DefenseExitGate
    if not gate or gate.Encounter ~= encounterId then return end
    local state = UGCGameSystem.GetGameState()
    if not KismetSystemLibrary.IsValid(state) then
        ugcprint('[ZombieDefense] Defense exit gate GameState unavailable: ' .. encounterId)
        return
    end
    state:SetDefenseExitGateClosed(closed)
end

-- 守点完成后自动拆除出口窗上的残留木板，同时释放其 VaultBlocker 碰撞，确保玩家顺利前往操场。
local function clearExitWindowBoards(service, encounterId, run)
    local gate = service.Catalog.DefenseExitGate
    if not gate or gate.Encounter ~= encounterId or not gate.WindowName or not run.Barricade then return end
    for _, window in ipairs(run.Barricade.List) do
        if KismetSystemLibrary.IsValid(window.Actor)
            and KismetSystemLibrary.GetObjectName(window.Actor) == gate.WindowName then
            run.Barricade:ClearWindow(window.PointId)
            publishBoardSlots(window, true)
        end
    end
end

-- 开放守点北侧出口并切入操场集结引导：在最后一波充能 100% 时立即调用，幂等防重复触发。
local function openPlaygroundExit(service, encounterId, run, queueVoice)
    if run.ExitOpened then return end
    run.ExitOpened = true
    clearExitWindowBoards(service, encounterId, run)
    setDefenseExitGate(service, encounterId, false)
    if not run.ExitOpenVOPlayed then
        run.ExitOpenVOPlayed = true
        -- 出口开放时全队播报反击台词；若与充能完成语音同帧触发则排队播放避免覆盖。
        VoiceOver.PlayAll(service.Context, 'VO039', queueVoice and {Queue = true} or nil)
    end
    if run.BossPlan and run.PlaygroundSpec and not run.BossState then
        run.BossState = 'WaitingPlayground'
        run.PlaygroundProgress = {InsideCount = 0, TotalCount = 0}
        GroundRoute.RefreshAll(service.Context, true)
    end
end

-- 判断给定遭遇是否已经进入终态（成功或失败），用于阻止结束后继续补板。
local function isEncounterEnded(run)
    if not run then return false end
    local state = run.Session:Snapshot().State
    return state == 'Succeeded' or state == 'Failed'
end

-- One explicit lifecycle per context/encounter; no automatic BeginPlay or timer.
function Service.New(context, catalog)
    Engine.ValidateContext(context)
    assert(type(catalog) == 'table', 'INVALID_CATALOG')
    if active[context] then return nil, 'CONTEXT_ALREADY_REGISTERED' end
    local registry, errors = WorldPoints.Collect(context, catalog)
    if not registry then return nil, errors end
    local self = setmetatable({Context = context, Catalog = catalog, Registry = registry,
        Barricades = {}, Runs = {}, UsedInstances = {}, Closed = false}, Service)
    active[context] = self
    return self
end

function Service:_check()
    assert(not self.Closed, 'SERVICE_CLOSED')
    Engine.ValidateContext(self.Context)
end

local function prepareBoss(context, config)
    if not config or UGCGameSystem.GetCurrentLevel(context, true) ~= config.Level then return end
    local points = UGCActorComponentUtility.GetAllActorsWithTag(context, config.SpawnTag)
    if type(points) ~= 'table' or #points ~= 1 or not KismetSystemLibrary.IsValid(points[1]) then
        return nil, 'BOSS_SPAWN_POINT_INVALID'
    end
    local phase2Path = (BossConfig.Phase2 and BossConfig.Phase2.ClassPath) or config.ClassPath
    local phase2Class = UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(phase2Path))
    if not phase2Class then return nil, 'BOSS_CLASS_UNAVAILABLE' end
    local phase1Path = BossConfig.Phase1 and BossConfig.Phase1.ClassPath
    local phase1Class = phase1Path and UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(phase1Path)) or nil
    if not phase1Class then
        ugcprint('[ZombieDefense] ERROR: Phase 1 boss class unavailable: ' .. tostring(phase1Path))
        return nil, 'BOSS_PHASE1_CLASS_UNAVAILABLE'
    end
    local summonPath = BossConfig.Phase2 and BossConfig.Phase2.PoisonRainSummon and BossConfig.Phase2.PoisonRainSummon.EnemyClassPath
    local summonClass = summonPath and UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(summonPath)) or nil
    local playgroundSpec, gateError = PlaygroundGate.ResolveFromWorld(context, config)
    if gateError then return nil, gateError end
    return {
        Point = points[1],
        Class = phase2Class,
        Phase1Class = phase1Class,
        Phase2Class = phase2Class,
        SummonClass = summonClass,
        PlaygroundSpec = playgroundSpec,
    }
end

-- 向启动点同步 Boss 阶段状态与重要提示事件，确保所有客户端 HUD 与阶段文本一致。
local function publishBossHUDState(run, statusText, eventName, bossState)
    if not KismetSystemLibrary.IsValid(run.StartPoint) then return end
    local point = run.StartPoint
    point.DefenseStatusText = statusText
    point:SetDefenseHUDState({
        Phase = 'Succeeded',
        RunId = run.Session.InstanceId,
        CountText = statusText,
        Percent = 1,
        Event = eventName,
        BossState = bossState,
    })
end

-- 取消正在等待的转阶段与一阶段退场定时器，避免 GM 重置或关卡卸载后残留尸体或误刷二阶段 Boss。
local function cancelBossTransition(run)
    if run.BossTransitionTimer then
        UGCTimerUtility.RemoveLuaTimer(run.BossTransitionTimer)
        run.BossTransitionTimer = nil
    end
    if run.Phase1DespawnTimer then
        UGCTimerUtility.RemoveLuaTimer(run.Phase1DespawnTimer)
        run.Phase1DespawnTimer = nil
    end
    if KismetSystemLibrary.IsValid(run.PendingDespawnBoss) then
        run.PendingDespawnBoss:K2_DestroyActor()
    end
    run.PendingDespawnBoss = nil
end

-- 统一销毁二阶段腐蚀毒雨召唤的所有存活小怪，并停止召唤怪锁敌刷新定时器。
local function clearBossSummons(run)
    BossSummon.Clear(run)
end

-- 计算一阶段死亡后用于生成二阶段大高个的安全落脚点，优先原地投影到导航网格，失败回落出生点。
local function resolvePhase2SpawnTransform(context, run, defeated)
    local fallbackPoint = run.BossPlan and run.BossPlan.Point
    local fallbackLoc = KismetSystemLibrary.IsValid(fallbackPoint) and fallbackPoint:K2_GetActorLocation() or nil
    local fallbackRot = KismetSystemLibrary.IsValid(fallbackPoint) and fallbackPoint:K2_GetActorRotation() or {Pitch = 0, Yaw = 0, Roll = 0}
    if not KismetSystemLibrary.IsValid(defeated) then
        return fallbackLoc, fallbackRot
    end
    local pos = defeated:K2_GetActorLocation()
    local rot = defeated:K2_GetActorRotation() or fallbackRot
    if pos then
        local onNav, projected = UGCNavigationSystem.ProjectPointToNavigation(context, pos, {X = 250, Y = 250, Z = 400})
        if onNav and projected then
            return {X = projected.X, Y = projected.Y, Z = projected.Z + 120}, rot
        end
    end
    return fallbackLoc, fallbackRot
end

-- 生成二阶段「变异班主任」，设置 3 倍基准血量与 45% 移速，并在击败时清理召唤小怪。
local function spawnPhase2Boss(service, run, spawnLocation, spawnRotation)
    if service.Closed or run.BossState ~= 'Transitioning' then return end
    local context = service.Context
    if not KismetSystemLibrary.IsValid(context) then return end
    run.BossState = 'SpawningPhase2'
    run.BossSummons = run.BossSummons or {}
    local actor, reason = Engine.SpawnBoss(context, run.BossPlan, function(defeated)
        if run.Boss ~= defeated or run.BossState ~= 'Phase2Active' then return end
        run.Boss = nil
        run.BossState = 'Defeated'
        clearBossSummons(run)
        publishBossHUDState(run, '变异班主任已击败', 'BossDefeated', 'Defeated')
        Sfx.PlayAll(context, 'S_Vanish')
        -- 班主任彻底击败后立刻切入全员校门结局流程（LS → 校门合照 → 通关结算）。
        UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingService').Trigger(context, 'BossDefeated')
    end, {
        Class = run.BossPlan.Phase2Class,
        Location = spawnLocation,
        Rotation = spawnRotation,
        HealthMax = BossConfig.HealthForPhase('Phase2', run.PlayerCount),
        MaxSpeed = BossConfig.SpeedForPhase('Phase2'),
    })
    if not actor then
        run.BossState = 'SpawnFailed'
        run.Error = reason
        ugcprint('[ZombieDefense] ERROR: failed to spawn Phase 2 boss: ' .. tostring(reason))
        return
    end
    run.Boss = actor
    run.BossPhase = 2
    run.BossState = 'Phase2Active'
    publishBossHUDState(run, '变异班主任已出现', 'BossAppeared', 'Phase2Active')
    -- 异变完成：定位播巨怪咆哮（S_Roar），并全队播报二阶段登场台词 VO043。
    if spawnLocation then Sfx.PlayAtLocationAll(context, 'S_Roar', spawnLocation) end
    VoiceOver.PlayAll(context, 'VO043')
end

-- 启动最终 Boss 双阶段流程：全员进操场后先刷一阶段「西服班主任」，清空血量后再转二阶段。
local function spawnBoss(service, run)
    if not run.BossPlan or (run.BossState and run.BossState ~= 'WaitingPlayground') then return end
    local context = service.Context
    run.BossState = 'SpawningPhase1'
    local actor, reason = Engine.SpawnBoss(context, run.BossPlan, function(defeated)
        if run.Boss ~= defeated or run.BossState ~= 'Phase1Active' then return end
        local p2Loc, p2Rot = resolvePhase2SpawnTransform(context, run, defeated)
        run.Boss = nil
        run.BossState = 'Transitioning'
        publishBossHUDState(run, '班主任正在异变…', 'BossTransitioning', 'Transitioning')
        -- 第一条血量清空：全队播异变音效（S_Morph）与 VO042，延迟过渡后生成二阶段大高个。
        Sfx.PlayAll(context, 'S_Morph')
        VoiceOver.PlayAll(context, 'VO042')
        local duration = (BossConfig.Transition and tonumber(BossConfig.Transition.DurationSeconds)) or 2.5
        local despawnDelay = BossConfig.Transition and tonumber(BossConfig.Transition.Phase1DespawnDelaySeconds)
        if despawnDelay == nil then despawnDelay = 0.4 end
        cancelBossTransition(run)
        -- 留出短暂同步窗口让客户端在原地起烟后立即销毁一阶段尸体，避免拖到二阶段出场。
        if despawnDelay <= 0 then
            if KismetSystemLibrary.IsValid(defeated) then defeated:K2_DestroyActor() end
        else
            run.PendingDespawnBoss = defeated
            run.Phase1DespawnTimer = UGCTimerUtility.CreateLuaTimer(despawnDelay, function()
                run.Phase1DespawnTimer = nil
                local pending = run.PendingDespawnBoss
                run.PendingDespawnBoss = nil
                if KismetSystemLibrary.IsValid(pending) then pending:K2_DestroyActor() end
            end, false, 'EscapeX.BossPhase1Despawn')
        end
        run.BossTransitionTimer = UGCTimerUtility.CreateLuaTimer(duration, function()
            run.BossTransitionTimer = nil
            spawnPhase2Boss(service, run, p2Loc, p2Rot)
        end, false, 'EscapeX.BossPhaseTransition')
    end, {
        Class = run.BossPlan.Phase1Class,
        HealthMax = BossConfig.HealthForPhase('Phase1', run.PlayerCount),
        MaxSpeed = BossConfig.SpeedForPhase('Phase1'),
    })
    if not actor then
        run.BossState = 'SpawnFailed'
        run.Error = reason
        ugcprint('[ZombieDefense] ERROR: failed to spawn Phase 1 boss: ' .. tostring(reason))
        return
    end
    -- 启用一阶段 Boss 战斗模式并注入操场安全包围盒（屏蔽教室巡逻/箭头/气泡并启动三技能驱动）。
    local playgroundBounds = run.PlaygroundSpec and run.PlaygroundSpec.Bounds or nil
    actor.BossPlaygroundBounds = playgroundBounds
    if type(actor.EnableBossPhase1Mode) == 'function' then
        actor:EnableBossPhase1Mode(playgroundBounds)
    else
        ugcprint('[ZombieDefense] ERROR: Phase 1 boss missing EnableBossPhase1Mode method')
    end
    run.Boss = actor
    run.BossPhase = 1
    run.BossState = 'Phase1Active'
    -- 紧跟进门语音 VO040，全队播首阶段 Boss 登场音效（S_Boss）并排队播报 VO041。
    Sfx.PlayAll(context, 'S_Boss')
    VoiceOver.PlayAll(context, 'VO041', {Queue = true})
end

function Service:Start(encounterId, instanceId, playerCount, now)
    self:_check()
    if self.Runs[encounterId] then return false, 'ENCOUNTER_ALREADY_STARTED' end
    if self.UsedInstances[instanceId] then return false, 'INSTANCE_ALREADY_USED' end
    local valid, reason = self.Registry:ValidateForStart(encounterId)
    if not valid then return false, reason end
    local start = self.Registry:GetPoints(encounterId, 'Start')[1]
    if encounterOwners[start] then return false, 'ENCOUNTER_ALREADY_OWNED' end
    local mode = self.Catalog.Mode
    if not mode then return false, 'MODE_CONFIG_REMOVED' end
    if mode.Load then
        local config, reason = mode.Load()
        if not config then return false, reason end
        mode = config
    end
    -- Session copies and validates all wave/difficulty numbers before any engine spawn.
    local ok, session = pcall(Session.New, mode, instanceId, playerCount)
    if not ok then
        local reason = tostring(session):gsub('^.-:%d+:%s*', '')
        return false, reason
    end
    local plans, errorCode = Engine.Prepare(self.Context,
        self.Registry:GetPoints(encounterId, 'Spawn'), self.Catalog)
    if not plans then return false, errorCode end
    local barricade, boardError = self:_barricade(encounterId)
    if boardError then return false, boardError end
    local assault, assaultError = self:_buildAssault(barricade, session.Difficulty.BoardDamageMultiplier)
    if assaultError then return false, assaultError end
    local boardAttack
    if barricade then
        boardAttack, assaultError = Engine.PrepareBoardAttack(self.Catalog.BoardAttackSkill)
        if not boardAttack then return false, assaultError end
    end
    local windows = self.Registry:GetPoints(encounterId, "Window")
    local placement = self.Catalog.Enemies.NormalZombie and self.Catalog.Enemies.NormalZombie.Placement
    local vaults, vaultError = Engine.PrepareVaults(windows, placement, self.Catalog.Traversal)
    if not vaults then return false, vaultError end
    local targeting
    local targetConfig = self.Catalog.Targeting and self.Catalog.Targeting[encounterId]
    if targetConfig then
        local targetError
        targeting, targetError = Engine.PrepareTargeting(windows, targetConfig, vaults, self.Catalog.BoardAssault)
        if not targeting then return false, targetError end
        for _, window in ipairs(windows) do
            local pointId = KismetSystemLibrary.GetPathName(window)
            if not vaults[pointId] then return false, 'MISSING_WINDOW_VAULT: ' .. pointId end
            if targeting.WindowStopRadius > vaults[pointId].StartRadius then
                return false, 'WINDOW_STOP_OUTSIDE_VAULT_RADIUS: ' .. pointId
            end
        end
    end
    local bossConfig = self.Catalog.BossEncounters and self.Catalog.BossEncounters[encounterId]
    local bossPlan, bossError = prepareBoss(self.Context, bossConfig)
    if bossError then return false, bossError end
    session:Start(now)
    if barricade then barricade.Assault = assault end
    self.Runs[encounterId] = {Session = session, Plans = plans, Deaths = {}, Actors = {},
        Cursor = 0, Error = nil, StartPoint = start, Deferred = {}, RetryAt = 0,
        PlayerCount = playerCount,
        Barricade = barricade, BoardAttack = boardAttack, Vaults = vaults, Targeting = targeting,
        BossPlan = bossPlan, PlaygroundSpec = bossPlan and bossPlan.PlaygroundSpec or nil}
    publishBoardInteraction(barricade, true)
    encounterOwners[start] = self
    self.UsedInstances[instanceId] = true
    setDefenseGate(self, encounterId, true)
    setDefenseExitGate(self, encounterId, true)
    GroundRoute.RefreshAll(self.Context, true)
    -- 装置启动成功后定位播启动机械音（S_Power）并全队播报充能倒计时提示。
    if KismetSystemLibrary.IsValid(start) then Sfx.PlayAtLocationAll(self.Context, 'S_Power', start:K2_GetActorLocation()) end
    VoiceOver.PlayAll(self.Context, 'VO035')
    return true
end

-- Installed and pending boards belong to the world, so starting waves reuses them.
function Service:_barricade(encounterId)
    if self.Barricades[encounterId] then return self.Barricades[encounterId] end
    local windows = self.Registry:GetPoints(encounterId, 'Window') or {}
    if #windows == 0 then return nil end
    local Barricade = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBarricade')
    local entries = {}
    for _, actor in ipairs(windows) do
        entries[#entries + 1] = {PointId = KismetSystemLibrary.GetPathName(actor), Actor = actor, Config = {
            BoardsPerWindow = actor.BoardsPerWindow, BoardDurability = actor.BoardDurability,
            PreinstalledBoards = actor.PreinstalledBoards,
            InstallSeconds = actor.InstallSeconds, InstallRange = actor.InstallRange, ClimbCapacity = 1,
        }}
    end
    local ok, built = pcall(Barricade.New, entries)
    if not ok then return nil, 'INVALID_BARRICADE_CONFIG' end
    for _, window in ipairs(built.List) do
        publishBoardSlots(window)
    end
    self.Barricades[encounterId] = built
    return built
end

-- 复制本局攻板配置，使板伤倍率只影响当前遭遇的波次怪。
function Service:_buildAssault(barricade, damageMultiplier)
    if not barricade then return nil end
    local Assault = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseZombieAssault')
    local base = self.Catalog.BoardAssault
    if type(base) ~= 'table' then return nil, 'MISSING_BOARD_ASSAULT_CONFIG' end
    local config = {}
    for key, value in pairs(base) do config[key] = value end
    config.EntryLockSeconds = self.Catalog.Traversal.EntryLockSeconds
    config.DamagePerHit = base.DamagePerHit * damageMultiplier
    local assaultConfigs = {}
    for _, window in ipairs(barricade.List) do
        assaultConfigs[window.PointId] = config
    end
    local ok, assault = pcall(Assault.New, assaultConfigs)
    if not ok then return nil, 'INVALID_ASSAULT_CONFIG' end
    return assault
end

function Service:PrepareBoards()
    self:_check()
    for encounterId in pairs(self.Registry.Groups) do
        local _, reason = self:_barricade(encounterId)
        if reason then return false, reason end
    end
    for _, barricade in pairs(self.Barricades) do publishBoardInteraction(barricade, true) end
    return true
end

function Service:_validateBoardInstalls(encounterId)
    local barricade = self.Barricades[encounterId]
    if not barricade or not next(barricade.Installer) then return end
    local changed = false
    for _, window in ipairs(barricade.List) do
        local key = window.Installer
        if key and not Engine.InstallEligible(self.Context, key, window.Actor, window.Config.InstallRange) then
            barricade:ReleasePlayer(key)
            changed = true
        end
    end
    if changed then publishBoardInteraction(barricade, true) end
end

function Service:TickBoardInstalls()
    self:_check()
    for encounterId in pairs(self.Barricades) do self:_validateBoardInstalls(encounterId) end
end

-- 只认引擎死亡事件给出的玩家控制器，按出生请求的波次立即结算个人金币。
local function grantBounty(gm, instigator, amount)
    if amount <= 0 or not KismetSystemLibrary.IsValid(instigator) then return end
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false)) do
        if pc == instigator then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            local shop = UGCGameSystem.UGCRequire('Script.utils.HospitalShopService')
            shop.CreditSchoolFunds(gm, key, amount)
            return
        end
    end
end

-- 绑定出生波次和赏金。死亡事件在清场统计前完成支付，适配器负责实例去重。
function Service:_spawn(run, request)
    run.Cursor = run.Cursor % #run.Plans + 1
    local enemyId = request.InstanceId .. ':' .. request.Token
    local bounty = run.Session.Config.Waves[request.WaveIndex].Bounty
    local actor, reason = Engine.Spawn(self.Context, run.Plans[run.Cursor], function(_, instigator)
        if not self.Closed then
            run.Deaths[#run.Deaths + 1] = {InstanceId = request.InstanceId,
                WaveIndex = request.WaveIndex, EnemyId = enemyId}
            grantBounty(self.Context, instigator, bounty)
        end
    end, run.Session.Difficulty)
    if not actor then
        if reason == 'SPAWN_SPACE_OCCUPIED' then return false, reason end
        run.Session:ReportSpawnFailure(request.InstanceId, request.WaveIndex,
            request.Token, reason)
        return false, reason
    end
    local ok, confirmError = run.Session:ConfirmSpawn(request.InstanceId,
        request.WaveIndex, request.Token, enemyId)
    if not ok then
        Engine.Release(actor)
        run.Error = 'SPAWN_CONFIRM_FAILED: ' .. confirmError
        return false, run.Error
    end
    run.Actors[enemyId] = actor
    return true
end

-- 消费已到结算时间的挥爪。只校验会话和原板仍有效，不检测空间命中。
function Service:_settleBoardSwings(encounterId, run, now, dying)
    local barricade = run.Barricade
    for enemyId, swing in pairs(barricade.Assault.Swings) do
        if swing.Pending and swing.DamageAt and now >= swing.DamageAt then
            swing.Pending = false
            local window = barricade.ById[swing.PointId]
            if not dying[enemyId] and #window.Boards > 0 and window.FrontBoardRevision == swing.BoardRevision
                and Engine.IsBoardAttackActive(run.Actors[enemyId]) then
                self:DamageBoard(encounterId, swing.PointId, barricade.Assault:Config(swing.PointId).DamagePerHit, now)
            end
        end
    end
end

-- 使用可信服务端时间和队伍状态推进；死亡回调只入队，由本帧统一结算。
function Service:Step(encounterId, now, teamFailed, deferVictory)
    self:_check()
    assert(type(teamFailed) == 'boolean', 'INVALID_TEAM_STATE')
    local run = self.Runs[encounterId]
    if not run then return nil, 'ENCOUNTER_NOT_STARTED' end
    self:_validateBoardInstalls(encounterId)
    run.BoardEvents, run.PendingBoardEvents = run.PendingBoardEvents, nil
    local session = run.Session
    local state = session:Snapshot().State
    if state ~= 'Succeeded' and state ~= 'Failed' then
        if not run.Error then
            local valid, reason = self.Registry:ValidateForStart(encounterId)
            if not valid then run.Error = reason end
        end
        -- Adapter faults freeze progression, but never mask authoritative team failure.
        if run.Error and not teamFailed then
            stopWindowCombat(run)
            return self:Snapshot(encounterId), run.Error
        end
    end
    local dying = {}
    for _, death in ipairs(run.Deaths) do dying[death.EnemyId] = true end
    local running = not run.WindowCombatStopped and not teamFailed and state ~= 'Succeeded' and state ~= 'Failed'
    if running and run.Targeting and next(run.Actors) then
        local ok, reason = Engine.UpdateTargeting(run.Targeting, run.Actors, dying, now, run.Barricade, run.Vaults)
        if not ok then
            run.Error = reason
            stopWindowCombat(run)
            return self:Snapshot(encounterId), reason
        end
    end
    if run.Barricade and running then
        -- 让翻窗状态机在同一帧读到最后一块板已拆除。
        self:_settleBoardSwings(encounterId, run, now, dying)
        local contacts, contactError = Engine.CollectBoardContacts(run.Barricade, run.Actors,
            run.Barricade.Assault, dying, run.Targeting, run.Vaults)
        if not contacts then
            run.Error = contactError
            stopWindowCombat(run)
            return self:Snapshot(encounterId), contactError
        end
        run.AssaultEvents = run.Barricade.Assault:Advance(run.Barricade, contacts, now, {
            IsAttacking = function(enemyId)
                return Engine.IsBoardAttackActive(run.Actors[enemyId])
            end,
            Ready = function(pointId, enemyId)
                return Engine.VaultReady(run.Actors[enemyId], run.Vaults[pointId])
            end,
            Start = function(pointId, enemyId, landing)
                return Engine.StartVault(run.Actors[enemyId], run.Vaults[pointId], landing)
            end,
            EntryCleared = function(pointId, enemyId)
                return Engine.VaultEntryCleared(run.Actors[enemyId], run.Vaults[pointId])
            end,
            Status = function(pointId, enemyId, expired)
                if dying[enemyId] then return "Interrupted" end
                return Engine.VaultStatus(run.Actors[enemyId], run.Vaults[pointId], expired)
            end,
            Stop = function(enemyId, landed)
                Engine.StopVault(run.Actors[enemyId], landed)
            end,
        })
        for _, event in ipairs(run.AssaultEvents) do
            if event.Kind == 'BoardSwing' then
                local window = run.Barricade.ById[event.PointId]
                local enemyId, swing = event.EnemyId, event.Swing
                event.Swing = nil
                local ok, reason = Engine.StartBoardAttack(run.Actors[enemyId], window.Actor, run.BoardAttack)
                if ok then
                    swing.DamageAt = now + run.Barricade.Assault:Config(event.PointId).SwingDamageDelay
                    swing.BoardRevision = window.FrontBoardRevision
                else
                    run.Barricade.Assault:CancelSwing(enemyId)
                    event.Kind, event.Reason = 'Rejected', reason
                end
            elseif event.Kind == 'BoardSwingInterrupted' then
                Engine.StopBoardAttack(run.Actors[event.EnemyId], false)
            elseif event.Kind == 'ClimbStarted' then
                local window = run.Barricade.ById[event.PointId]
                if window and KismetSystemLibrary.IsValid(window.Actor) then
                    Sfx.PlayAtLocationAll(self.Context, 'S_Breach', window.Actor:K2_GetActorLocation())
                end
            end
        end
        for _, window in ipairs(run.Barricade.List) do
            publishBoardSlots(window)
        end
    end
    local accepted = session:ResolveFrame(now, run.Deaths, teamFailed, deferVictory)
    run.Deaths = {}
    for _, enemyId in ipairs(accepted) do
        -- A climber that died releases the window immediately, otherwise the
        -- occupancy would linger until the next contact sweep.
        if run.Barricade then
            run.Barricade.Assault:ReleaseEnemy(run.Barricade, enemyId)
        end
        Engine.Release(run.Actors[enemyId])
        run.Actors[enemyId] = nil
    end
    state = session:Snapshot().State
    if state == 'Succeeded' or state == 'Failed' then
        stopWindowCombat(run)
        -- 守点终态禁用全部窗户的补板交互，避免守完后玩家误把出口窗重新封上。
        publishBoardInteraction(run.Barricade, false)
        for _, actor in pairs(run.Actors) do Engine.Release(actor) end
        if state == 'Succeeded' then
            openPlaygroundExit(self, encounterId, run, false)
            if not (run.BossPlan and run.PlaygroundSpec) then
                spawnBoss(self, run)
            end
        else
            if run.BossState == 'WaitingPlayground' then
                run.BossState = 'Cancelled'
                GroundRoute.RefreshAll(self.Context, true)
            end
            if not run.FailedVOPlayed then
                run.FailedVOPlayed = true
                -- 守点失败结算时全队播重试倒带音（S_Reset）与重新开始提示。
                Sfx.PlayAll(self.Context, 'S_Reset')
                VoiceOver.PlayAll(self.Context, 'VO044')
            end
            local Equipment = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEquipment')
            Equipment.Close(run)
        end
        return self:Snapshot(encounterId), run.Error
    end
    if session.Error then
        stopWindowCombat(run)
        return self:Snapshot(encounterId), session.Error
    end
    local prevWaveIndex = session.WaveIndex
    session:Tick(now)
    -- 第 2~5 波推进时向全队播新一波警报（S_Wave），首波避开启动广播 VO035。
    if session.WaveIndex > prevWaveIndex and session.WaveIndex >= 2 then
        Sfx.PlayAll(self.Context, 'S_Wave')
    end
    if not run.FlamethrowerUnlocked and session:IsChargeComplete() then
        run.FlamethrowerUnlocked = true
        local Equipment = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEquipment')
        Equipment.Unlock(self.Context, encounterId, run, self.Catalog.FlamethrowerReward)
        -- 充能完成并解锁火焰喷射器领取时全队播报升调三音（S_Ready）与 VO038；同时直接开放出口并引导前往操场。
        Sfx.PlayAll(self.Context, 'S_Ready')
        VoiceOver.PlayAll(self.Context, 'VO038')
        openPlaygroundExit(self, encounterId, run, true)
    end
    local requests, spawnError = session:ClaimSpawns(now)
    if not requests then
        stopWindowCombat(run)
        return self:Snapshot(encounterId), spawnError
    end
    -- 新批次先尝试出生，旧请求按短间隔重试。占点不会拦住后续定时波次。
    if #requests > 0 or (#run.Deferred > 0 and now >= run.RetryAt) then
        for _, request in ipairs(run.Deferred) do requests[#requests + 1] = request end
        local deferred = {}
        for _, request in ipairs(requests) do
            local ok, errorCode = self:_spawn(run, request)
            if not ok then
                if errorCode ~= 'SPAWN_SPACE_OCCUPIED' then
                    stopWindowCombat(run)
                    return self:Snapshot(encounterId), errorCode
                end
                deferred[#deferred+1] = request
            end
        end
        run.Deferred = deferred
        run.RetryAt = now + self.Catalog.SpawnRetrySeconds
    end
    local blockedExit = run.ExitOpened and self.Catalog.DefenseExitGate and self.Catalog.DefenseExitGate.WindowName or nil
    publishBoardInteraction(run.Barricade, true, blockedExit)
    return self:Snapshot(encounterId)
end

-- 守点最后一波开放出口后持续检测在线存活参战玩家是否全部进入操场；全员到齐后清理残留小怪、封锁入口并刷 Boss。
function Service:StepPlaygroundBoss(encounterId, entries, waitingRevive)
    self:_check()
    local run = self.Runs[encounterId]
    if not run then return nil, 'ENCOUNTER_NOT_STARTED' end
    if run.BossState ~= 'WaitingPlayground' or not run.PlaygroundSpec then
        return self:Snapshot(encounterId), run.Error
    end
    local evaluation = PlaygroundGate.EvaluateTeam(entries, run.PlaygroundSpec, waitingRevive == true)
    run.PlaygroundProgress = {
        InsideCount = evaluation.InsideCount,
        TotalCount = evaluation.TotalCount,
    }
    if evaluation.Ready then
        -- 若在最后一波尚未清完小怪时全员已进入操场，则立即收束守点波次并清理残留普通怪，避免门外残留影响 Boss 战。
        if run.Session:Snapshot().State == 'Fighting' then
            stopWindowCombat(run)
            publishBoardInteraction(run.Barricade, false)
            for id, actor in pairs(run.Actors) do
                Engine.Release(actor)
                if KismetSystemLibrary.IsValid(actor) then actor:K2_DestroyActor() end
                run.Actors[id] = nil
            end
            run.Deferred = {}
            run.Session:CompleteEarly(KismetSystemLibrary.GetGameTimeInSeconds(self.Context))
        end
        setPlaygroundBossGate(self, encounterId, true)
        if not run.PlaygroundGateVOPlayed then
            run.PlaygroundGateVOPlayed = true
            -- 全员进入操场触发封门与 Boss 刷新时全队播报。
            VoiceOver.PlayAll(self.Context, 'VO040')
        end
        spawnBoss(self, run)
        GroundRoute.RefreshAll(self.Context, true)
    end
    return self:Snapshot(encounterId), run.Error
end

-- 守点结束后、Boss 尚未触发前若全队淘汰，则中止等待并清理操场引导线。
function Service:CancelPlaygroundBoss(encounterId)
    local run = self.Runs[encounterId]
    if not run or run.BossState ~= 'WaitingPlayground' then return false end
    run.BossState = 'Cancelled'
    GroundRoute.RefreshAll(self.Context, true)
    return true
end

function Service:Snapshot(encounterId)
    local run = self.Runs[encounterId]
    if not run then return nil, 'ENCOUNTER_NOT_STARTED' end
    local snapshot = run.Session:Snapshot()
    snapshot.AdapterError = run.Error
    snapshot.BossState = run.BossState
    if run.PlaygroundProgress then
        snapshot.PlaygroundInsideCount = run.PlaygroundProgress.InsideCount
        snapshot.PlaygroundTotalCount = run.PlaygroundProgress.TotalCount
    end
    if run.Barricade then
        local boards = run.Barricade:Summary()
        snapshot.Boards = boards.Boards
        snapshot.BoardCapacity = boards.Capacity
        snapshot.OpenWindows = boards.Open
        snapshot.InstallingWindows = boards.Installing
        snapshot.BoardEvents = run.BoardEvents
        snapshot.Climbers = run.Barricade.Assault:Snapshot().Climbing
        snapshot.AssaultEvents = run.AssaultEvents
    end
    return snapshot
end

-- 校验窗点、玩家和金币余额，再预约安装。读条期间不占用金币。
function Service:InstallBoard(encounterId, pointId, playerKey, requestedActor)
    self:_check()
    if isEncounterEnded(self.Runs[encounterId]) then return false, 'ENCOUNTER_ENDED' end
    local barricade = self.Barricades[encounterId]
    if not barricade then return false, 'NO_WINDOWS_IN_ENCOUNTER' end
    local window = barricade.ById[pointId]
    if not window or (requestedActor and requestedActor ~= window.Actor) then return false, 'UNKNOWN_WINDOW' end
    local run = self.Runs[encounterId]
    local exitGate = self.Catalog.DefenseExitGate
    if run and run.ExitOpened and exitGate and exitGate.WindowName
        and KismetSystemLibrary.GetObjectName(window.Actor) == exitGate.WindowName then
        return false, 'EXIT_WINDOW_OPEN'
    end
    local pawn = Engine.InstallEligible(self.Context, playerKey, window.Actor, barricade:Range(pointId))
    if not pawn then return false, 'INSTALLER_INELIGIBLE' end
    local shop = UGCGameSystem.UGCRequire('Script.utils.HospitalShopService')
    local affordable, fundsError = shop.UseSchoolFunds(self.Context, playerKey, self.Catalog.BoardInstallPrice, false)
    if not affordable then return false, fundsError end
    for _, other in pairs(self.Barricades) do
        if other ~= barricade and other.Installer[playerKey] then return false, 'ALREADY_INSTALLING' end
    end
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self.Context)
    local ok, reason = barricade:TryInstall(pointId, playerKey, now)
    if ok then publishBoardInteraction(barricade, true) end
    return ok, reason
end

-- 复核安装者与板槽，在提交木板前扣款。读条未到时返回剩余秒数供客户端重试。
function Service:CompleteBoard(encounterId, pointId, playerKey, requestedActor)
    self:_check()
    if isEncounterEnded(self.Runs[encounterId]) then
        self:BoardPlayerLeft(encounterId, playerKey)
        return false, 'ENCOUNTER_ENDED'
    end
    local barricade = self.Barricades[encounterId]
    local window = barricade and barricade.ById[pointId]
    if not window or (requestedActor and requestedActor ~= window.Actor) then return false, 'UNKNOWN_WINDOW' end
    if window.Installer == nil or window.Installer ~= playerKey then return false, 'NOT_INSTALLING' end
    local pawn = Engine.InstallEligible(self.Context, playerKey, window.Actor, window.Config.InstallRange)
    if not pawn then
        self:BoardPlayerLeft(encounterId, playerKey)
        return false, 'INSTALLER_INELIGIBLE'
    end
    local shop = UGCGameSystem.UGCRequire('Script.utils.HospitalShopService')
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self.Context)
    local ok, result, retryAfter = barricade:CompleteInstall(pointId, playerKey, now, function()
        return shop.UseSchoolFunds(self.Context, playerKey, self.Catalog.BoardInstallPrice, true)
    end)
    if ok then
        publishBoardSlots(window)
        local run = self.Runs[encounterId]
        if run and not run.WindowCombatStopped then
            run.PendingBoardEvents = run.PendingBoardEvents or {}
            run.PendingBoardEvents[#run.PendingBoardEvents + 1] = {
                Kind = 'Installed', PointId = pointId, PlayerKey = playerKey, Boards = result,
            }
        end
    end
    publishBoardInteraction(barricade, true)
    return ok, result, retryAfter
end

function Service:CancelBoard(encounterId, playerKey)
    self:_check()
    if not self.Barricades[encounterId] then return false, 'NO_WINDOWS_IN_ENCOUNTER' end
    local pointId = self:BoardPlayerLeft(encounterId, playerKey)
    if not pointId then return false, 'NOT_INSTALLING' end
    return true, pointId
end

-- Called by the authoritative death hook so a dead installer cannot finish a
-- board from the corpse position on the next tick.
function Service:BoardPlayerLeft(encounterId, playerKey)
    local barricade = self.Barricades[encounterId]
    if not barricade then return nil end
    local pointId = barricade:ReleasePlayer(playerKey)
    if pointId then publishBoardInteraction(barricade, not isEncounterEnded(self.Runs[encounterId])) end
    return pointId
end

function Service:ReleaseBoardPlayer(playerKey)
    for encounterId in pairs(self.Barricades) do
        local pointId = self:BoardPlayerLeft(encounterId, playerKey)
        if pointId then return pointId end
    end
end

function Service:DamageBoard(encounterId, pointId, amount, now)
    self:_check()
    local run = self.Runs[encounterId]
    if not run then return nil, 'ENCOUNTER_NOT_STARTED' end
    if not run.Barricade then return nil, 'NO_WINDOWS_IN_ENCOUNTER' end
    local state = run.Session:Snapshot().State
    if state == 'Succeeded' or state == 'Failed' then return nil, 'ENCOUNTER_ENDED' end
    local hit, reason = run.Barricade:Damage(pointId, amount, now)
    if hit then
        local window = run.Barricade.ById[pointId]
        playBoardDamage(window.Actor, hit)
        publishBoardSlots(window)
        if hit.Destroyed > 0 then publishBoardInteraction(run.Barricade, true) end
        if not run.FirstWindowHitVOPlayed then
            run.FirstWindowHitVOPlayed = true
            -- 本局首个窗口木板受击时全队播报封窗提示。
            VoiceOver.PlayAll(self.Context, 'VO036')
        end
    end
    return hit, reason
end

-- Reserved zombie traversal entry; the AI side is not wired yet, so this is the
-- contract the behavior tree task will call rather than a claimed working climb.
function Service:BeginClimb(encounterId, pointId, enemyId)
    local run = self.Runs[encounterId]
    if not run then return false, 'ENCOUNTER_NOT_STARTED' end
    if not run.Barricade then return false, 'NO_WINDOWS_IN_ENCOUNTER' end
    local state = run.Session:Snapshot().State
    if state == 'Succeeded' or state == 'Failed' then return false, 'ENCOUNTER_ENDED' end
    local ok, result = run.Barricade:BeginClimb(pointId, enemyId)
    if ok then publishBoardInteraction(run.Barricade, true) end
    return ok, result
end

function Service:EndClimb(encounterId, pointId, enemyId)
    local run = self.Runs[encounterId]
    if not run or not run.Barricade then return false, 'NO_WINDOWS_IN_ENCOUNTER' end
    local ok, reason = run.Barricade:EndClimb(pointId, enemyId)
    if ok then publishBoardInteraction(run.Barricade, true) end
    return ok, reason
end

function Service:Board(encounterId, pointId)
    local barricade = self.Barricades[encounterId]
    if not barricade then return nil, 'NO_WINDOWS_IN_ENCOUNTER' end
    return barricade:Snapshot(pointId)
end

-- Freeze a running encounter with a named diagnostic. Used by the roster when reality
-- contradicts the approved rule (a player standing again inside an encounter that is
-- not allowed to revive). Freezing is deliberate: a silent roster rewrite would hide
-- the very engine path that must be switched off.
function Service:ReportError(encounterId, code)
    local run = self.Runs[encounterId]
    if not run or run.Error then return false end
    local state = run.Session:Snapshot().State
    if state == 'Succeeded' or state == 'Failed' then return false end
    run.Error = code
    stopWindowCombat(run)
    return true
end

-- 供二阶段「腐蚀毒雨」投射物在服务端命中落点时调用，委托至 DefenseBossSummon 统一管理名额与锁敌。
function Service.TrySpawnBossSummon(context, impactLocation)
    local service = context and active[context]
    return BossSummon.SpawnAtImpact(service, impactLocation)
end

function Service:Shutdown(resetForGM)
    if self.Closed then return end
    self.Closed = true
    for encounterId, run in pairs(self.Runs) do
        if resetForGM then
            setDefenseGate(self, encounterId, false)
            setDefenseExitGate(self, encounterId, false)
            setPlaygroundBossGate(self, encounterId, false)
        end
        cancelBossTransition(run)
        clearBossSummons(run)
        stopWindowCombat(run)
        for _, actor in pairs(run.Actors) do
            Engine.Release(actor)
            if resetForGM and KismetSystemLibrary.IsValid(actor) then actor:K2_DestroyActor() end
        end
        if KismetSystemLibrary.IsValid(run.Boss) then
            Engine.Release(run.Boss)
            if resetForGM then run.Boss:K2_DestroyActor() end
        end
        encounterOwners[run.StartPoint] = nil
        if resetForGM and KismetSystemLibrary.IsValid(run.StartPoint) then
            run.StartPoint.DefenseStarted = false
            run.StartPoint.DefenseStatusText = ''
            run.StartPoint:SetDefenseHUDState({})
            run.StartPoint:SetDefenseRewardState({})
        end
    end
    for _, barricade in pairs(self.Barricades) do
        barricade:InterruptAll()
        for _, window in ipairs(barricade.List) do publishBoardSlots(window, true) end
        publishBoardInteraction(barricade, false)
    end
    active[self.Context] = nil
    if resetForGM then GroundRoute.RefreshAll(self.Context, true) end
end

return Service
