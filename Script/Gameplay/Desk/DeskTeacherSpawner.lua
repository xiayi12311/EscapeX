-- Server-only integration for the once-per-match desk milestone.
local Service = {}
local Route = UGCGameSystem.UGCRequire("Script.AI.HeadTeacher.HTCommon")
local Capture = UGCGameSystem.UGCRequire("Script.AI.HeadTeacher.HTCapture")
local Config = UGCGameSystem.UGCRequire("Script.Gameplay.Desk.DeskOutcomeConfig")
local DeskClock = UGCGameSystem.UGCRequire("Script.Gameplay.Interaction.DeskClock")
local Speech = UGCGameSystem.UGCRequire("Script.Gameplay.CharacterSpeech.CharacterSpeech")
local VoiceOver = UGCGameSystem.UGCRequire("Script.Gameplay.VoiceOver.VoiceOverService")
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
    -- 第七次有效搜索首次开启第二巡逻组时，向全队播报班主任的追问。
    VoiceOver.PlayAll(gm, 'VO020')
    log('Enabled second patrol group '..SECOND_ROUTE_GROUP)
    return true
end

-- 两次搜桌与类加载可以任一先完成，只有两者就绪才生成一次。
local function trySpawn(gm)
    if gm.DeskTeacherSpawned or gm.DeskTeacherSpawnInProgress or gm.DeskTeacherSpawnFailed or not gm.DeskTeacherReached then return false end
    local marker = gm.DeskTeacherSpawnPoint
    if not valid(marker) then return false end
    if not valid(marker.SpawnPoint) then
        gm.DeskTeacherSpawnFailed = true
        log('ERROR: marker has no SpawnPoint component')
        return false
    end
    local cls = gm.DeskTeacherClass
    if not valid(cls) then return false end
    gm.DeskTeacherSpawnInProgress = true
    local spawnLocation = marker.SpawnPoint:K2_GetComponentLocation()
    log('Spawning teacher with preloaded class')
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

-- 注册生成点即发起异步加载，类引用保留到本局结束。
local function prepareTeacherClass(gm)
    if gm.DeskTeacherSpawned or gm.DeskTeacherClassPending or valid(gm.DeskTeacherClass) then return end
    local request = {}
    gm.DeskTeacherClassPending = request
    local function onLoaded(cls)
        if not valid(gm) or gm.DeskTeacherClassPending ~= request then return end
        gm.DeskTeacherClassPending = nil
        if not valid(cls) then
            if gm.DeskTeacherReached then gm.DeskTeacherSpawnFailed = true end
            log('ERROR: cannot load teacher class '..Config.TeacherClassPath)
            return
        end
        gm.DeskTeacherClass = cls
        log('Teacher class preloaded')
        trySpawn(gm)
    end
    if UGCObjectUtility.AsyncLoadClass(Config.TeacherClassPath, onLoaded, nil) == false then onLoaded(nil) end
end

-- 记录本局的唯一生成点并开始加载资源。
function Service.Register(gm, marker)
    if not valid(gm) or not gm:HasAuthority() or not valid(marker) then return false end
    if valid(gm.DeskTeacherSpawnPoint) and gm.DeskTeacherSpawnPoint ~= marker then
        log('ERROR: multiple desk teacher spawn markers; keep exactly one')
        return false
    end
    gm.DeskTeacherSpawnPoint = marker
    prepareTeacherClass(gm)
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
    if count == 2 and not gm.DeskTeacherReached then
        gm.DeskTeacherReached = true
        -- 第二次有效搜索首次达标时班主任进场，全队播报其查纪律台词。
        VoiceOver.PlayAll(gm, 'VO013')
        if valid(gm.DeskTeacherSpawnPoint) then
            prepareTeacherClass(gm)
            trySpawn(gm)
        else
            log('Waiting for the desk teacher spawn marker')
        end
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

-- 推进返回出生点的流程。搜索完成当帧立即暂停行为树并放下被抓玩家，随后播放离场台词；
-- 气泡播完后才开始返回，到达终点后销毁班主任并通知课堂开放出口。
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
    -- 搜索完成当帧立即接管：暂停行为树、放下正在抓取的玩家并停步，不等待时钟或导航。
    if state.Actor~=mob then
        state.Actor=mob
        state.Destination=nil
        state.NextMoveAt=nil
        state.Arrived=nil
        state.LeaveEndsAt=nil
        UGCGenericCharacterSystem.PauseBehavior(mob,'ClassroomSearchCompleted')
        Capture.cancel(mob,'CLASSROOM_SEARCH_COMPLETED')
        Route.stop(mob)
        -- 离场阶段关闭 DetourCrowd：该策略在教室门口障碍旁的窄通道拐角会反复原地折返，
        -- 表现为班主任出门前卡住数秒。本 Actor 抵达后销毁，无需恢复原值。
        local strategy=mob.MoveControlComp and mob.MoveControlComp.MoveStrategy
        if strategy then
            strategy.bUseDetourCrowd=settings.UseDetourCrowd==true
        else
            state.StrategyWarned=true
            log('ERROR: teacher MoveControlComp.MoveStrategy unavailable; DetourCrowd setting skipped')
        end
    end

    local now=DeskClock.ServerNow(gm)
    if not now then return end

    -- 接管后立刻播放一次离场台词；气泡未播完前原地等待，不开始离场移动。
    if not state.LeaveEndsAt then
        state.LeaveEndsAt=Speech.PlayCue(mob,'Leave') and mob.CharacterSpeechState.ExpiresAt or now
    end
    if now<state.LeaveEndsAt then return end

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

    if state.Arrived or Route.distance(Route.feet(mob),state.Destination)<=settings.ArrivalRadius then
        if not state.Arrived then
            state.Arrived=true
            Route.stop(mob)
        end
        state.Finished=true
        gm.DeskTeacherSpawnedActor=nil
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
