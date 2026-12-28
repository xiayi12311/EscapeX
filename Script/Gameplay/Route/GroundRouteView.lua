-- EscapeX 项目源码。客户端地面流动引导线渲染器，复刻 NightClincX 医院地面箭头绘制逻辑。
-- 仅在本地玩家控制器上运行，使用无碰撞 Actor 池沿服务端同步的折线点持续流动绘制。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Route.GroundRouteConfig')
local Visual = Config.Visual

local View = {}
local states = setmetatable({}, {__mode = 'k'})

-- 校验引擎对象是否仍有效，避免销毁后继续访问导致崩溃。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 计算两段折线夹角余弦；直行为 1，折返为 -1，用于判断是否收缩拐角箭头尾部。
local function turnCos(a, b, c)
    if not c then return 1 end
    local ax, ay, az = b.X - a.X, b.Y - a.Y, b.Z - a.Z
    local bx, by, bz = c.X - b.X, c.Y - b.Y, c.Z - b.Z
    local la = math.sqrt(ax * ax + ay * ay + az * az)
    local lb = math.sqrt(bx * bx + by * by + bz * bz)
    if la < 1 or lb < 1 then return 1 end
    return (ax * bx + ay * by + az * bz) / (la * lb)
end

-- 销毁本客户端持有的全部本地箭头标记 Actor。
local function clearMarkers(state)
    for _, marker in ipairs(state.Markers) do
        if valid(marker) then marker:K2_DestroyActor() end
    end
    state.Markers = {}
end

-- 隐藏当前多余或暂不可见的箭头，避免开场播片期间反复销毁与重建。
local function hideMarkersFrom(state, startIndex)
    for index = startIndex, #state.Markers do
        local marker = state.Markers[index]
        if valid(marker) then marker:SetActorHiddenInGame(true) end
    end
end

-- 开场说明图或开场过场动画播放期间暂缓显示箭头，结束后自动显形。
local function isOpeningSuppressed(pc)
    return pc.OpeningGuide ~= nil or valid(pc.StartSequencePlayer)
end

-- 按序号复用或生成单个本地箭头标记，并更新其世界位置、朝向与长度缩放。
local function drawMark(state, pc, index, location, rotation, length)
    local marker = state.Markers[index]
    if not valid(marker) then
        if not valid(state.MarkerClass) then
            state.MarkerClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Config.MarkerClassPath))
        end
        assert(valid(state.MarkerClass), '[GroundRoute] 箭头标记蓝图加载失败: ' .. Config.MarkerClassPath)
        marker = UGCActorComponentUtility.SpawnActor(pc, state.MarkerClass, location, rotation,
            {X = length / 100, Y = Visual.MarkScaleY, Z = Visual.MarkScaleZ}, pc)
        assert(valid(marker), '[GroundRoute] 本地箭头标记生成失败')
        state.Markers[index] = marker
    end
    marker:K2_SetActorLocation(location)
    marker:K2_SetActorRotation(rotation)
    marker:SetActorScale3D({X = length / 100, Y = Visual.MarkScaleY, Z = Visual.MarkScaleZ})
    marker:SetActorHiddenInGame(false)
end

-- 沿服务端下发的折线点均匀排布流动箭头，并根据时间推进相位。
local function drawPath(state, pc, points, now)
    local offset, count = 0, 0
    local nextMark = (now * Visual.FlowSpeed) % Visual.Spacing
    for index = 2, #points do
        local a, b = points[index - 1], points[index]
        local dx, dy, dz = b.X - a.X, b.Y - a.Y, b.Z - a.Z
        local length = math.sqrt(dx * dx + dy * dy + dz * dz)
        if length > 1 then
            local rotation = KismetMathLibrary.FindLookAtRotation(a, b)
            local tail = turnCos(a, b, points[index + 1]) < Visual.CornerAngleCos and Visual.CornerInset or 0
            local usable = math.max(0, length - tail)
            while nextMark < offset + usable and count < Visual.MaxMarks do
                local start = math.max(0, nextMark - offset)
                local markLength = math.min(Visual.MarkLength, usable - start)
                if markLength >= 4 then
                    local t = (start + markLength * 0.5) / length
                    count = count + 1
                    drawMark(state, pc, count,
                        {X = a.X + dx * t, Y = a.Y + dy * t, Z = a.Z + dz * t + Visual.FloorOffsetZ},
                        rotation, markLength)
                end
                nextMark = nextMark + Visual.Spacing
            end
            offset = offset + length
        end
        if count == Visual.MaxMarks then break end
    end
    hideMarkersFrom(state, count + 1)
end

-- 刷新一次本地控制器的地面箭头；无路径、角色死亡或处于开场播片时自动隐藏。
function View.Refresh(pc)
    if UGCGameSystem.IsServer() then return end
    local state = states[pc]
    if not state or not valid(pc) then return end
    local points = pc.GroundGuidePoints
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    if type(points) ~= 'table' or #points < 2 or isOpeningSuppressed(pc)
        or not valid(pawn) or not UGCGenericCharacterSystem.IsAlive(pawn) then
        if #state.Markers > 0 then hideMarkersFrom(state, 1) end
        return
    end
    local now = GameplayStatics.GetTimeSeconds(pc)
    local ok, err = pcall(drawPath, state, pc, points, now)
    if not ok then
        clearMarkers(state)
        ugcprint('[GroundRoute] 客户端渲染失败: ' .. tostring(err))
    end
end

-- 在本地玩家控制器上启动地面引导渲染定时器。专用服务器与非本地控制器直接忽略。
function View.Begin(pc)
    if UGCGameSystem.IsServer() or not valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    if states[pc] then View.End(pc) end
    local state = {Markers = {}, MarkerClass = nil}
    states[pc] = state
    state.Timer = UGCTimerUtility.CreateLuaTimer(Visual.DrawInterval, function()
        View.Refresh(pc)
    end, true, 'EscapeX.GroundRoute.View')
    View.Refresh(pc)
end

-- 停止本地渲染定时器并销毁已生成的箭头标记。
function View.End(pc)
    local state = states[pc]
    if not state then return end
    states[pc] = nil
    if state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer) end
    clearMarkers(state)
end

return View
