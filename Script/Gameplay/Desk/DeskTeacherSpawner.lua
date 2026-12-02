-- Server-only integration for the once-per-match desk milestone.
local Service = {}
local Route = UGCGameSystem.UGCRequire("Script.AI.HeadTeacher.HTCommon")
local Capture = UGCGameSystem.UGCRequire("Script.AI.HeadTeacher.HTCapture")
local Config = UGCGameSystem.UGCRequire("Script.Gameplay.Desk.DeskOutcomeConfig")
local DeskClock = UGCGameSystem.UGCRequire("Script.Gameplay.Interaction.DeskClock")
local TEACHER_CLASS = '/EscapeX/Asset/Blueprint/Prefabs/Monsters/TheHeadTeacher.TheHeadTeacher_C'
-- Count trigger entry: DeskOutcomeConfig.CountTriggers dispatches by opened count.
local SECOND_ROUTE_GROUP = 'HT_Route1'
local function valid(x) return x ~= nil and KismetSystemLibrary.IsValid(x) end
local function log(message) ugcprint('[DeskTeacherSpawner] '..message) end

-- Switch the second patrol group on, once. The route list rebuilds within
-- HTRouteRefreshInterval on the monster after the control's bEnabled flips.
local function enableSecondRoute(gm)
    if gm.DeskSecondRouteEnabled then return true end
    local mob = gm.DeskTeacherSpawnedActor
    if not valid(mob) then return false end
    if not Route.setGroupEnabled(mob, SECOND_ROUTE_GROUP, true) then
        log('ERROR: no route group control named '..SECOND_ROUTE_GROUP)
        return false
    end
    gm.DeskSecondRouteEnabled = true
    log('Enabled second patrol group '..SECOND_ROUTE_GROUP)
    return true
end

local function trySpawn(gm)
    if gm.DeskTeacherSpawned or gm.DeskTeacherSpawnInProgress or gm.DeskTeacherSpawnFailed or not gm.DeskTeacherReached then return false end
    local marker = gm.DeskTeacherSpawnPoint
    if not valid(marker) then return false end
    if not valid(marker.SpawnPoint) then
        gm.DeskTeacherSpawnFailed = true
        log('ERROR: marker has no SpawnPoint component')
        return false
    end
    local cls = UGCObjectUtility.LoadClass(TEACHER_CLASS)
    if not cls then
        gm.DeskTeacherSpawnFailed = true
        log('ERROR: cannot load teacher class '..TEACHER_CLASS)
        return false
    end
    gm.DeskTeacherSpawnInProgress = true
    local spawnLocation = marker.SpawnPoint:K2_GetComponentLocation()
    local ok, mob = pcall(UGCMobPawnSystem.SpawnMob, marker, cls,
        spawnLocation, marker.SpawnPoint:K2_GetComponentRotation())
    gm.DeskTeacherSpawnInProgress = false
    if not ok or not valid(mob) then
        gm.DeskTeacherSpawnFailed = true
        log('ERROR: SpawnMob failed: '..tostring(mob))
        return false
    end
    gm.DeskTeacherSpawned = true
    gm.DeskTeacherSpawnedActor = mob
    gm.DeskTeacherSpawnLocation = spawnLocation
    log('Spawned teacher after two completed desk searches')
    -- A route milestone may have fired before the teacher existed.
    if gm.DeskSecondRoutePending then
        gm.DeskSecondRoutePending = nil
        enableSecondRoute(gm)
    end
    return true
end

function Service.Register(gm, marker)
    if not valid(gm) or not gm:HasAuthority() or not valid(marker) then return false end
    if valid(gm.DeskTeacherSpawnPoint) and gm.DeskTeacherSpawnPoint ~= marker then
        log('ERROR: multiple desk teacher spawn markers; keep exactly one')
        return false
    end
    gm.DeskTeacherSpawnPoint = marker
    trySpawn(gm)
    return true
end

function Service.Unregister(gm, marker)
    if valid(gm) and gm:HasAuthority() and gm.DeskTeacherSpawnPoint == marker then
        gm.DeskTeacherSpawnPoint = nil
    end
end

function Service.OnCompleted(gm, count)
    if not valid(gm) or not gm:HasAuthority() then return end
    if type(count) ~= 'number' then log('ERROR: completed event missing count'); return end
    if count == 2 then
        gm.DeskTeacherReached = true
        if not valid(gm.DeskTeacherSpawnPoint) then log('Waiting for the desk teacher spawn marker') end
        trySpawn(gm)
    end
    -- Retry a milestone that could not apply earlier (e.g. class still loading).
    if gm.DeskSecondRoutePending and enableSecondRoute(gm) then
        gm.DeskSecondRoutePending = nil
    end
end

-- Count-trigger entry point (DeskOutcomeConfig.CountTriggers). Enables the second
-- patrol group once; when the teacher is not alive yet it retries after spawning.
function Service.OnRouteMilestone(gm)
    if not valid(gm) or not gm:HasAuthority() then return end
    if not enableSecondRoute(gm) then gm.DeskSecondRoutePending = true end
end

-- 终点只取本局实际使用的出生点，由服务端接管移动。
function Service.BeginReturn(gm,onArrived)
    if gm.DeskTeacherReturn then return end
    gm.DeskTeacherReturn={OnArrived=onArrived}
    Service.UpdateReturn(gm)
end

function Service.UpdateReturn(gm)
    local state=gm.DeskTeacherReturn
    if not state or state.Finished then return end
    local mob=gm.DeskTeacherSpawnedActor
    local origin=gm.DeskTeacherSpawnLocation
    if not valid(mob) or not origin or not UGCGenericCharacterSystem.IsAlive(mob) then
        if not state.ActorWarned then
            state.ActorWarned=true
            log('ERROR: teacher return is waiting for a live spawned teacher and its spawn location')
        end
        return
    end

    local settings=Config.ClassroomProgress.TeacherReturn
    local now=DeskClock.ServerNow(gm)
    if not now then return end
    if state.Actor~=mob then
        state.Actor=mob
        state.Destination=nil
        state.NextMoveAt=nil
        UGCGenericCharacterSystem.PauseBehavior(mob,'ClassroomSearchCompleted')
        Capture.cancel(mob,'CLASSROOM_SEARCH_COMPLETED')
        Route.stop(mob)
    end

    if not state.Destination then
        if state.NextMoveAt and now<state.NextMoveAt then return end
        local onNav,destination=UGCNavigationSystem.ProjectPointToNavigation(mob,origin,settings.NavExtent)
        if not onNav then
            state.NextMoveAt=now+settings.RepathSeconds
            if not state.NavWarned then
                state.NavWarned=true
                log('ERROR: teacher spawn location is outside the navigation mesh')
            end
            return
        end
        state.Destination=destination
        state.NextMoveAt=nil
    end

    if Route.distance(Route.feet(mob),state.Destination)<=settings.ArrivalRadius then
        state.Finished=true
        gm.DeskTeacherSpawnedActor=nil
        Route.stop(mob)
        mob:K2_DestroyActor()
        state.OnArrived()
        state.OnArrived=nil
        return
    end

    -- 正在沿导航路径移动时保留路径，停滞时重新发起 MoveTo。
    if not state.NextMoveAt or (now>=state.NextMoveAt and Route.velocity(mob)<=settings.StalledSpeed) then
        state.NextMoveAt=now+settings.RepathSeconds
        UGCGenericCharacterSystem.SetMaxSpeed(mob,Route.config(mob,'HTChaseSpeed'),0)
        UGCGenericCharacterSystem.MoveTo(mob,state.Destination,settings.MoveStopRadius)
    end
end

return Service
