-- EscapeX 项目源码。集中管理操场入口空气墙几何信息、玩家入场判定与全员触发条件。
-- 本模块保持纯 Lua 计算，方便服务端防守逻辑、地面引导服务和离线单元测试共用同一套规则。
local Gate = {}

-- 校验数值配置合法，避免错误边界导致误判玩家已在操场内。
local function assertFinite(value, name)
    assert(type(value) == 'number' and value == value and math.abs(value) < math.huge, name)
end

-- 将操场入口空气墙的世界坐标、正前方向量与边界配置组装为只读判定规格。
-- origin 指向入口中心（Cube_2 / PlaygroundBossAirWall），forward 为指向操场内部的单位向量。
function Gate.BuildSpec(origin, forward, config)
    assert(type(origin) == 'table' or type(origin) == 'userdata', 'INVALID_PLAYGROUND_GATE_ORIGIN')
    assert(type(forward) == 'table' or type(forward) == 'userdata', 'INVALID_PLAYGROUND_GATE_FORWARD')
    assert(type(config) == 'table', 'INVALID_PLAYGROUND_GATE_CONFIG')
    local fx, fy = forward.X, forward.Y
    assertFinite(fx, 'INVALID_GATE_FORWARD_X')
    assertFinite(fy, 'INVALID_GATE_FORWARD_Y')
    local length = math.sqrt(fx * fx + fy * fy)
    assert(length > 0.001, 'ZERO_GATE_FORWARD')
    local safeInset = config.SafeInsetDistance
    local guideInset = config.GuideInsetDistance
    assertFinite(safeInset, 'INVALID_PLAYGROUND_SAFE_INSET')
    assertFinite(guideInset, 'INVALID_PLAYGROUND_GUIDE_INSET')
    assert(safeInset >= 0 and guideInset >= safeInset, 'INVALID_PLAYGROUND_INSET_RANGE')
    local bounds = config.Bounds
    assert(type(bounds) == 'table', 'MISSING_PLAYGROUND_BOUNDS')
    for _, key in ipairs({'MinX', 'MaxX', 'MinY', 'MaxY', 'MinZ', 'MaxZ'}) do
        assertFinite(bounds[key], 'INVALID_PLAYGROUND_BOUND_' .. key)
    end
    return {
        Origin = {X = origin.X, Y = origin.Y, Z = origin.Z},
        Forward = {X = fx / length, Y = fy / length, Z = 0},
        SafeInset = safeInset,
        GuideInset = guideInset,
        Bounds = bounds,
    }
end

-- 从关卡中唯一带指定标签的空气墙提取操场入口规格。缺失或重复时返回诊断码，不静默回退。
function Gate.ResolveFromWorld(context, config)
    if not config or not config.PlaygroundGateTag then return nil end
    local walls = UGCActorComponentUtility.GetAllActorsWithTag(context, config.PlaygroundGateTag)
    if type(walls) ~= 'table' or #walls ~= 1 or not KismetSystemLibrary.IsValid(walls[1]) then
        return nil, 'PLAYGROUND_GATE_INVALID'
    end
    local wall = walls[1]
    local origin = wall:K2_GetActorLocation()
    local forward = wall:GetActorForwardVector()
    local ok, spec = pcall(Gate.BuildSpec, origin, forward, config.Playground)
    if not ok then return nil, tostring(spec):gsub('^.-:%d+:%s*', '') end
    spec.Actor = wall
    return spec
end

-- 返回坐标沿入口正前方向量向操场内推进的距离（厘米）；负值表示仍在入口外侧。
function Gate.DepthInside(position, spec)
    if not position or not spec then return -math.huge end
    local dx = position.X - spec.Origin.X
    local dy = position.Y - spec.Origin.Y
    return dx * spec.Forward.X + dy * spec.Forward.Y
end

-- 判断给定世界坐标是否已安全进入操场围栏内，并越过门框安全内缩距离，避免封门时卡住玩家。
function Gate.IsPositionInside(position, spec)
    if not position or not spec then return false end
    local b = spec.Bounds
    if position.X < b.MinX or position.X > b.MaxX
        or position.Y < b.MinY or position.Y > b.MaxY
        or position.Z < b.MinZ or position.Z > b.MaxZ then
        return false
    end
    return Gate.DepthInside(position, spec) >= spec.SafeInset
end

-- 计算操场引导线的目标落点：从入口向操场内部推进 GuideInset，让箭头穿过门口指向场内。
function Gate.GuideTarget(spec)
    assert(spec and spec.Origin and spec.Forward, 'MISSING_PLAYGROUND_SPEC')
    return {
        X = spec.Origin.X + spec.Forward.X * spec.GuideInset,
        Y = spec.Origin.Y + spec.Forward.Y * spec.GuideInset,
        Z = spec.Origin.Z,
    }
end

-- 汇总所有在线存活参战玩家的进场进度，并判断是否满足封门刷 Boss 条件。
-- entries 为数组：每项含 Key 和 Position（可能为空，空坐标视为未进场）。
-- waitingRevive 为 true 时说明仍有队友在做付费复活选择，暂缓触发封门。
function Gate.EvaluateTeam(entries, spec, waitingRevive)
    local total, inside = 0, 0
    local insideKeys = {}
    for _, entry in ipairs(entries or {}) do
        total = total + 1
        if entry.Position and Gate.IsPositionInside(entry.Position, spec) then
            inside = inside + 1
            insideKeys[entry.Key] = true
        end
    end
    local ready = (not waitingRevive) and total > 0 and inside == total
    return {
        Ready = ready,
        InsideCount = inside,
        TotalCount = total,
        InsideKeys = insideKeys,
    }
end

return Gate
