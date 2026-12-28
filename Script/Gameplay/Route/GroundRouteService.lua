-- EscapeX 项目源码。服务端地面引导线协调与导航网格寻路服务。
-- 负责按关卡阶段决定每位在线存活玩家的当前引导目标（开局课桌 / 守点后操场），
-- 并通过原生导航网格同步查询路径点复制到对应 UGCPlayerController。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Route.GroundRouteConfig')
local PlaygroundGate = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefensePlaygroundGate')

local Service = {}
local nativeNav

-- 校验引擎对象是否仍有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 计算两点间三维欧氏距离（厘米）。
local function distance3D(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- 获取导航系统类默认对象以调用原生 FindPathToLocationSynchronously。
local function getNativeNavigation()
    if nativeNav == nil then
        local class = UE.LoadClass('/Script/Engine.NavigationSystem')
        nativeNav = valid(class) and UGCObjectUtility.GetClassDefaultObject(class) or false
    end
    return nativeNav
end

-- 从 UE TArray 或 Lua 表统一提取纯坐标点数组，便于网络复制与长度统计。
local function extractPoints(rawPoints)
    local result, totalLength = {}, 0
    if not rawPoints then return result, 0 end
    local count = type(rawPoints.Num) == 'function' and rawPoints:Num() or #rawPoints
    for index = 1, count do
        local point = type(rawPoints.Get) == 'function' and rawPoints:Get(index) or rawPoints[index]
        if point then
            local entry = {X = point.X, Y = point.Y, Z = point.Z}
            local previous = result[#result]
            if previous then totalLength = totalLength + distance3D(previous, entry) end
            result[#result + 1] = entry
        end
    end
    return result, totalLength
end

-- 在服务端 Mannequin 导航网格上查询从起点到终点的完整路径。
-- 仅在完整路径有效时返回折线点；导航尚未构建完成或不可达时返回明确失败原因。
function Service.QueryPath(context, startPos, goalPos, arrivalDistance, pathfindingContext)
    local nav = getNativeNavigation()
    if not nav or not nav.FindPathToLocationSynchronously then
        return nil, false, 'NATIVE_NAV_UNAVAILABLE'
    end
    local extent = Config.Navigation.ProjectionExtent
    local okStart, floorStart = UGCNavigationSystem.ProjectPointToNavigation(context, startPos, extent)
    if not okStart or not floorStart then return nil, false, 'START_OFF_NAVMESH' end
    local okGoal, floorGoal = UGCNavigationSystem.ProjectPointToNavigation(context, goalPos, extent)
    if not okGoal or not floorGoal then return nil, false, 'GOAL_OFF_NAVMESH' end
    if distance3D(startPos, goalPos) <= arrivalDistance then
        return {}, true, 'ARRIVED_DIRECT'
    end
    local path = nav.FindPathToLocationSynchronously(context, floorStart, floorGoal, pathfindingContext, nil)
    if not valid(path) then return nil, false, 'PATH_OBJECT_INVALID' end
    if path.IsValid and not path:IsValid() then return nil, false, 'PATH_INVALID' end
    local partial = path.IsPartial and path:IsPartial() == true
    local points, length = extractPoints(path.PathPoints)
    if #points < 2 then return nil, false, 'PATH_TOO_FEW_POINTS' end
    if partial then return nil, false, 'PATH_PARTIAL' end
    if length <= arrivalDistance and distance3D(startPos, goalPos) <= arrivalDistance then
        return {}, true, 'ARRIVED'
    end
    return points, false, 'OK'
end

-- 按名称缓存地图中最近目标课桌 BP_SearchableDesk3，避免每帧扫描全图。
local function findOpeningDesk(gm, state)
    if valid(state.OpeningDesk) then return state.OpeningDesk end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Config.OpeningDesk.DeskClassPath))
    if not valid(class) then return nil end
    local expected = Config.OpeningDesk.TargetName
    for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(gm, class) or {}) do
        if valid(actor) then
            local name = KismetSystemLibrary.GetObjectName(actor)
            if name == expected then
                state.OpeningDesk = actor
                return actor
            end
        end
    end
    return nil
end

-- 判断当前是否处于「守点已完成、等待全员进操场」阶段，并返回操场入口规格。
local function activePlaygroundSpec(gm)
    local service = gm.ZombieDefenseService
    if not service or service.Closed then return nil end
    local encounter = Config.Playground.Encounter
    local run = service.Runs and service.Runs[encounter]
    if not run or run.BossState ~= 'WaitingPlayground' or not run.PlaygroundSpec then return nil end
    return run.PlaygroundSpec, run.Session and run.Session.InstanceId or 'playground'
end

-- 判断开局课桌引导是否仍应激活：教室开始搜桌、完成搜桌、教室空气墙解除或已开守点均关闭。
local function isOpeningDeskPhaseActive(gm)
    local gs = UGCGameSystem.GetGameState()
    if valid(gs) then
        if gs.ClassAirWallsRemoved then return false end
        local progress = gs.ClassroomSearchProgress
        if progress and (progress.Started or progress.Completed) then return false end
    end
    if gm.DeskSearchManager and (gm.DeskSearchManager.ClassroomCompleted
        or (gm.DeskSearchManager:GetOpenedCount() or 0) > 0) then
        return false
    end
    if gm.ZombieDefenseService and next(gm.ZombieDefenseService.Runs or {}) ~= nil then
        return false
    end
    return true
end

-- 写入控制器的复制路径并触发网络更新；空路径时不重复写空表。
local function setControllerPoints(pc, points)
    local nextPoints = points or {}
    local current = pc.GroundGuidePoints
    if #nextPoints == 0 and (type(current) ~= 'table' or #current == 0) then return end
    pc.GroundGuidePoints = nextPoints
    if pc.ForceNetUpdate then pc:ForceNetUpdate() end
end

-- 按名称缓存守点房通往操场走廊的北侧翻越口（DefenseWindow01），用于跨越窗台处的导航网格断口。
local function findPlaygroundExitBridge(gm, state)
    local window = state.PlaygroundExitWindow
    if not valid(window) then
        local expected = Config.Playground.ExitWindowName
        local classPath = Config.Playground.WindowClassPath
        if not expected or not classPath then return nil end
        local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(classPath))
        if not valid(class) then return nil end
        for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(gm, class) or {}) do
            if valid(actor) and KismetSystemLibrary.GetObjectName(actor) == expected then
                state.PlaygroundExitWindow = actor
                window = actor
                break
            end
        end
    end
    if not valid(window) or not valid(window.InsideLanding) or not valid(window.OutsideApproach) then
        return nil
    end
    local entry = window.InsideLanding:K2_GetComponentLocation()
    local exit = window.OutsideApproach:K2_GetComponentLocation()
    return {
        Entry = {X = entry.X, Y = entry.Y, Z = entry.Z},
        Exit = {X = exit.X, Y = exit.Y, Z = exit.Z},
    }
end

-- 当直接导航因窗台翻越口断开时，按入口/出口锚点拼接两段完整导航网格路径。
local function queryPathWithBridge(gm, startPos, goalPos, arrivalDistance, pawn, bridge)
    local points, arrived, reason = Service.QueryPath(gm, startPos, goalPos, arrivalDistance, pawn)
    if arrived or (points and #points >= 2) or not bridge then
        return points, arrived, reason
    end
    local seg1, seg1Arrived, reason1 = Service.QueryPath(gm, startPos, bridge.Entry, 0, pawn)
    if not seg1Arrived and (not seg1 or #seg1 < 2) then
        return nil, false, reason .. '|bridge1:' .. tostring(reason1)
    end
    local seg2, seg2Arrived, reason2 = Service.QueryPath(gm, bridge.Exit, goalPos, arrivalDistance, pawn)
    if seg2Arrived then return {}, true, 'ARRIVED_BRIDGE' end
    if not seg2 or #seg2 < 2 then
        return nil, false, reason .. '|bridge2:' .. tostring(reason2)
    end
    local combined = {}
    if seg1 and #seg1 >= 2 then
        for _, point in ipairs(seg1) do combined[#combined + 1] = point end
    else
        combined[#combined + 1] = {X = startPos.X, Y = startPos.Y, Z = startPos.Z}
    end
    for _, point in ipairs(seg2) do combined[#combined + 1] = point end
    return combined, false, 'OK_BRIDGE'
end

-- 解析单个玩家当前应显示的引导任务：优先守点后操场引导，其次开局课桌引导。
local function resolveTargetForPlayer(gm, state, playerState, key, pawn)
    local pawnPos = pawn:K2_GetActorLocation()
    -- 优先级 1：守点完成后的操场引导（已进操场的玩家不再显示）。
    local playgroundSpec, runId = activePlaygroundSpec(gm)
    if playgroundSpec then
        if PlaygroundGate.IsPositionInside(pawnPos, playgroundSpec) then
            return nil
        end
        return {
            Id = 'playground:' .. tostring(runId),
            Goal = PlaygroundGate.GuideTarget(playgroundSpec),
            ArrivalDistance = Config.Playground.ArrivalDistance,
            Bridge = findPlaygroundExitBridge(gm, state),
        }
    end

    -- 优先级 2：开局指引前往教室最近的课桌 BP_SearchableDesk3。
    if not playerState.OpeningDeskDone and isOpeningDeskPhaseActive(gm) then
        -- 玩家已开始读条搜查任一课桌，直接结束其开局引导。
        if gm.DeskSearchManager and gm.DeskSearchManager.players and gm.DeskSearchManager.players[key] then
            playerState.OpeningDeskDone = true
            return nil
        end
        local desk = findOpeningDesk(gm, state)
        if not valid(desk) then return nil end
        local goal = valid(desk.SearchArea) and desk.SearchArea:K2_GetComponentLocation() or desk:K2_GetActorLocation()
        if distance3D(pawnPos, goal) <= Config.OpeningDesk.ArrivalDistance then
            playerState.OpeningDeskDone = true
            return nil
        end
        return {
            Id = 'opening_desk',
            Goal = {X = goal.X, Y = goal.Y, Z = goal.Z},
            ArrivalDistance = Config.OpeningDesk.ArrivalDistance,
        }
    end
    return nil
end

-- 仅在诊断结果变化时打印日志，避免 0.5s 轮询刷屏。
local function logOnce(playerState, summary)
    if playerState.LastLog ~= summary then
        playerState.LastLog = summary
        ugcprint('[GroundRoute] ' .. summary)
    end
end

-- 更新单个玩家的引导线状态与导航路径。
local function updatePlayer(gm, state, pc, now, force)
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key) ~= 'number' or key < 0 then return end
    local playerState = state.Players[key]
    if not playerState then
        playerState = {}
        state.Players[key] = playerState
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    if not valid(pawn) or not UGCGenericCharacterSystem.IsAlive(pawn) then
        playerState.TargetId = nil
        setControllerPoints(pc, {})
        return
    end

    local target = resolveTargetForPlayer(gm, state, playerState, key, pawn)
    if not target then
        if playerState.TargetId ~= nil then
            playerState.TargetId = nil
            playerState.LastStart = nil
            playerState.NextQueryAt = 0
            logOnce(playerState, string.format('player=%d cleared', key))
        end
        setControllerPoints(pc, {})
        return
    end

    local targetChanged = playerState.TargetId ~= target.Id
    local startPos = pawn:K2_GetActorLocation()
    if not force and not targetChanged then
        if playerState.NextQueryAt and now < playerState.NextQueryAt then return end
        local threshold = distance3D(startPos, target.Goal) <= target.ArrivalDistance + 150
            and Config.Navigation.ArrivalMoveThreshold or Config.Navigation.MoveThreshold
        if playerState.LastStart and distance3D(startPos, playerState.LastStart) < threshold
            and playerState.RecheckAt and now < playerState.RecheckAt then
            return
        end
    end

    playerState.TargetId = target.Id
    playerState.LastStart = {X = startPos.X, Y = startPos.Y, Z = startPos.Z}
    playerState.NextQueryAt = now + Config.Navigation.QueryInterval

    local points, arrived, reason = queryPathWithBridge(gm, startPos, target.Goal, target.ArrivalDistance, pawn, target.Bridge)
    if arrived then
        if target.Id == 'opening_desk' then playerState.OpeningDeskDone = true end
        playerState.RecheckAt = now + Config.Navigation.RecheckSeconds
        setControllerPoints(pc, {})
        logOnce(playerState, string.format('player=%d target=%s result=%s', key, target.Id, tostring(reason)))
        return
    end
    if points and #points >= 2 then
        playerState.RecheckAt = now + Config.Navigation.RecheckSeconds
        setControllerPoints(pc, points)
        logOnce(playerState, string.format('player=%d target=%s result=%s points=%d', key, target.Id, tostring(reason), #points))
    else
        playerState.RecheckAt = now + Config.Navigation.RetrySeconds
        setControllerPoints(pc, {})
        logOnce(playerState, string.format('player=%d target=%s result=%s', key, target.Id, tostring(reason)))
    end
end

-- 立即刷新全部在线玩家的地面引导线，供阶段切换或 GM 重置后即时生效。
function Service.RefreshAll(gm, force)
    if not valid(gm) or not gm:HasAuthority() or not gm.GroundRouteState then return end
    local state = gm.GroundRouteState
    local now = KismetSystemLibrary.GetGameTimeInSeconds(gm)
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            updatePlayer(gm, state, pc, now, force == true)
        end
    end
end

-- 在 GameMode 启动服务端地面引导定时任务。
function Service.Setup(gm)
    if not valid(gm) or not gm:HasAuthority() then return end
    if gm.GroundRouteState then Service.Shutdown(gm) end
    local state = {Players = {}, OpeningDesk = nil}
    gm.GroundRouteState = state
    state.Timer = UGCTimerUtility.CreateLuaTimer(Config.Navigation.ServerTickSeconds, function()
        Service.RefreshAll(gm, false)
    end, true, 'EscapeX.GroundRoute.Server')
end

-- 玩家登出时清理其状态缓存，避免占用或残留旧路径。
function Service.OnPlayerExit(gm, pc)
    if not valid(gm) or not gm:HasAuthority() or not gm.GroundRouteState or not valid(pc) then return end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key) == 'number' and key >= 0 then
        gm.GroundRouteState.Players[key] = nil
    end
    setControllerPoints(pc, {})
end

-- 关闭服务端地面引导并清空所有客户端路径。
function Service.Shutdown(gm)
    if not valid(gm) or not gm.GroundRouteState then return end
    local state = gm.GroundRouteState
    gm.GroundRouteState = nil
    if state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer) end
    if gm:HasAuthority() then
        for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
            if valid(pc) then setControllerPoints(pc, {}) end
        end
    end
end

return Service
