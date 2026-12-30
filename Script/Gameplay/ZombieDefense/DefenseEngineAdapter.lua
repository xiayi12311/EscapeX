-- Engine boundary for combat, navigation and world contact.
local Adapter = {}
local bindings = setmetatable({}, {__mode = 'k'})

local behaviorPauseReason = "ZombieDefenseNavigation"
local vaultInterruptReason = 1 -- EPESkillDeActivateReason.Interrupt
local pathSuccess = 3 -- ENavigationQueryResult.Success
local idleState = 'PawnState.Movement.Idle'
local walkingState = 'PawnState.Movement.Walking'
local moveRequestSuccessful = 2 -- EPathFollowingRequestResult.RequestSuccessful

local function boardAttackActive(binding)
    return binding.BoardAttack and binding.BoardAttack:IsActivating()
end

local function setBehaviorPaused(actor, binding, paused)
    if (binding.BehaviorPaused == true) == paused then return end
    binding.BehaviorPaused = paused
    if paused then
        UGCGenericCharacterSystem.PauseBehavior(actor, behaviorPauseReason)
    else
        UGCGenericCharacterSystem.ResumeBehavior(actor, behaviorPauseReason)
    end
end

-- 结束脚本寻路期间的行走状态：退出 Walking、恢复 Idle 可用，并补回 Idle，
-- 让被暂停行为树的僵尸停下后回到待机动画。
local function stopScriptWalking(actor, binding)
    local walk = binding.ScriptWalking
    if not walk then return end
    binding.ScriptWalking = nil
    if not KismetSystemLibrary.IsValid(actor) then return end
    if walk.OwnsWalking then UGCPersistEffectSystem.LeaveDynamicState(actor, walkingState) end
    UGCPersistEffectSystem.SetDynamicStateDisabled(actor, idleState, false)
    -- 新生成的僵尸可能尚未进入 Idle 就开始了脚本寻路，因此停下时直接确保回到 Idle。
    if UGCGenericCharacterSystem.IsAlive(actor)
        and not UGCPersistEffectSystem.HasDynamicState(actor, idleState) then
        UGCPersistEffectSystem.EnterDynamicState(actor, idleState)
    end
end

-- 进入脚本寻路行走状态。行为树被暂停时引擎不会自动切换行走状态，
-- 需手动压制 Idle 并进入 Walking，否则僵尸会保持待机姿势平移滑步。
local function startScriptWalking(actor, binding)
    if binding.ScriptWalking then return end
    local walk = {}
    binding.ScriptWalking = walk
    UGCPersistEffectSystem.SetDynamicStateDisabled(actor, idleState, true)
    walk.OwnsWalking = UGCPersistEffectSystem.EnterDynamicState(actor, walkingState)
    if not walk.OwnsWalking then
        stopScriptWalking(actor, binding)
        ugcprint('[ZombieDefense] 无法进入行走状态: ' .. tostring(KismetSystemLibrary.GetObjectName(actor)))
    end
end

local function validateVaultSite(window, point, name, profile, placement, geometry)
    local dx, dy = point.X - geometry.VaultCenter.X, point.Y - geometry.VaultCenter.Y
    if dx*dx + dy*dy < (geometry.GateExtent.X + placement.Radius)^2 then
        return 'WINDOW_' .. name .. '_TOO_CLOSE_TO_GATE: ' .. KismetSystemLibrary.GetPathName(window)
    end
    local radius = name == 'TAKEOFF' and profile.StartRadius or profile.LandingRadius
    local found, ground = UGCNavigationSystem.ProjectPointToNavigation(window, point,
        {X = radius, Y = radius, Z = profile.NavProjectionHeight})
    if not found or (ground.X-point.X)^2 + (ground.Y-point.Y)^2 > radius^2
        or math.abs(ground.Z-point.Z) > profile.NavProjectionHeight then
        return 'WINDOW_' .. name .. '_OFF_NAVIGATION: ' .. KismetSystemLibrary.GetPathName(window)
    end
    local tolerance = profile.FootTolerance
    local hits = {}
    KismetSystemLibrary.LineTraceMultiForObjects(window,
        {X = point.X, Y = point.Y, Z = point.Z+tolerance},
        {X = point.X, Y = point.Y, Z = point.Z-tolerance},
        {0}, false, {window}, 0, hits, true, {R=1,G=0,B=0,A=1}, {R=0,G=1,B=0,A=1}, 0)
    local floor = hits[1] and hits[1].ImpactPoint
    if not floor then return 'WINDOW_' .. name .. '_NO_FLOOR: ' .. KismetSystemLibrary.GetPathName(window) end
    local center = {X = point.X, Y = point.Y,
        Z = math.max(point.Z, floor.Z) + placement.HalfHeight + placement.GroundClearance}
    if KismetSystemLibrary.CapsuleOverlapActors(window, center, placement.Radius, placement.HalfHeight,
        {0}, nil, {window}, {}) then
        return 'WINDOW_' .. name .. '_BLOCKED: ' .. KismetSystemLibrary.GetPathName(window)
    end
end

function Adapter.PrepareVaults(windows, placement, traversal)
    local geometry = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWindowGeometry')
    local result = {}
    for _, window in ipairs(windows) do
        local points, reason = geometry.Build(window)
        if not points then return nil, reason end
        local class = window.VaultSkillClass
        if not class or not KismetSystemLibrary.IsValid(class) then
            return nil, 'VAULT_SKILL_UNAVAILABLE: ' .. KismetSystemLibrary.GetPathName(window)
        end
        local fault = validateVaultSite(window, points.Outside, 'TAKEOFF', window, placement, points)
            or validateVaultSite(window, points.Inside, 'LANDING', window, placement, points)
        if fault then return nil, fault end
        result[KismetSystemLibrary.GetPathName(window)] = {
            Class = class, Slot = 'Skill.Slot.Slot0', Window = window, StartRadius = window.StartRadius + traversal.EntryApproachPadding,
            LandingRadius = window.LandingRadius, FootTolerance = window.FootTolerance, Yaw = points.Rotation.Yaw,
            Geometry = points, Config = traversal, Placement = placement,
        }
    end
    return result
end

local function nearAnchor(actor, anchor, radius, footTolerance)
    local position = actor:K2_GetActorLocation()
    local bottom = position.Z - actor.CapsuleComponent:GetScaledCapsuleHalfHeight()
    return (position.X-anchor.X)^2 + (position.Y-anchor.Y)^2 <= radius^2
        and math.abs(bottom-anchor.Z) <= footTolerance
end

-- 返回窗坐标系下的进深和横向距离，用实际开口约束整个根运动路径。
local function frameCoordinates(plan, at)
    local angle = math.rad(plan.Yaw)
    local dx, dy = at.X-plan.Geometry.VaultCenter.X, at.Y-plan.Geometry.VaultCenter.Y
    return dx*math.cos(angle)+dy*math.sin(angle), -dx*math.sin(angle)+dy*math.cos(angle)
end

-- 使用导航、实际地面、胶囊净空与其他僵尸预约共同选择落点。
local function reserveLanding(actor, binding, plan, sideLimit, radius, halfHeight)
    local cfg, nominal = plan.Config, plan.Geometry.Inside
    local angle = math.rad(plan.Yaw)
    local x, y = math.cos(angle), math.sin(angle)
    local tolerance = cfg.LandingProjectionTolerance
    local sideOffsets = {0, -sideLimit, sideLimit}
    for _, distance in ipairs(cfg.LandingForwardOffsets) do
        for _, side in ipairs(sideOffsets) do
            local candidate = {X=nominal.X+distance*x-side*y, Y=nominal.Y+distance*y+side*x, Z=nominal.Z}
            local projected, ground = UGCNavigationSystem.ProjectPointToNavigation(actor, candidate,
                {X=tolerance,Y=tolerance,Z=cfg.ApproachProjectionHeight})
            if projected and (ground.X-candidate.X)^2+(ground.Y-candidate.Y)^2 <= tolerance^2 then
                local depth, actualSide = frameCoordinates(plan, ground)
                if depth >= plan.Geometry.GateExtent.X+radius and math.abs(actualSide) <= sideLimit+0.1 then
                    local hits = {}
                    local z = candidate.Z
                    KismetSystemLibrary.LineTraceMultiForObjects(actor,
                        {X=ground.X,Y=ground.Y,Z=z+plan.FootTolerance},
                        {X=ground.X,Y=ground.Y,Z=z-plan.FootTolerance},
                        {0}, false, {actor,plan.Window}, 0, hits, true,
                        {R=1,G=0,B=0,A=1}, {R=0,G=1,B=0,A=1}, 0)
                    local hit = hits[1]
                    if hit and hit.ImpactNormal.Z >= actor.CharacterMovement:K2_GetWalkableFloorZ() then
                        local foot = hit.ImpactPoint
                        local center = {X=foot.X,Y=foot.Y,Z=foot.Z+halfHeight+plan.Placement.GroundClearance}
                        local taken = KismetSystemLibrary.CapsuleOverlapActors(actor, center, radius, halfHeight,
                            plan.Placement.ObjectTypes, nil, {actor,plan.Window}, {})
                        if not taken then
                            for other, state in pairs(bindings) do
                                local reserved = state.Vault and state.Vault.Landing
                                if other ~= actor and state.Context == binding.Context and reserved then
                                    local delta = radius+reserved.Radius+cfg.LandingSpacing
                                    if math.abs(center.Z-reserved.Center.Z) < halfHeight+reserved.HalfHeight
                                        and (center.X-reserved.Center.X)^2+(center.Y-reserved.Center.Y)^2 < delta^2 then
                                        taken = true
                                        break
                                    end
                                end
                            end
                        end
                        if not taken then return {Foot=foot,Center=center,Radius=radius,HalfHeight=halfHeight} end
                    end
                end
            end
        end
    end
end

-- 允许前方有其他怪物接近，只要求本怪站稳并落在窗洞可容纳的通行带内。
function Adapter.VaultReady(actor, plan)
    local binding = bindings[actor]
    if not (plan and binding and not binding.Vault and KismetSystemLibrary.IsValid(actor)
        and UGCGenericCharacterSystem.IsAlive(actor) and not boardAttackActive(binding)
        and actor.CharacterMovement:IsMovingOnGround()
        and nearAnchor(actor, plan.Geometry.Outside, plan.StartRadius, plan.FootTolerance)) then return end
    local radius = actor.CapsuleComponent:GetScaledCapsuleRadius()
    local halfHeight = actor.CapsuleComponent:GetScaledCapsuleHalfHeight()
    local depth, side = frameCoordinates(plan, actor:K2_GetActorLocation())
    local sideLimit = plan.Geometry.VaultHalfWidth-radius-plan.Config.LandingSideMargin
    local entrySide = plan.Geometry.VaultHalfWidth-math.min(radius,plan.Config.EntryPoseHalfWidth)
    if sideLimit <= 0 or math.abs(side) > entrySide or depth >= -plan.Geometry.GateExtent.X then return end
    return reserveLanding(actor, binding, plan, sideLimit, radius, halfHeight)
end

-- 入口释放与动画结束独立，移过窗框后可以提前放行下一只。
function Adapter.VaultEntryCleared(actor, plan)
    if not KismetSystemLibrary.IsValid(actor) then return false end
    local depth = frameCoordinates(plan, actor:K2_GetActorLocation())
    return depth >= plan.Geometry.GateExtent.X + actor.CapsuleComponent:GetScaledCapsuleRadius()
end

function Adapter.PrepareBoardAttack(profile)
    if type(profile) ~= 'table' or type(profile.ClassPath) ~= 'string'
        or type(profile.Slot) ~= 'string' then
        return nil, 'INVALID_BOARD_ATTACK_SKILL_CONFIG'
    end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(profile.ClassPath))
    if not class then return nil, 'BOARD_ATTACK_SKILL_UNAVAILABLE: ' .. profile.ClassPath end
    return {Class = class, Slot = profile.Slot}
end

-- 启动挥爪表现，耐久由守点服务独立结算。
function Adapter.StartBoardAttack(actor, window, plan)
    local binding = bindings[actor]
    if not binding or binding.Vault or not KismetSystemLibrary.IsValid(actor)
        or not UGCGenericCharacterSystem.IsAlive(actor) then
        return false, 'BOARD_ATTACKER_UNAVAILABLE'
    end
    local controller = actor:GetController()
    if not KismetSystemLibrary.IsValid(controller) then return false, 'BOARD_ATTACK_CONTROLLER_UNAVAILABLE' end
    local skill = binding.BoardAttack
    if not skill then
        skill = UGCPersistEffectSystem.AddSkillByClass(actor, plan.Class, -1, plan.Slot)
        if not skill then return false, 'BOARD_ATTACK_SKILL_GRANT_FAILED' end
        binding.BoardAttack = skill
    end
    if skill:IsActivating() or not skill:CanActivateSkill() then return false, 'BOARD_ATTACK_SKILL_BLOCKED' end
    local yaw = UGCMathUtility.FindLookAtRotation(actor:K2_GetActorLocation(),
        window.BoardRoot:K2_GetComponentLocation()).Yaw
    local facing = {Pitch = 0, Yaw = yaw, Roll = 0}
    controller:StopMovement()
    stopScriptWalking(actor, binding)
    controller:K2_ClearFocus()
    actor.CharacterMovement:StopMovementImmediately()
    controller:SetControlRotation(facing)
    if not actor:K2_SetActorRotation(facing, false) then return false, 'BOARD_ATTACK_FACING_FAILED' end
    skill:ActivateSkill()
    if not skill:IsActivating() then
        return false, 'BOARD_ATTACK_ACTIVATION_FAILED'
    end
    return true
end

function Adapter.StopBoardAttack(actor, release)
    local binding = bindings[actor]
    local skill = binding and binding.BoardAttack
    if not skill or not KismetSystemLibrary.IsValid(actor) then return end
    if skill:IsActivating() then skill:DeActivateSkill(vaultInterruptReason) end
    if release then
        UGCPersistEffectSystem.RemoveSkillInstance(actor, skill)
        binding.BoardAttack = nil
    end
end

function Adapter.IsBoardAttackActive(actor)
    local binding = bindings[actor]
    return binding and KismetSystemLibrary.IsValid(actor) and boardAttackActive(binding)
end

function Adapter.StopVault(actor, landed)
    local binding = bindings[actor]
    local cast = binding and binding.Vault
    if not cast then return end
    binding.Vault = nil
    stopScriptWalking(actor, binding)
    if not KismetSystemLibrary.IsValid(actor) then return end
    if cast.Skill:IsActivating() then
        cast.Skill:DeActivateSkill(landed and 0 or vaultInterruptReason)
    end
    UGCPersistEffectSystem.RemoveSkillInstance(actor, cast.Skill)
    if UGCGenericCharacterSystem.IsAlive(actor) and KismetSystemLibrary.IsValid(cast.Capsule)
        and cast.Capsule:GetCollisionEnabled() == ECollisionEnabled.NoCollision then
        -- 中断恰好卡在窗框内时回到本次起跳位置，再恢复胶囊碰撞。
        local depth = frameCoordinates(cast.Plan, actor:K2_GetActorLocation())
        if not landed and math.abs(depth) < cast.Plan.Geometry.GateExtent.X then
            if not actor:K2_SetActorLocation(cast.Entry, false, {}, true) then
                ugcprint('[ZombieDefense] vault return failed: ' .. KismetSystemLibrary.GetPathName(actor))
            end
        end
        cast.Capsule:SetCollisionEnabled(cast.Collision)
    end
    binding.RepathAt = nil
    if not binding.Targeting and UGCGenericCharacterSystem.IsAlive(actor) then
        setBehaviorPaused(actor, binding, false)
    end
end

function Adapter.StartVault(actor, plan, landing)
    if not landing or not bindings[actor] or bindings[actor].Vault then return false, "VAULT_NOT_READY" end
    local controller = actor:GetController()
    if not KismetSystemLibrary.IsValid(controller) then return false, "VAULT_CONTROLLER_UNAVAILABLE" end
    local skill = UGCPersistEffectSystem.AddSkillByClass(actor, plan.Class, -1, plan.Slot)
    if not skill then return false, "VAULT_SKILL_GRANT_FAILED" end
    if not skill:CanActivateSkill() then
        UGCPersistEffectSystem.RemoveSkillInstance(actor, skill)
        return false, "VAULT_SKILL_BLOCKED"
    end
    setBehaviorPaused(actor, bindings[actor], true)
    UGCGenericCharacterSystem.StopMove(actor)
    controller:StopMovement()
    stopScriptWalking(actor, bindings[actor])
    controller:K2_ClearFocus()
    actor.CharacterMovement:StopMovementImmediately()
    local capsule = actor.CapsuleComponent
    bindings[actor].Vault = {Skill=skill, Landing=landing, Plan=plan, Entry=actor:K2_GetActorLocation(),
        Capsule=capsule, Collision=capsule:GetCollisionEnabled()}
    local facing = {Pitch=0, Yaw=plan.Yaw, Roll=0}
    controller:SetControlRotation(facing)
    if actor:K2_SetActorRotation(facing, false) then
        -- 站立胶囊比翻越姿态高，仅动作期间关闭本怪的移动碰撞。
        capsule:SetCollisionEnabled(ECollisionEnabled.NoCollision)
        skill:SetSelectTransform(KismetMathLibrary.MakeTransform(landing.Center, facing, {X=1, Y=1, Z=1}))
        skill:ActivateSkill()
        if skill:IsActivating() then return true end
    end
    Adapter.StopVault(actor, false)
    return false, "VAULT_ACTIVATION_FAILED"
end

-- 已启动的翻越结束或超时时，优先使用预约落点，再搜索窗内附近的可站立位置。
function Adapter.VaultStatus(actor, plan, expired)
    local binding = bindings[actor]
    local cast = binding and binding.Vault
    if not cast or not KismetSystemLibrary.IsValid(actor) or not UGCGenericCharacterSystem.IsAlive(actor) then
        return 'Interrupted'
    end
    local playing = cast.Skill:IsActivating()
    if playing and not expired then return 'Moving' end
    if nearAnchor(actor, cast.Landing.Foot, plan.LandingRadius, plan.FootTolerance) then
        return 'Landed'
    end

    local landing = cast.Landing
    if KismetSystemLibrary.CapsuleOverlapActors(actor, landing.Center, landing.Radius, landing.HalfHeight,
        plan.Placement.ObjectTypes, nil, {actor,plan.Window}, {}) then
        local sideLimit = plan.Geometry.VaultHalfWidth-landing.Radius-plan.Config.LandingSideMargin
        landing = reserveLanding(actor, binding, plan, sideLimit, landing.Radius, landing.HalfHeight)
    end
    if not landing then return 'Interrupted' end
    if playing then cast.Skill:DeActivateSkill(vaultInterruptReason) end
    if not actor:K2_SetActorLocation(landing.Center, false, {}, true) then
        ugcprint('[ZombieDefense] vault landing teleport failed: ' .. KismetSystemLibrary.GetPathName(actor))
        return 'Interrupted'
    end
    cast.Landing = landing
    return 'Landed'
end

function Adapter.ValidateContext(context)
    assert(context and KismetSystemLibrary.IsValid(context), 'INVALID_WORLD_CONTEXT')
    assert(context:HasAuthority(), 'DEFENSE_SERVER_ONLY')
end

function Adapter.Prepare(context, points, catalog)
    Adapter.ValidateContext(context)
    local plans = {}
    for _, point in ipairs(points) do
        local enemy = catalog.Enemies[point.EnemyConfigId]
        if type(enemy) ~= 'table' then
            return nil, 'ENEMY_CONFIG_REMOVED: ' .. point.EnemyConfigId
        end
        if type(enemy.ClassPath) ~= 'string' or enemy.ClassPath == '' then
            return nil, 'MISSING_ENEMY_CLASS_PATH: ' .. point.EnemyConfigId
        end
        -- Explicit contract: this class must forward its authoritative BPDie event.
        if enemy.DeathEvent ~= 'NormalZombie.BPDie' then
            return nil, 'UNSUPPORTED_DEATH_EVENT: ' .. point.EnemyConfigId
        end
        local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(enemy.ClassPath))
        if not class then return nil, 'ENEMY_CLASS_UNAVAILABLE: ' .. enemy.ClassPath end
        local placement = enemy.Placement
        if placement then
            assert(placement.SearchRadius > 0 and placement.Rings >= 1 and placement.Rings%1 == 0
                and placement.SamplesPerRing >= 1 and placement.SamplesPerRing%1 == 0
                and placement.Radius > 0 and placement.HalfHeight >= placement.Radius+placement.Spacing
                and placement.Spacing >= 0 and placement.GroundClearance > 0, 'INVALID_SPAWN_PLACEMENT')
            local copy = {}
            for k,v in pairs(placement) do
                if type(v)=='table' then local t={};for a,b in pairs(v)do t[a]=b end;copy[k]=t
                else copy[k]=v end
            end
            placement=copy
        end
        plans[#plans + 1] = {Point = point, Class = class, Placement = placement}
    end
    return plans
end

-- 设置难度倍率放大后的出生生命，确认最大生命与当前生命均已经应用。
local function setSpawnHealth(actor, multiplier)
    local base = UGCAttributeSystem.GetGameAttributeValue(actor, 'HealthMax')
    assert(type(base) == 'number' and base > 0 and base < math.huge, 'INVALID_ZOMBIE_BASE_HEALTH')
    local health = base * multiplier
    assert(health > 0 and health < math.huge, 'INVALID_ZOMBIE_SPAWN_HEALTH')
    UGCAttributeSystem.SetGameAttributeValue(actor, 'HealthMax', health)
    UGCAttributeSystem.SetGameAttributeValue(actor, 'Health', health)
    for _, attribute in ipairs({'HealthMax', 'Health'}) do
        local actual = UGCAttributeSystem.GetGameAttributeValue(actor, attribute)
        assert(type(actual) == 'number' and math.abs(actual - health) <= health * 0.00001,
            'ZOMBIE_SPAWN_HEALTH_MISMATCH: ' .. attribute .. ' expected=' .. health .. ' actual=' .. tostring(actual))
    end
end

-- 生成本局波次怪。伤害倍率随实例登记，非波次怪不会受该倍率影响。
function Adapter.Spawn(context, plan, onDeath, difficulty)
    Adapter.ValidateContext(context)
    local point = plan.Point
    if not KismetSystemLibrary.IsValid(point) or not point.Enabled
        or not KismetSystemLibrary.IsValid(point.SpawnDirection) then
        return nil, 'SPAWN_POINT_UNAVAILABLE'
    end
    local location = point:K2_GetActorLocation()
    if plan.Placement then
        local Placement = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseSpawnPlacement')
        local reason
        location, reason = Placement.Find(context,location,plan.Placement,bindings,plan.Class)
        if not location then return nil,reason end
    end
    local actor = UGCGenericCharacterSystem.SpawnGenericCharacter(context, plan.Class,
        location, point.SpawnDirection:K2_GetComponentRotation())
    if not actor or not KismetSystemLibrary.IsValid(actor) then
        return nil, 'ENGINE_SPAWN_FAILED'
    end
    if bindings[actor] then return nil, 'ENEMY_ALREADY_BOUND' end
    if difficulty.HealthMultiplier ~= 1 then
        local ok, reason = pcall(setSpawnHealth, actor, difficulty.HealthMultiplier)
        if not ok then
            actor:K2_DestroyActor()
            return nil, tostring(reason)
        end
    end
    bindings[actor] = {Context = context, OnDeath = onDeath, Placement = plan.Placement,
        PlayerDamageMultiplier = difficulty.PlayerDamageMultiplier}
    return actor
end

-- 设置 Boss 权威最大生命与当前生命，确保一/二阶段按 1:3 比例与人数倍率生效。
local function applyBossStats(actor, healthMax, maxSpeed)
    if type(healthMax) == 'number' and healthMax > 0 and healthMax < math.huge then
        UGCAttributeSystem.SetGameAttributeValue(actor, 'HealthMax', healthMax)
        UGCAttributeSystem.SetGameAttributeValue(actor, 'Health', healthMax)
    end
    if type(maxSpeed) == 'number' and maxSpeed > 0 and maxSpeed < math.huge then
        UGCGenericCharacterSystem.SetMaxSpeed(actor, maxSpeed, 0)
    end
end

-- 生成一阶段或二阶段 Boss，并登记权威死亡回调与初始属性。
function Adapter.SpawnBoss(context, plan, onDeath, options)
    Adapter.ValidateContext(context)
    local opts = options or {}
    local point = plan.Point
    local location = opts.Location or (KismetSystemLibrary.IsValid(point) and point:K2_GetActorLocation() or nil)
    local rotation = opts.Rotation or (KismetSystemLibrary.IsValid(point) and point:K2_GetActorRotation() or nil)
    local cls = opts.Class or plan.Class
    if not location or not rotation then return nil, 'BOSS_SPAWN_POINT_UNAVAILABLE' end
    if not cls then return nil, 'BOSS_CLASS_UNAVAILABLE' end
    local actor = UGCGenericCharacterSystem.SpawnGenericCharacter(context, cls, location, rotation)
    if not KismetSystemLibrary.IsValid(actor) then return nil, 'BOSS_SPAWN_FAILED' end
    applyBossStats(actor, opts.HealthMax, opts.MaxSpeed)
    bindings[actor] = {Context = context, OnDeath = onDeath}
    return actor
end

-- 在腐蚀毒雨落点生成二阶段 Boss 召唤小怪，登记死亡回调并立即锁定最近存活玩家。
function Adapter.SpawnBossSummon(context, enemyClass, location, rotation, onDeath)
    Adapter.ValidateContext(context)
    if not enemyClass or not location then return nil, 'BOSS_SUMMON_INVALID_ARGS' end
    local actor = UGCGenericCharacterSystem.SpawnGenericCharacter(
        context, enemyClass, location, rotation or {Pitch = 0, Yaw = 0, Roll = 0}
    )
    if not KismetSystemLibrary.IsValid(actor) then return nil, 'BOSS_SUMMON_SPAWN_FAILED' end
    bindings[actor] = {Context = context, OnDeath = onDeath}
    Adapter.AssignBossSummonTarget(actor)
    return actor
end

-- 返回波次怪的玩家伤害倍率。武器或技能是 DamageCauser 时，检查伤害来源控制器的 Pawn。
function Adapter.GetPlayerDamageMultiplier(causer, instigator)
    local binding = causer and bindings[causer]
    if not binding and KismetSystemLibrary.IsValid(instigator) then
        local pawn = instigator:K2_GetPawn()
        binding = pawn and bindings[pawn]
    end
    return binding and binding.PlayerDamageMultiplier or 1
end

-- 消费实例登记，保证同一怪只上报一次死亡。instigator 可以为空。
function Adapter.NotifyDeath(actor, instigator)
    if not actor:HasAuthority() then return false, 'DEFENSE_SERVER_ONLY' end
    local binding = bindings[actor]
    if not binding then return false, 'UNTRACKED_ENEMY' end
    Adapter.Release(actor)
    if not KismetSystemLibrary.IsValid(binding.Context) then
        return false, 'WORLD_CONTEXT_ENDED'
    end
    binding.OnDeath(actor, instigator)
    return true
end

function Adapter.Release(actor)
    local binding = bindings[actor]
    if not binding then return end
    Adapter.StopVault(actor, false)
    Adapter.StopBoardAttack(actor, true)
    stopScriptWalking(actor, binding)
    if (binding.Player or binding.BehaviorPaused) and KismetSystemLibrary.IsValid(actor)
        and UGCGenericCharacterSystem.IsAlive(actor) then
        if binding.Player then actor:RemoveForceHatredTarget() end
        if binding.BehaviorPaused then
            UGCGenericCharacterSystem.StopMove(actor)
            setBehaviorPaused(actor, binding, false)
        end
    end
    bindings[actor] = nil
end

-- Board install eligibility: the installer must still be an alive participant
-- standing at their own window. The board module never calls the engine itself,
-- so this predicate is the single place where "still allowed to finish" is
-- decided, and it is re-evaluated at completion rather than at start.
function Adapter.InstallEligible(context, playerKey, actor, range)
    Adapter.ValidateContext(context)
    assert(type(playerKey) == 'number' and playerKey >= 0, 'INVALID_PLAYER_KEY')
    assert(type(range) == 'number' and range > 0, 'INVALID_INSTALL_RANGE')
    if not KismetSystemLibrary.IsValid(actor) or actor.Enabled ~= true then return false end
    if type(UGCPlayerStateSystem) == 'table'
        and UGCPlayerStateSystem.IsAlive and not UGCPlayerStateSystem.IsAlive(playerKey) then
        return false
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(playerKey)
    if not pawn or not KismetSystemLibrary.IsValid(pawn) then return false end
    local anchor = KismetSystemLibrary.IsValid(actor.InteractionPoint)
        and actor.InteractionPoint:K2_GetComponentLocation()
        or actor:K2_GetActorLocation()
    local at = pawn:K2_GetActorLocation()
    if not (anchor and at) then return false end
    if (anchor.X-at.X)^2 + (anchor.Y-at.Y)^2 + (anchor.Z-at.Z)^2 > range^2 then return false end
    return pawn
end

local function windowGeometry(actor, pointId)
    local outside = actor.OutsideApproach:K2_GetComponentLocation()
    local inside = actor.InsideLanding:K2_GetComponentLocation()
    local board = actor.BoardRoot:K2_GetComponentLocation()
    local dx, dy = outside.X - inside.X, outside.Y - inside.Y
    local function exterior(location)
        return (location.X - board.X)*dx + (location.Y - board.Y)*dy > 0
    end
    local insideSide = (inside.X - board.X)*dx + (inside.Y - board.Y)*dy
    if not exterior(outside) or insideSide >= 0 then
        return nil, "INVALID_WINDOW_APPROACH: " .. pointId
    end
    local length = math.sqrt(dx*dx+dy*dy)
    return {Board = board, Exterior = exterior, OutsideX = dx/length, OutsideY = dy/length}
end

-- 为封闭窗生成外侧接敌点。通畅窗仍使用已校准的翻越起跳点。
function Adapter.PrepareTargeting(windows, config, vaults, assault)
    if type(config) ~= 'table' or type(config.RepathSeconds) ~= 'number'
        or not (config.RepathSeconds > 0 and config.RepathSeconds < math.huge)
        or type(config.WindowStopRadius) ~= 'number'
        or not (config.WindowStopRadius > 0 and config.WindowStopRadius < math.huge) then
        return nil, 'INVALID_TARGETING_CONFIG'
    end
    local class = UE.LoadClass('/Script/Engine.NavigationSystem')
    local navigation = class and UGCObjectUtility.GetClassDefaultObject(class)
    if not navigation or not navigation.GetPathLength then
        return nil, 'ZOMBIE_NAV_QUERY_UNAVAILABLE'
    end
    local entries, boardApproaches = {}, {}
    for _, actor in ipairs(windows) do
        local pointId = KismetSystemLibrary.GetPathName(actor)
        local geometry, reason = windowGeometry(actor, pointId)
        if not geometry then return nil, reason end
        local vault = vaults[pointId]
        if not vault then return nil, 'MISSING_WINDOW_VAULT: ' .. pointId end
        local distance = assault and assault.AttackApproachDistance
        if type(distance) ~= 'number' or not (distance > 0 and distance + config.WindowStopRadius < assault.AttackRange) then
            return nil, 'INVALID_BOARD_ATTACK_APPROACH'
        end
        local approach = {X=geometry.Board.X + geometry.OutsideX*distance,
            Y=geometry.Board.Y + geometry.OutsideY*distance, Z=vault.Geometry.Outside.Z}
        local tolerance = vault.Config.LandingProjectionTolerance
        local height = vault.Config.ApproachProjectionHeight
        local found, ground = UGCNavigationSystem.ProjectPointToNavigation(actor, approach,
            {X=tolerance, Y=tolerance, Z=height})
        if not found or not geometry.Exterior(ground) or math.abs(ground.Z-approach.Z)>height
            or (ground.X-approach.X)^2+(ground.Y-approach.Y)^2>tolerance^2 then
            return nil, 'WINDOW_BOARD_APPROACH_OFF_NAVIGATION: ' .. pointId
        end
        entries[#entries + 1] = {PointId=pointId, Window=geometry, Actor=actor, Vault=vault, BoardApproach=ground}
        boardApproaches[pointId] = ground
    end
    return {PathLength=navigation.GetPathLength, Windows=entries, BoardApproaches=boardApproaches, RepathSeconds=config.RepathSeconds,
        WindowStopRadius=config.WindowStopRadius}
end

local GMState = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMPlayerState')

local function livingPlayers()
    local players, keys = {}, {}
    for _, controller in pairs(UGCGameSystem.GetAllPlayerController(false)) do
        if KismetSystemLibrary.IsValid(controller) then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(controller)
            if type(key) == 'number' and key >= 0 and UGCPlayerStateSystem.IsAlive(key) then
                local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(key)
                if KismetSystemLibrary.IsValid(pawn) and not GMState.IsInvisible(pawn) then
                    players[key] = pawn
                    keys[#keys + 1] = key
                end
            end
        end
    end
    table.sort(keys)
    return players, keys
end

-- 为二阶段腐蚀毒雨召唤小怪锁定或刷新强制仇恨目标；原目标仍存活且可见时保持不变，否则切锁最近存活玩家。
function Adapter.AssignBossSummonTarget(actor, players, keys)
    if not KismetSystemLibrary.IsValid(actor) or not UGCGenericCharacterSystem.IsAlive(actor) then
        return nil
    end
    local binding = bindings[actor]
    if not binding then return nil end
    if not players or not keys then
        players, keys = livingPlayers()
    end
    -- 原目标仍在存活可见名单中时无需反复重设强制仇恨。
    if binding.PlayerKey and players[binding.PlayerKey] == binding.Player and KismetSystemLibrary.IsValid(binding.Player) then
        return binding.Player
    end
    local origin = actor:K2_GetActorLocation()
    local bestPawn, bestKey, bestDistSq = nil, nil, math.huge
    for _, key in ipairs(keys) do
        local pawn = players[key]
        if KismetSystemLibrary.IsValid(pawn) then
            local loc = pawn:K2_GetActorLocation()
            local dx, dy, dz = loc.X - origin.X, loc.Y - origin.Y, loc.Z - origin.Z
            local distSq = dx * dx + dy * dy + dz * dz
            if distSq < bestDistSq then
                bestDistSq, bestPawn, bestKey = distSq, pawn, key
            end
        end
    end
    if bestPawn then
        actor:SetForceHatredTarget(bestPawn)
        binding.Player, binding.PlayerKey = bestPawn, bestKey
    elseif binding.Player then
        actor:RemoveForceHatredTarget()
        binding.Player, binding.PlayerKey = nil, nil
    end
    return bestPawn
end

-- 批量刷新场上所有召唤小怪的锁定目标并清理已失效引用，返回当前仍存活的召唤小怪数量。
function Adapter.RefreshBossSummonTargets(summons)
    if type(summons) ~= 'table' then return 0 end
    local players, keys = livingPlayers()
    local alive = 0
    for actor in pairs(summons) do
        if KismetSystemLibrary.IsValid(actor) and UGCGenericCharacterSystem.IsAlive(actor) then
            Adapter.AssignBossSummonTarget(actor, players, keys)
            alive = alive + 1
        else
            summons[actor] = nil
        end
    end
    return alive
end

-- 为二阶段活跃召唤怪启动或停止周期锁敌刷新定时器，确保原目标失效时自动切锁最近存活玩家。
function Adapter.StopBossSummonTargeting(run)
    if run and run.BossSummonTargetTimer then
        UGCTimerUtility.RemoveLuaTimer(run.BossSummonTargetTimer)
        run.BossSummonTargetTimer = nil
    end
end

function Adapter.EnsureBossSummonTargeting(run, isActiveFn, intervalSeconds)
    if not run or run.BossSummonTargetTimer then return end
    local interval = tonumber(intervalSeconds) or 1.0
    run.BossSummonTargetTimer = UGCTimerUtility.CreateLuaTimer(interval, function()
        if not isActiveFn() or Adapter.RefreshBossSummonTargets(run.BossSummons) == 0 then
            Adapter.StopBossSummonTargeting(run)
        end
    end, true, 'EscapeX.BossSummonTargeting')
end

local function applyTarget(actor, binding, target, controller, stopRadius)
    local player = target and target.Player
    local pointId = target and target.PointId
    local destination = pointId and target.Destination
    local previous = binding.Destination
    if previous and destination and (previous.X-destination.X)^2+(previous.Y-destination.Y)^2
        +(previous.Z-destination.Z)^2 <= 1 then destination = previous end
    local changed = not binding.Targeting or binding.Player ~= player or binding.PointId ~= pointId
        or binding.Destination ~= destination
    binding.Targeting = true
    if changed then
        Adapter.StopBoardAttack(actor, false)
        UGCGenericCharacterSystem.StopMove(actor)
        stopScriptWalking(actor, binding)
        if binding.Player and not player then actor:RemoveForceHatredTarget() end
        if player then actor:SetForceHatredTarget(player) end
        binding.Player, binding.PlayerKey, binding.PointId = player, target and target.PlayerKey, pointId
        binding.Destination = destination
        setBehaviorPaused(actor, binding, player == nil)
    end
    -- Idle requests can be retried when navigation or crowd movement clears.
    if pointId and not boardAttackActive(binding) and (changed or controller:GetMoveStatus() == 0) then
        local from = actor:GetNavAgentLocation()
        local dx,dy = from.X-destination.X,from.Y-destination.Y
        if dx*dx+dy*dy <= stopRadius^2 then return end
        local result = controller:MoveToLocation(destination, stopRadius, false, true, false, false,
            controller.DefaultNavigationFilterClass, false, false)
        if result == moveRequestSuccessful then startScriptWalking(actor, binding) end
    end
end

function Adapter.UpdateTargeting(plan, actors, dying, now, barricade, vaults)
    local players, keys = livingPlayers()
    local ids = {}
    for id in pairs(actors) do ids[#ids+1] = id end
    table.sort(ids)
    for _, enemyId in ipairs(ids) do
        local actor = actors[enemyId]
        local binding = bindings[actor]
        -- 路径走完或被停止时退出脚本行走状态，让僵尸回到待机动画。
        if binding and binding.ScriptWalking and not binding.Vault and KismetSystemLibrary.IsValid(actor) then
            local walkController = actor:GetController()
            if not KismetSystemLibrary.IsValid(walkController) or walkController:GetMoveStatus() == 0 then
                stopScriptWalking(actor, binding)
            end
        end
        if binding and not binding.Vault and not dying[enemyId]
            and KismetSystemLibrary.IsValid(actor) and UGCGenericCharacterSystem.IsAlive(actor)
            and (not binding.RepathAt or now >= binding.RepathAt
                or (binding.Player and players[binding.PlayerKey] ~= binding.Player)) then
            local controller = actor:GetController()
            if KismetSystemLibrary.IsValid(controller) then
                local from = actor:GetNavAgentLocation()
                local filter = controller.DefaultNavigationFilterClass
                local target, shortest, previous = nil, math.huge, false
                local function consider(to, player, key, pointId)
                    local result, length = plan.PathLength(controller, from, to, -1, nil, filter)
                    -- Recast can fill the length for a partial route while returning Fail.
                    if result ~= pathSuccess then return end
                    if type(length) ~= 'number' or not (length >= 0 and length < math.huge) then
                        return 'ZOMBIE_NAV_LENGTH_UNAVAILABLE'
                    end
                    local current = player and binding.Player == player or pointId and binding.PointId == pointId
                    if length < shortest or (length == shortest and current and not previous) then
                        shortest, previous = length, current
                        target = {Player = player, PlayerKey = key, PointId = pointId, Destination = to}
                    end
                end
                for _, key in ipairs(keys) do
                    local player = players[key]
                    local err = consider(player:GetNavAgentLocation(), player, key)
                    if err then return false, err end
                end
                for _, entry in ipairs(plan.Windows) do
                    if entry.Actor.Enabled and entry.Window.Exterior(from) then
                        local clear = barricade:IsPassable(entry.PointId)
                        local goal = clear and entry.Vault.Geometry.Outside or entry.BoardApproach
                        local err = consider(goal, nil, nil, entry.PointId)
                        if err then return false, err end
                    end
                end
                applyTarget(actor, binding, target, controller, plan.WindowStopRadius)
                binding.RepathAt = now + plan.RepathSeconds
            end
        end
    end
    return true
end

-- 收集当前可攻击木板或进入翻越队列的活体僵尸。
function Adapter.CollectBoardContacts(barricade, actors, assault, dying, targeting, vaults)
    assert(type(barricade) == 'table', 'MISSING_BARRICADE')
    assert(type(actors) == 'table', 'MISSING_ACTORS')
    assert(type(assault) == 'table', 'MISSING_ASSAULT')
    local skip = dying or {}
    local contacts = {}
    for _, window in ipairs(barricade.List) do
        local range = assault:Range(window.PointId)
        local actor = window.Actor
        local geometry, reason = windowGeometry(actor, window.PointId)
        if not geometry then return nil, reason end
        local passable = #window.Boards == 0
        local vaultPlan = vaults and vaults[window.PointId]
        local boardAnchor = vaultPlan and {X = geometry.Board.X, Y = geometry.Board.Y, Z = vaultPlan.Geometry.Outside.Z}
        local found = {}
        for enemyId, actor in pairs(actors) do
            -- A zombie already queued as dead this frame is a corpse even if
            -- the engine still reports it alive, so it gets no last hit.
            local binding = bindings[actor]
            if not skip[enemyId] and (not targeting or binding and not binding.Vault
                and binding.PointId == window.PointId)
                and KismetSystemLibrary.IsValid(actor)
                and UGCGenericCharacterSystem.IsAlive(actor) then
                local at = actor:K2_GetActorLocation()
                local swing = assault.Swings[enemyId]
                local continuing = not passable and swing and swing.PointId == window.PointId
                    and binding and boardAttackActive(binding)
                -- 使用导航的停步点限制起手，避免僵尸还没走近就开始挥爪。
                local attackAnchor = targeting and targeting.BoardApproaches[window.PointId] or boardAnchor
                local attackRadius = targeting and targeting.WindowStopRadius or range
                if continuing or (at and geometry.Exterior(at) and vaultPlan and
                    ((passable and nearAnchor(actor, vaultPlan.Geometry.Outside, vaultPlan.StartRadius, vaultPlan.FootTolerance))
                        or (not passable and nearAnchor(actor, attackAnchor, attackRadius, vaultPlan.FootTolerance)))) then
                    found[#found + 1] = enemyId
                end
            end
        end
        if #found > 0 then
            -- Deterministic order so the same tick always picks the same lead
            -- attacker for a climb, regardless of table iteration order.
            table.sort(found)
            contacts[#contacts + 1] = {PointId = window.PointId, EnemyIds = found}
        end
    end
    return contacts
end

return Adapter
