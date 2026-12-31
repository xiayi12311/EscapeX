-- 本文件遵循 EscapeX 项目的授权约定。
-- 最终 Boss 一阶段「西服班主任」的服务端战斗驱动：暂停原行为树后按固定节拍统一调度
-- 索敌、追击移动、挥击/飞扑/疯狂连击三技能，并通过 Boss 蓝图广播动作与特效表现。
-- 仅服务端运行；所有数值与资源路径来自 BossDualPhaseConfig，不在本文件硬编码。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.BossDualPhaseConfig')
local GMState = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMPlayerState')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')

local Combat = {}

local PhaseKey = 'Phase1'
local PauseReason = 'BossPhase1Combat'
local LogPrefix = '[BossPhase1Combat] '
local WalkingState = 'PawnState.Movement.Walking'
local IdleState = 'PawnState.Movement.Idle'
local BattleState = 'PawnState.Action.Battle'
local Epsilon = 0.001

-- 以 Boss Actor 为弱键保存运行状态，保证 Actor 销毁后可自动回收。
local states = setmetatable({}, {__mode = 'k'})

-- 判断引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的诊断日志，便于服务端日志快速检索。
local function log(message)
    ugcprint(LogPrefix .. tostring(message))
end

-- 读取服务端世界时钟（秒）；时钟不可用时记录错误并返回 nil，避免时间静默归零。
local function currentTime(boss)
    local now = UGCGameSystem.GetTimeSeconds(boss)
    if type(now) ~= 'number' or now ~= now or now == math.huge or now == -math.huge then
        log('ERROR: server clock unavailable')
        return nil
    end
    return now
end

-- 计算两个三维坐标点的水平（X/Y 平面）距离，忽略地形高度差。
local function horizontalDistance(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

-- 计算点 P 到水平线段 AB 的最短距离，用于飞扑沿途命中判定。
local function distanceToSegment2D(px, py, ax, ay, bx, by)
    local vx, vy = bx - ax, by - ay
    local wx, wy = px - ax, py - ay
    local len2 = vx * vx + vy * vy
    local t = 0
    if len2 > 0 then
        t = math.max(0, math.min(1, (wx * vx + wy * vy) / len2))
    end
    local cx, cy = ax + vx * t, ay + vy * t
    local dx, dy = px - cx, py - cy
    return math.sqrt(dx * dx + dy * dy)
end

-- 二维反正切（避免依赖不同 Lua 版本是否提供 math.atan2）。
local function atan2(y, x)
    if x > 0 then
        return math.atan(y / x)
    elseif x < 0 and y >= 0 then
        return math.atan(y / x) + math.pi
    elseif x < 0 then
        return math.atan(y / x) - math.pi
    elseif y > 0 then
        return math.pi * 0.5
    elseif y < 0 then
        return -math.pi * 0.5
    end
    return 0
end

-- 校验并拷贝操场安全包围盒；支持 nil（不钳制），非法配置直接断言暴露。
local function normalizeBounds(bounds)
    if bounds == nil then return nil end
    assert(type(bounds) == 'table', '[BossPhase1Combat] playgroundBounds must be a table')
    local copy = {}
    for _, key in ipairs({'MinX', 'MaxX', 'MinY', 'MaxY', 'MinZ', 'MaxZ'}) do
        local value = bounds[key]
        assert(type(value) == 'number' and value == value and value < math.huge and value > -math.huge,
            '[BossPhase1Combat] invalid playground bounds field: ' .. key)
        copy[key] = value
    end
    assert(copy.MinX <= copy.MaxX and copy.MinY <= copy.MaxY and copy.MinZ <= copy.MaxZ,
        '[BossPhase1Combat] playground bounds min exceeds max')
    return copy
end

-- 判断坐标是否位于操场安全包围盒内；未提供边界时视为全部在操场内。
local function isInsideBounds(position, bounds)
    if not bounds then return true end
    return position.X >= bounds.MinX and position.X <= bounds.MaxX
        and position.Y >= bounds.MinY and position.Y <= bounds.MaxY
        and position.Z >= bounds.MinZ and position.Z <= bounds.MaxZ
end

-- 将目标坐标钳制在操场安全包围盒内，防止移动与突进越过围栏。
local function clampPointToBounds(point, bounds)
    if not bounds then
        return {X = point.X, Y = point.Y, Z = point.Z}
    end
    return {
        X = math.max(bounds.MinX, math.min(bounds.MaxX, point.X)),
        Y = math.max(bounds.MinY, math.min(bounds.MaxY, point.Y)),
        Z = math.max(bounds.MinZ, math.min(bounds.MaxZ, point.Z)),
    }
end

-- 计算从 from 指向 to 的水平单位方向；目标重合时退回 Boss 当前朝向。
local function aimToward(from, to, boss)
    local dx, dy = to.X - from.X, to.Y - from.Y
    local length = math.sqrt(dx * dx + dy * dy)
    if length > Epsilon then
        return dx / length, dy / length
    end
    local forward = boss:GetActorForwardVector()
    local fLen = math.sqrt(forward.X * forward.X + forward.Y * forward.Y)
    if fLen > Epsilon then
        return forward.X / fLen, forward.Y / fLen
    end
    return 1, 0
end

-- 让 Boss 面向指定水平方向，仅影响表现朝向；伤害判定使用独立保存的瞄准方向。
local function faceDirection(boss, aimX, aimY)
    if not valid(boss) then return end
    local yaw = math.deg(atan2(aimY, aimX))
    local facing = {Pitch = 0, Yaw = yaw, Roll = 0}
    local controller = boss:GetController()
    if valid(controller) then
        controller:SetControlRotation(facing)
    end
    boss:K2_SetActorRotation(facing, false)
end

-- 判断玩家 Pawn 是否为可受击目标：存活、未退局、未被 GM 隐身且生命值大于 0。
local function isAlivePlayerPawn(pawn)
    if not valid(pawn) then return false end
    local key = UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn)
    if type(key) ~= 'number' or key < 0 then return false end
    if UGCPlayerStateSystem.IsExit(key) then return false end
    if not UGCPlayerStateSystem.IsAlive(key) then return false end
    if GMState.IsInvisible(pawn) then return false end
    local health = UGCAttributeSystem.GetGameAttributeValue(pawn, 'Health')
    return type(health) == 'number' and health > 0
end

-- 收集当前所有在线、存活、未退局且未被 GM 隐身的玩家条目。
local function collectAlivePlayers()
    local list = {}
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(key) == 'number' and key >= 0 and not UGCPlayerStateSystem.IsExit(key) then
                local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
                if isAlivePlayerPawn(pawn) then
                    list[#list + 1] = {Key = key, Pawn = pawn}
                end
            end
        end
    end
    return list
end

-- 判断已选目标条目是否仍然有效。
local function entryStillValid(entry)
    return entry ~= nil and valid(entry.Pawn) and isAlivePlayerPawn(entry.Pawn)
end

-- 在追击范围内选择最近的有效玩家；有操场内玩家时优先选择操场内目标。
local function selectTarget(state)
    local boss = state.boss
    local origin = boss:K2_GetActorLocation()
    local phase = Config.Phase1
    local bestInside, bestInsideDist
    local bestAny, bestAnyDist
    for _, entry in ipairs(collectAlivePlayers()) do
        local position = entry.Pawn:K2_GetActorLocation()
        local distance = horizontalDistance(origin, position)
        if distance <= phase.ChaseRange then
            if not bestAny or distance < bestAnyDist then
                bestAny, bestAnyDist = entry, distance
            end
            if isInsideBounds(position, state.bounds) and (not bestInside or distance < bestInsideDist) then
                bestInside, bestInsideDist = entry, distance
            end
        end
    end
    return bestInside or bestAny
end

-- 返回当前仍然存活的仇恨目标 Pawn，用于连击各段开始时刷新瞄准方向。
local function currentTargetPawn(state)
    local entry = state.target
    if entry and entryStillValid(entry) then
        return entry.Pawn
    end
    return nil
end

-- 进入脚本寻路行走状态：行为树被暂停后需手动压制 Idle 并进入 Walking，避免滑步。
local function startWalking(state)
    if state.walkOwned then return end
    local boss = state.boss
    if not valid(boss) then return end
    UGCPersistEffectSystem.SetDynamicStateDisabled(boss, IdleState, true)
    local owned = UGCPersistEffectSystem.EnterDynamicState(boss, WalkingState)
    if owned then
        state.walkOwned = true
    else
        UGCPersistEffectSystem.SetDynamicStateDisabled(boss, IdleState, false)
        log('ERROR: cannot enter Walking state: ' .. tostring(KismetSystemLibrary.GetObjectName(boss)))
    end
end

-- 结束脚本寻路行走状态：退出 Walking、恢复 Idle 可用并补回 Idle 待机状态。
local function stopWalking(state)
    if not state.walkOwned then return end
    state.walkOwned = false
    local boss = state.boss
    if not valid(boss) then return end
    UGCPersistEffectSystem.LeaveDynamicState(boss, WalkingState)
    UGCPersistEffectSystem.SetDynamicStateDisabled(boss, IdleState, false)
    if UGCGenericCharacterSystem.IsAlive(boss) and not UGCPersistEffectSystem.HasDynamicState(boss, IdleState) then
        UGCPersistEffectSystem.EnterDynamicState(boss, IdleState)
    end
end

-- 立即停止 Boss 的寻路与移动组件，使施法或收招期间原地不动。
local function stopBossMovement(boss)
    if not valid(boss) then return end
    UGCGenericCharacterSystem.StopMove(boss)
    local controller = boss:GetController()
    if valid(controller) then
        controller:StopMovement()
    end
    if valid(boss.CharacterMovement) then
        boss.CharacterMovement:StopMovementImmediately()
    end
end

-- 停止追击并退出行走状态；技能开始、目标丢失与收尾清理共用。
local function stopChase(state)
    stopBossMovement(state.boss)
    stopWalking(state)
    state.moving = false
end

-- 调用 Boss 蓝图提供的 Multicast 广播接口播放技能动作与特效。
local function broadcastAction(state, montagePath, playRate, effectPath, effectLocation)
    local boss = state.boss
    if not valid(boss) then return end
    if type(boss.BroadcastPhase1Action) ~= 'function' then
        log('ERROR: boss has no BroadcastPhase1Action method')
        return
    end
    boss:BroadcastPhase1Action(montagePath, playRate, effectPath, effectLocation)
end

-- 对单个目标结算一次服务端伤害；调用方负责在调用前写入本段已命中集合防止重复结算。
local function dealDamage(boss, targetPawn, damage)
    if not valid(boss) or not valid(targetPawn) then return end
    UGCGameSystem.ApplyDamage(targetPawn, damage, boss:GetController(), boss, {})
end

-- 对指定方向扇形范围内的有效玩家结算一次伤害，每名玩家在本段内最多命中一次。
local function applyFanDamage(state, aimX, aimY, radius, halfAngleDeg, damage, hitSet)
    local boss = state.boss
    if not valid(boss) then return end
    local origin = boss:K2_GetActorLocation()
    local cosHalf = math.cos(math.rad(halfAngleDeg))
    for _, entry in ipairs(collectAlivePlayers()) do
        if not hitSet[entry.Key] then
            local position = entry.Pawn:K2_GetActorLocation()
            local dx, dy = position.X - origin.X, position.Y - origin.Y
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance <= radius then
                local inCone = distance <= Epsilon
                    or ((dx * aimX + dy * aimY) / distance) >= (cosHalf - 1e-6)
                if inCone then
                    hitSet[entry.Key] = true
                    dealDamage(boss, entry.Pawn, damage)
                end
            end
        end
    end
end

-- 对以 Boss 为圆心的圆形范围内的有效玩家结算一次伤害，每名玩家在本段内最多命中一次。
local function applyCircleDamage(state, radius, damage, hitSet)
    local boss = state.boss
    if not valid(boss) then return end
    local origin = boss:K2_GetActorLocation()
    for _, entry in ipairs(collectAlivePlayers()) do
        if not hitSet[entry.Key] then
            local position = entry.Pawn:K2_GetActorLocation()
            if horizontalDistance(origin, position) <= radius then
                hitSet[entry.Key] = true
                dealDamage(boss, entry.Pawn, damage)
            end
        end
    end
end

-- 对飞扑本帧位移线段经过 HitRadius 内的有效玩家结算伤害，每名玩家整次突进最多命中一次。
local function applyPounceDamage(state, action, fromLoc, toLoc, hitRadius, damage)
    local boss = state.boss
    if not valid(boss) then return end
    for _, entry in ipairs(collectAlivePlayers()) do
        if not action.HitSet[entry.Key] then
            local position = entry.Pawn:K2_GetActorLocation()
            local distance = distanceToSegment2D(position.X, position.Y,
                fromLoc.X, fromLoc.Y, toLoc.X, toLoc.Y)
            if distance <= hitRadius then
                action.HitSet[entry.Key] = true
                dealDamage(boss, entry.Pawn, damage)
            end
        end
    end
end

-- 沿指定方向以 Sweep 方式移动一小段距离，返回实际水平位移与是否被阻挡。
-- 用于疯狂连击各段的垫步与每帧位移；钳制在操场边界内。
local function sweepMoveAlongAim(state, aimX, aimY, distance)
    local boss = state.boss
    if not valid(boss) or distance <= 0 then return 0, false end
    local oldLoc = boss:K2_GetActorLocation()
    local desired = {
        X = oldLoc.X + aimX * distance,
        Y = oldLoc.Y + aimY * distance,
        Z = oldLoc.Z,
    }
    if state.bounds then
        desired = clampPointToBounds(desired, state.bounds)
    end
    local planned = horizontalDistance(oldLoc, desired)
    if planned <= Epsilon then
        return 0, true
    end
    -- bSweep = true 防止位移穿过墙体或围栏；bTeleport = false 保持物理连续。
    boss:K2_SetActorLocation(desired, true, {}, false)
    local actual = boss:K2_GetActorLocation()
    local moved = horizontalDistance(oldLoc, actual)
    return moved, moved < planned - 0.5
end

-- ---------------------------------------------------------------- 技能：挥击

-- 启动挥击：锁定当前瞄准方向、停止移动并广播攻击蒙太奇。
local function startSwipe(state, now, targetPawn)
    local cfg = state.skills.Swipe
    local boss = state.boss
    local bossLoc = boss:K2_GetActorLocation()
    local aimX, aimY = aimToward(bossLoc, targetPawn:K2_GetActorLocation(), boss)
    stopChase(state)
    state.action = {
        Kind = 'Swipe',
        StartAt = now,
        AimX = aimX,
        AimY = aimY,
        HitDone = false,
        HitSet = {},
    }
    state.cooldowns.Swipe = now + cfg.Cooldown
    faceDirection(boss, aimX, aimY)
    broadcastAction(state, cfg.AnimPath or cfg.MontagePath, cfg.PlayRate, nil, nil)
end

-- 推进挥击时间轴：到达 HitTime 结算一次前方扇形伤害，到达 Duration 结束技能。
local function tickSwipe(state, now)
    local action = state.action
    local cfg = state.skills.Swipe
    local elapsed = now - action.StartAt
    if not action.HitDone and elapsed >= cfg.HitTime then
        action.HitDone = true
        applyFanDamage(state, action.AimX, action.AimY, cfg.Radius, cfg.HalfAngleDeg, cfg.Damage, action.HitSet)
    end
    if elapsed >= cfg.Duration then
        state.action = nil
        state.nextRepathAt = 0
    end
end

-- ---------------------------------------------------------------- 技能：疯狂连击

-- 启动疯狂连击：锁定初始瞄准方向并登记冷却，各段动作由 tickFrenzyCombo 按时间轴触发。
local function startFrenzyCombo(state, now, targetPawn)
    local cfg = state.skills.FrenzyCombo
    local boss = state.boss
    local bossLoc = boss:K2_GetActorLocation()
    local aimX, aimY = aimToward(bossLoc, targetPawn:K2_GetActorLocation(), boss)
    stopChase(state)
    state.action = {
        Kind = 'FrenzyCombo',
        StartAt = now,
        AimX = aimX,
        AimY = aimY,
        StepStates = {},
        RecoveryStarted = false,
    }
    state.cooldowns.FrenzyCombo = now + cfg.Cooldown
    faceDirection(boss, aimX, aimY)
end

-- 推进疯狂连击：按时间轴启动各段蒙太奇、垫步、判定伤害，全部段落后进入收招停顿。
local function tickFrenzyCombo(state, now)
    local action = state.action
    local cfg = state.skills.FrenzyCombo
    local boss = state.boss
    local elapsed = now - action.StartAt

    for index, step in ipairs(cfg.Steps) do
        local stepState = action.StepStates[index]
        if not stepState then
            stepState = {LungeApplied = 0, HitSet = {}}
            action.StepStates[index] = stepState
        end
        -- 到达该段起始时刻：刷新面向、广播该段蒙太奇与可选特效。
        if not stepState.Started and elapsed >= step.Start then
            stepState.Started = true
            local targetPawn = currentTargetPawn(state)
            if targetPawn then
                local aimX, aimY = aimToward(boss:K2_GetActorLocation(), targetPawn:K2_GetActorLocation(), boss)
                action.AimX, action.AimY = aimX, aimY
                faceDirection(boss, aimX, aimY)
            end
            stepState.AimX, stepState.AimY = action.AimX, action.AimY
            local effectLocation = nil
            if type(step.EffectPath) == 'string' and step.EffectPath ~= '' then
                effectLocation = boss:K2_GetActorLocation()
            end
            broadcastAction(state, step.AnimPath or step.MontagePath, step.PlayRate, step.EffectPath, effectLocation)
        end

        if stepState.Started then
            -- 在 [Start, Hit] 内按进度把 LungeDistance 分帧 Sweep 出去，起手阶段前压而不瞬移。
            if not stepState.LungeDone then
                local span = step.Hit - step.Start
                if span <= 0 then span = Epsilon end
                local progress = math.max(0, math.min(1, (elapsed - step.Start) / span))
                local lungeTotal = tonumber(step.LungeDistance) or 0
                local desired = lungeTotal * progress
                local delta = desired - stepState.LungeApplied
                if delta > Epsilon then
                    local moved, blocked = sweepMoveAlongAim(state, stepState.AimX, stepState.AimY, delta)
                    stepState.LungeApplied = stepState.LungeApplied + moved
                    if blocked then stepState.LungeDone = true end
                end
                if progress >= 1 then stepState.LungeDone = true end
            end

            -- 到达该段命中时刻：按扇形或圆形范围结算一次伤害。
            if not stepState.HitDone and elapsed >= step.Hit then
                stepState.HitDone = true
                if step.Kind == 'Fan' then
                    applyFanDamage(state, stepState.AimX, stepState.AimY,
                        step.Radius, step.HalfAngleDeg, step.Damage, stepState.HitSet)
                elseif step.Kind == 'Circle' then
                    applyCircleDamage(state, step.Radius, step.Damage, stepState.HitSet)
                else
                    log('ERROR: unknown FrenzyCombo step kind: ' .. tostring(step.Kind))
                end
            end
        end
    end

    if elapsed >= cfg.TotalDuration and not action.RecoveryStarted then
        action.RecoveryStarted = true
    end
    if elapsed >= cfg.TotalDuration + cfg.RecoverySeconds then
        state.action = nil
        state.nextRepathAt = 0
    end
end

-- ---------------------------------------------------------------- 技能：飞扑

-- 进入飞扑收招停顿阶段，按 RecoverySeconds 静立后再恢复追击。
local function enterPounceRecovery(state, now, reason)
    local action = state.action
    action.Phase = 'Recovery'
    action.RecoveryEndsAt = now + state.skills.Pounce.RecoverySeconds
    stopChase(state)
    if reason == 'blocked' or reason == 'boundary' then
        if valid(state.boss) then
            Sfx.PlayAtLocationAll(state.boss, 'S_Stun', state.boss:K2_GetActorLocation())
        end
        log(string.format('pounce rush ended early reason=%s', tostring(reason)))
    end
end

-- 启动飞扑：停止移动、锁定水平突进方向并广播蓄力蒙太奇与预警特效。
local function startPounce(state, now, targetPawn)
    local cfg = state.skills.Pounce
    local boss = state.boss
    local bossLoc = boss:K2_GetActorLocation()
    local aimX, aimY = aimToward(bossLoc, targetPawn:K2_GetActorLocation(), boss)
    stopChase(state)
    state.action = {
        Kind = 'Pounce',
        StartAt = now,
        AimX = aimX,
        AimY = aimY,
        Phase = 'Windup',
        HitSet = {},
    }
    state.cooldowns.Pounce = now + cfg.Cooldown
    faceDirection(boss, aimX, aimY)
    Sfx.PlayAtLocationAll(boss, 'S_Rush', bossLoc)
    broadcastAction(state, cfg.WindupAnimPath or cfg.WindupMontagePath, cfg.WindupPlayRate, cfg.WindupEffectPath, bossLoc)
end

-- 推进飞扑时间轴：蓄力 → 沿锁定方向 Sweep 突进并沿途判定 → 收招停顿。
local function tickPounce(state, now, dt)
    local action = state.action
    local cfg = state.skills.Pounce
    local boss = state.boss
    local elapsed = now - action.StartAt

    if action.Phase == 'Windup' then
        if elapsed >= cfg.WindupSeconds then
            action.Phase = 'Rush'
            -- 突进动画开始播放；移动在后续节拍中逐帧推进。
            broadcastAction(state, cfg.RushAnimPath or cfg.RushMontagePath, cfg.RushPlayRate, nil, nil)
        end
        return
    end

    if action.Phase == 'Rush' then
        -- 每帧步进距离按当前节拍间隔与 RushSpeed 计算，并受 TickSeconds 上限约束。
        local stepDistance = cfg.RushSpeed * dt
        if stepDistance > 0 then
            local oldLoc = boss:K2_GetActorLocation()
            local desired = {
                X = oldLoc.X + action.AimX * stepDistance,
                Y = oldLoc.Y + action.AimY * stepDistance,
                Z = oldLoc.Z,
            }
            if state.bounds then
                desired = clampPointToBounds(desired, state.bounds)
            end
            local planned = horizontalDistance(oldLoc, desired)
            if planned <= Epsilon then
                enterPounceRecovery(state, now, 'boundary')
                return
            end
            -- bSweep = true 防穿墙；到达操场边界或撞障碍时实际位移会小于预期。
            boss:K2_SetActorLocation(desired, true, {}, false)
            local actual = boss:K2_GetActorLocation()
            local moved = horizontalDistance(oldLoc, actual)
            applyPounceDamage(state, action, oldLoc, actual, cfg.HitRadius, cfg.Damage)
            local blockedRatio = tonumber(cfg.BlockedProgressRatio)
            assert(blockedRatio and blockedRatio > 0 and blockedRatio <= 1,
                '[BossPhase1Combat] invalid Pounce.BlockedProgressRatio')
            if moved < planned * blockedRatio then
                enterPounceRecovery(state, now, 'blocked')
                return
            end
        end
        if elapsed >= cfg.WindupSeconds + cfg.RushSeconds then
            enterPounceRecovery(state, now, 'complete')
        end
        return
    end

    if action.Phase == 'Recovery' then
        if now >= action.RecoveryEndsAt then
            state.action = nil
            state.nextRepathAt = 0
        end
    end
end

-- ---------------------------------------------------------------- 调度

-- 按优先级选招：飞扑（中远距）> 疯狂连击（近距）> 挥击（近距）；冷却或距离不满足则跳过。
local function tryStartSkill(state, now, distance, targetPawn)
    local skills = state.skills
    local function usable(key)
        local cfg = skills[key]
        if not cfg then return false end
        local readyAt = state.cooldowns[key] or 0
        return now >= readyAt and distance >= cfg.MinRange and distance <= cfg.MaxRange
    end
    if usable('Pounce') then
        startPounce(state, now, targetPawn)
        return true
    end
    if usable('FrenzyCombo') then
        startFrenzyCombo(state, now, targetPawn)
        -- 第 0 段 Start 为 0，创建后立即刷新一次时间轴以当场启动首段动画。
        tickFrenzyCombo(state, now)
        return true
    end
    if usable('Swipe') then
        startSwipe(state, now, targetPawn)
        return true
    end
    return false
end

-- 非施法阶段以 110% 移速沿导航追击目标，按 RepathSeconds 节流重发 MoveTo。
local function chaseTarget(state, now, boss, targetPawn, distance)
    local phase = Config.Phase1
    if distance <= phase.MoveStopRadius then
        if state.moving then
            stopChase(state)
        end
        return
    end
    if state.nextRepathAt and now < state.nextRepathAt then return end
    UGCGenericCharacterSystem.SetMaxSpeed(boss, state.moveSpeed, 0)
    UGCGenericCharacterSystem.MoveTo(boss, targetPawn:K2_GetActorLocation(), phase.MoveStopRadius)
    startWalking(state)
    state.moving = true
    state.nextRepathAt = now + phase.RepathSeconds
end

-- 按当前技能类型推进其时间轴。
local function tickAction(state, now, dt)
    local action = state.action
    if action.Kind == 'Swipe' then
        tickSwipe(state, now)
    elseif action.Kind == 'Pounce' then
        tickPounce(state, now, dt)
    elseif action.Kind == 'FrenzyCombo' then
        tickFrenzyCombo(state, now)
    else
        log('ERROR: unknown action kind: ' .. tostring(action.Kind))
        state.action = nil
    end
end

-- 清理单个运行状态的定时器、移动与行走状态，保证死亡/销毁/重置后零残留回调。
local function cleanupState(boss, state)
    if not state then return end
    if state.timer then
        UGCTimerUtility.RemoveLuaTimer(state.timer)
        state.timer = nil
    end
    if states[boss] == state then
        states[boss] = nil
    end
    if valid(boss) then
        UGCGenericCharacterSystem.StopMove(boss)
        local controller = boss:GetController()
        if valid(controller) then
            controller:StopMovement()
        end
        if valid(boss.CharacterMovement) then
            boss.CharacterMovement:StopMovementImmediately()
        end
    end
    stopWalking(state)
    if state.battleOwned then
        state.battleOwned = false
        if valid(boss) then
            UGCPersistEffectSystem.LeaveDynamicState(boss, BattleState)
        end
    end
    state.action = nil
    state.target = nil
    state.targetKey = nil
    state.moving = false
    state.cooldowns = {}
end

-- 固定节拍主循环：校验存活与目标刷新，再推进当前技能或追击/选招。
local function tick(boss, state)
    if states[boss] ~= state then return end
    if not valid(boss) or not UGCGenericCharacterSystem.IsAlive(boss) then
        cleanupState(boss, state)
        return
    end
    local now = currentTime(boss)
    if not now then return end

    -- 实际节拍差受 TickSeconds 上限约束，防止卡顿后单帧移动距离过大。
    local tickSeconds = Config.Phase1.TickSeconds
    local dt = state.lastTickAt and (now - state.lastTickAt) or tickSeconds
    if dt < 0 then
        dt = 0
    elseif dt > tickSeconds then
        dt = tickSeconds
    end
    state.lastTickAt = now

    -- 按 TargetRefreshSeconds 刷新仇恨目标；目标失效时立即重选。
    if now >= state.nextTargetAt or not entryStillValid(state.target) then
        state.target = selectTarget(state)
        state.targetKey = state.target and state.target.Key or nil
        state.nextTargetAt = now + Config.Phase1.TargetRefreshSeconds
    end

    if state.action then
        tickAction(state, now, dt)
        return
    end

    local target = state.target
    if not entryStillValid(target) then
        if state.moving then
            stopChase(state)
        end
        return
    end

    local targetPawn = target.Pawn
    local bossLoc = boss:K2_GetActorLocation()
    local targetLoc = targetPawn:K2_GetActorLocation()
    local distance = horizontalDistance(bossLoc, targetLoc)
    if tryStartSkill(state, now, distance, targetPawn) then
        return
    end
    chaseTarget(state, now, boss, targetPawn, distance)
end

-- 服务端启动一阶段战斗驱动：暂停原行为树、设置 110% 移速并开始固定节拍调度。
-- 参数 playgroundBounds 可选，使用 DefenseCatalog 的 Bounds 结构（MinX/MaxX/MinY/MaxY/MinZ/MaxZ）。
function Combat.Start(boss, playgroundBounds)
    if not valid(boss) then
        log('ERROR: Start called with invalid boss')
        return false
    end
    if not boss:HasAuthority() then
        log('ERROR: Start must run on server authority')
        return false
    end
    local now = currentTime(boss)
    if not now then return false end

    -- 防止重复启动导致两个定时器同时驱动同一个 Boss。
    if states[boss] then
        Combat.Stop(boss)
    end

    local bounds = normalizeBounds(playgroundBounds)
    local speed = Config.SpeedForPhase(PhaseKey)
    local phase = Config.Phase1
    -- 暂停行为树，避免其自动追击/施法与脚本调度冲突；进入战斗动态态以启用战斗奔跑步态（TeacherBattlewalk）。
    UGCGenericCharacterSystem.PauseBehavior(boss, PauseReason)
    UGCGenericCharacterSystem.SetMaxSpeed(boss, speed, 0)
    stopBossMovement(boss)
    local battleOwned = UGCPersistEffectSystem.EnterDynamicState(boss, BattleState) and true or false

    local state = {
        boss = boss,
        bounds = bounds,
        skills = phase.Skills,
        moveSpeed = speed,
        target = nil,
        targetKey = nil,
        nextTargetAt = now,
        nextRepathAt = 0,
        lastTickAt = now,
        moving = false,
        walkOwned = false,
        battleOwned = battleOwned,
        action = nil,
        cooldowns = {Swipe = 0, Pounce = 0, FrenzyCombo = 0},
    }
    states[boss] = state
    state.timer = UGCTimerUtility.CreateLuaTimer(phase.TickSeconds, function()
        tick(boss, state)
    end, true, 'EscapeX.BossPhase1Combat')
    log(string.format('started speed=%.1f bounds=%s', speed, bounds and 'clamped' or 'none'))
    return true
end

-- 停止一阶段战斗驱动并清空状态；可重复调用，死亡/销毁/重置路径共用。
function Combat.Stop(boss)
    local state = boss and states[boss]
    if not state then return false end
    cleanupState(boss, state)
    return true
end

return Combat
