-- 班主任方向箭头的距离分级、视野判定和玩家侦测数据读取。
local M = {
    WHITE = 1,
    YELLOW = 2,
    RED = 3,
}

-- 校验来自引擎或复制字段的数值。
local function finite(value)
    return type(value) == "number"
        and value == value
        and math.abs(value) < math.huge
end

-- 根据距离和侦测状态取得箭头的色阶。
function M.tierFor(distanceCm, detected)
    if detected then
        return M.RED, "red"
    end

    distanceCm = tonumber(distanceCm)
    if not finite(distanceCm) then
        return nil, "invalid"
    end
    if distanceCm <= 1000 then
        return M.YELLOW, "yellow"
    end
    if distanceCm <= 2000 then
        return M.WHITE, "white"
    end
    return nil, "out"
end

-- 从服务端复制的 key:progress 列表中读取本玩家的侦测和锁定状态。
function M.detectionFor(state, playerKey)
    if not state or not finite(playerKey) or playerKey < 0 then return false, false, 0 end
    if tonumber(state.VisionLockedKey) == playerKey then return false, true, 1 end
    for key, value in string.gmatch(state.VisionProgress or '', '([^:,]+):([^,]+)') do
        if tonumber(key) == playerKey then
            local progress = tonumber(value)
            if finite(progress) then return true, false, math.max(0, math.min(1, progress)) end
        end
    end
    return false, false, 0
end

-- 判断目标是否处于指定距离和角度的视野锥内。
function M.insideVision(source, target, forward, maxDistance, fullAngleDegrees)
    maxDistance = tonumber(maxDistance)
    fullAngleDegrees = tonumber(fullAngleDegrees)
    if not (finite(maxDistance) and maxDistance > 0)
        or not (finite(fullAngleDegrees) and fullAngleDegrees > 0 and fullAngleDegrees <= 180)
        or not source
        or not target
        or not forward then
        return false
    end

    local dx = target.X - source.X
    local dy = target.Y - source.Y
    local dz = target.Z - source.Z
    local distanceSquared = dx * dx + dy * dy + dz * dz
    if distanceSquared > maxDistance * maxDistance then
        return false
    end
    if distanceSquared <= 0.000001 then
        return true
    end

    local distance = math.sqrt(distanceSquared)
    local dot = (dx * forward.X + dy * forward.Y + dz * forward.Z) / distance
    dot = math.max(-1, math.min(1, dot))
    local angle = math.deg(math.acos(dot))
    return angle <= fullAngleDegrees * 0.5
end

return M
