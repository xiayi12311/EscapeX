-- Shared operations for BT_HeadTeacher. Scheduling belongs exclusively to the BT.
local GMState = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMPlayerState')
local M = {}
M.Defaults = {
    HTViewDistance = 1000, HTViewFullAngle = 60, HTCatchDistance = 30,
    HTPatrolSpeed = 150, HTChaseSpeed = 500,
    -- 巡逻台词的最短间隔（秒），避免相邻停留点连续弹出气泡。
    HTPatrolSpeechCooldownSeconds = 30,
    HTDetectionInterval = 0.1, HTDetectionDelay = 1.0, HTMoveInterval = 0.5,
    HTWaypointRadius = 50, HTDiagnosticInterval = 5,
    HTAttachSocket = "headSocket", HTSourceSocket = "headSocket",
    HTTargetBoundsHeightRatio = 0.65, HTRouteTag = "HT_Route",
    HTWaypointClass = "Asset/Blueprint/Prefabs/AI/BP_HTWaypoint.BP_HTWaypoint_C",
    HTGroupClass = "Asset/Blueprint/Prefabs/AI/BP_HTRouteGroup.BP_HTRouteGroup_C",
    HTDetectSkillClass = "Asset/Blueprint/Prefabs/Skills/Blueprint/Prefabs/Skills/HTDetectSkill.HTDetectSkill_C",
    HTRouteRefreshInterval = 2,
    HTSightChannel = 3, HTDebug = false,
    HTConePitch = 0, HTConeYaw = -171.49657, HTConeRoll = -90,
    -- The catch re-check reuses the distance measured when the chase decided; this
    -- bounds how far the target may have moved since then (teleport guard).
    HTCatchSanity = 200,
    -- Capture sequence. CaptureService reads these through M.config so a blueprint
    -- variable of the same name overrides the default per monster instance.
    HTCarrySocket = "headSocket",
    -- Relative hang pose after SnapToTarget attach (actor space: +X forward, +Y right, +Z up).
    -- Blueprint vars of the same name override these per monster instance.
    HTCarryOffsetX = 0, HTCarryOffsetY = 0, HTCarryOffsetZ = 0,
    HTCarryOffsetPitch = 0, HTCarryOffsetYaw = 0, HTCarryOffsetRoll = 0,
    HTPickupDuration = 0.6, HTPutDownDuration = 0.6,
    HTEscortSpeed = 300, HTArriveRadius = 120, HTEscortTimeout = 20,
    HTImprisonDuration = 15, HTStruggleInterval = 0.15,
    HTPlayerPawnChannel = 16, HTPawnChannel = 2,
}

function M.config(p, key)
    local v = p[key]
    if v == nil then return M.Defaults[key] end
    return v
end

function M.valid(o)
    return o ~= nil and KismetSystemLibrary.IsValid(o)
end

function M.data(p)
    if not p.HTRuntime then
        p.HTRuntime = {index = 1, clock = 0, logs = {}}
    end
    return p.HTRuntime
end

function M.log(p, key, message)
    local d = M.data(p)
    if not d.logs[key] or d.clock >= d.logs[key] then
        ugcprint("[HeadTeacher] " .. message)
        d.logs[key] = d.clock + M.config(p, "HTDiagnosticInterval")
    end
end

-- Own exactly one battle-state count across chase and capture.
function M.setBattle(p, enabled)
    local d = M.data(p)
    local tag = 'PawnState.Action.Battle'
    if enabled and not d.battleOwned then
        if UGCPersistEffectSystem.EnterDynamicState(p, tag) then
            d.battleOwned = true
        else
            M.log(p, 'battle-state', 'Failed to enter battle state')
        end
    elseif not enabled and d.battleOwned then
        UGCPersistEffectSystem.LeaveDynamicState(p, tag)
        d.battleOwned = false
    end
end

function M.distance(a, b)
    local x,y,z = a.X-b.X, a.Y-b.Y, a.Z-b.Z
    return math.sqrt(x*x+y*y+z*z)
end

function M.capsuleGap(a, b)
    local ca, cb = a.CapsuleComponent, b.CapsuleComponent
    if not M.valid(ca) or not M.valid(cb) then return math.huge end
    local ra, rb = ca:GetScaledCapsuleRadius(), cb:GetScaledCapsuleRadius()
    local ha, hb = ca:GetScaledCapsuleHalfHeight(), cb:GetScaledCapsuleHalfHeight()
    local pa, pb = ca:K2_GetComponentLocation(), cb:K2_GetComponentLocation()
    local dz = math.max(0, math.abs(pa.Z-pb.Z) - (ha-ra) - (hb-rb))
    return math.max(0, math.sqrt((pa.X-pb.X)^2+(pa.Y-pb.Y)^2+dz^2)-ra-rb)
end

-- Temporary diagnostic switch: logs [HT_TRACE] lines for chase exits and catch
-- decisions. Set to false (or remove the M.trace* helpers) when done.
M.TRACE = false
local TraceWindow = 0.5

function M.traceEvent(message)
    if M.TRACE then ugcprint("[HT_TRACE] " .. message) end
end

function M.trace(p, key, message)
    if not M.TRACE then return end
    local d = M.data(p)
    d.trace = d.trace or {}
    if d.trace[key] and d.clock < d.trace[key] then return end
    d.trace[key] = d.clock + TraceWindow
    ugcprint("[HT_TRACE] " .. message)
end

function M.aliveWhy(target)
    if not M.valid(target) then return "invalid" end
    if GMState.IsInvisible(target) then return "gm_invisible" end
    local key = UGCGameSystem.GetPlayerKeyByPlayerPawn(target)
    if key == -1 then return "nokey", key end
    local health = UGCAttributeSystem.GetGameAttributeValue(target, "Health")
    if not (health > 0) then return "health", key, health end
    return nil, key, health
end

function M.alive(target)
    return M.aliveWhy(target) == nil
end

function M.gapDetail(p, target)
    if not (M.valid(target) and M.valid(p.CapsuleComponent) and M.valid(target.CapsuleComponent)) then
        return "detail=unavailable"
    end
    local ca, cb = p.CapsuleComponent, target.CapsuleComponent
    local pa, pb = ca:K2_GetComponentLocation(), cb:K2_GetComponentLocation()
    return string.format("detail=pa(%.1f,%.1f,%.1f) pb(%.1f,%.1f,%.1f) ra=%.1f rb=%.1f ha=%.1f hb=%.1f",
        pa.X, pa.Y, pa.Z, pb.X, pb.Y, pb.Z,
        ca:GetScaledCapsuleRadius(), cb:GetScaledCapsuleRadius(),
        ca:GetScaledCapsuleHalfHeight(), cb:GetScaledCapsuleHalfHeight())
end

function M.snapshot(p, target)
    local why, key, health = M.aliveWhy(target)
    local gap = -1
    if M.valid(target) and M.valid(p.CapsuleComponent) and M.valid(target.CapsuleComponent) then
        gap = M.capsuleGap(p, target)
    end
    local bb = M.bb(p)
    return string.format(
        "gap=%.1f alive=%s why=%s key=%s health=%s bbSeq=%s processed=%s lock=%s",
        gap, tostring(why == nil), tostring(why), tostring(key), tostring(health),
        tostring(bb:GetValueAsInt("ChaseSequenceId")), tostring(bb:GetValueAsInt("ProcessedSequenceId")),
        tostring(M.valid(M.target(p))))
end

function M.bb(p)
    return UGCGenericCharacterSystem.GetBlackboard(p)
end

function M.target(p)
    return M.bb(p):GetValueAsObject("LockedTarget")
end

function M.socket(p, mesh, name)
    if not M.valid(mesh) or not mesh:DoesSocketExist(name) then
        M.log(p, "socket:"..name, "Missing socket: "..name.."; detection skipped")
        return nil
    end
    return mesh:GetSocketLocation(name)
end

-- One explicit bounds sample, independent of the player's visual mesh/rig.
-- Extent is HALF size. 0.65 samples the upper torso, below the box top.
function M.sightPoint(p, target)
    if not M.valid(target) then return nil end
    local center, extent = {}, {}
    target:GetActorBounds(true, center, extent)
    local ratio = M.config(p, "HTTargetBoundsHeightRatio")
    local function finite(n)
        return type(n)=="number" and n==n and math.abs(n)<math.huge
    end
    if not (finite(center.X) and finite(center.Y) and finite(center.Z)
        and finite(extent.Z) and extent.Z>0
        and finite(ratio) and ratio>=0 and ratio<=1) then
        M.log(p,"sight-bounds","Invalid player collision bounds or height ratio; detection skipped")
        return nil
    end
    return {X=center.X,Y=center.Y,Z=center.Z+extent.Z*ratio}
end

function M.visible(p, target)
    local a = M.socket(p, p.Mesh, M.config(p,"HTSourceSocket"))
    if not a then return false end
    local b = M.sightPoint(p, target)
    if not b then return false end
    local blocked = KismetSystemLibrary.LineTraceSingleByCollisionChannel(
        p, a, b, M.config(p,"HTSightChannel"), false, {p,target},
        M.config(p,"HTDebug") and 1 or 0, {}, true,
        {R=0,G=1,B=0,A=1}, {R=1,G=0,B=0,A=1}, 0.12)
    if not blocked then
        M.trace(p,"vis",string.format("vis_clear mode=bounds src=(%.0f,%.0f,%.0f) dst=(%.0f,%.0f,%.0f)",
            a.X,a.Y,a.Z,b.X,b.Y,b.Z))
        return true
    end
    -- The target itself is ignored above; any remaining blocking hit is cover.
    -- Do not dereference FHitResult object handles: this editor/DS binding has
    -- produced invalid FName/object data while resolving their names/owners.
    M.trace(p,"vis",string.format("vis_blocked mode=bounds src=(%.0f,%.0f,%.0f) dst=(%.0f,%.0f,%.0f)",
        a.X,a.Y,a.Z,b.X,b.Y,b.Z))
    return false
end

function M.setupCone(p)
    local mesh, cone = p.Mesh, p.RedLightMesh
    if not M.valid(cone) or not M.valid(mesh) then return false end
    local socket = M.config(p,"HTAttachSocket")
    if not mesh:DoesSocketExist(socket) then
        M.log(p, "attach", "Missing cone attachment socket "..socket)
        return false
    end
    cone:K2_AttachToComponent(mesh, socket, 2, 2, 2, false)
    -- Engine Cone is 100 cm tall, radius 50, tip at local +Z.
    -- Local calibration is measured against this monster's head socket.
    local rotation={Pitch=M.config(p,"HTConePitch"), Yaw=M.config(p,"HTConeYaw"),
        Roll=M.config(p,"HTConeRoll")}
    cone:K2_SetRelativeRotation(rotation, false, {}, false)
    local length = M.config(p,"HTViewDistance")
    local diameter = 2*length*math.tan(math.rad(M.config(p,"HTViewFullAngle")/2))
    cone:SetRelativeScale3D({X=diameter/100,Y=diameter/100,Z=length/100})
    local axis = KismetMathLibrary.GetUpVector(rotation)
    cone:K2_SetRelativeLocation({X=-axis.X*length/2,Y=-axis.Y*length/2,
        Z=-axis.Z*length/2}, false, {}, false)
    cone:SetCollisionEnabled(p:HasAuthority() and 1 or 0)
    cone:SetCollisionResponseToAllChannels(0)
    cone:SetCollisionResponseToChannel(16,1) -- PlayerPawn
    cone.bGenerateOverlapEvents = true
    return true
end

-- A player already being carried or held by another capture must not be locked again.
-- Reached through the GameMode instead of requiring CaptureService: that module
-- requires this one, and a require cycle would leave a half-built table.
function M.busyPlayer(key)
    local ok, mode = pcall(function() return UGCGameSystem.GetGameMode() end)
    if not (ok and M.valid(mode) and mode.CaptureManager) then return false end
    local busy = mode.CaptureManager:IsBusy(key)
    return busy == true
end

function M.visionCandidates(p)
    local cone = p.RedLightMesh
    if not M.setupCone(p) then return nil,nil end
    local near=p.HTProximityArea
    if not M.valid(near) then
        M.log(p,'proximity-area','HTProximityArea is missing; detection disabled')
        return nil,nil
    end
    near:SetCollisionEnabled(p:HasAuthority() and 1 or 0)
    near:SetCollisionResponseToAllChannels(0)
    near:SetCollisionResponseToChannel(16,1)
    -- Query the current convex collision at its live socket transform. This also
    -- catches players already inside when patrol resumes, without overlap events.
    local candidates = UGCActorComponentUtility.GetOverlappingActorsWithPrimitiveComponent(
        cone, cone:K2_GetComponentToWorld(), {ESceneQueryType.PlayerPawn}, nil, {p})
    local nearby = UGCActorComponentUtility.GetOverlappingActorsWithPrimitiveComponent(
        near, near:K2_GetComponentToWorld(), {ESceneQueryType.PlayerPawn}, nil, {p})
    return candidates or {}, nearby or {}
end

local function containsActor(actors, target)
    for _,actor in pairs(actors or {}) do
        if actor == target then return true end
    end
    return false
end

function M.canSee(p, target, candidates, nearby)
    if not M.valid(target) then return false end
    if not candidates or not nearby then
        candidates, nearby = M.visionCandidates(p)
    end
    if not candidates or not nearby then return false end
    if not (containsActor(candidates,target) or containsActor(nearby,target)) then
        return false
    end
    local key = UGCGameSystem.GetPlayerKeyByPlayerPawn(target)
    return M.alive(target) and not M.busyPlayer(key) and M.visible(p,target)
end

function M.publishVision(p, visible, lockedKey)
    if not p:HasAuthority() then return end
    local keys, progress = {}, {}
    for _,entry in ipairs(visible or {}) do
        local key = entry.key
        if key == nil then
            key = UGCGameSystem.GetPlayerKeyByPlayerPawn(entry.actor or entry)
        end
        if key ~= nil and key ~= -1 then
            keys[#keys+1] = key
            progress[#progress+1] = string.format('%s:%.3f', tostring(key), entry.progress or 0)
        end
    end
    table.sort(keys)
    table.sort(progress)
    local signature = table.concat(keys, ",")
    local progressSignature = table.concat(progress, ',')
    lockedKey = lockedKey or -1
    local current = p.HTCaptureState or {}
    if current.VisionPlayerKeys == signature and current.VisionProgress == progressSignature
        and current.VisionLockedKey == lockedKey then return end
    local nextState = {}
    for key,value in pairs(current) do nextState[key] = value end
    nextState.VisionSignature = tostring((tonumber(current.VisionSignature) or 0) + 1)
    nextState.VisionPlayerKeys = signature
    nextState.VisionProgress = progressSignature
    nextState.VisionLockedKey = lockedKey
    p.HTCaptureState = nextState
end

function M.scan(p)
    local candidates, nearby = M.visionCandidates(p)
    if not candidates or not nearby then
        M.publishVision(p,{})
        return nil,{}
    end
    local seen, visible = {}, {}
    local function collect(target)
        if not seen[target] and M.alive(target) then
            seen[target] = true
            local key = UGCGameSystem.GetPlayerKeyByPlayerPawn(target)
            if M.canSee(p,target,candidates,nearby) then
                visible[#visible+1] = {actor=target,
                    distance=M.distance(p:K2_GetActorLocation(),target:K2_GetActorLocation()),
                    key=key}
            end
        end
    end
    for _,target in pairs(candidates or {}) do collect(target) end
    for _,target in pairs(nearby or {}) do collect(target) end
    table.sort(visible,function(a,b)
        if a.distance == b.distance then return a.key < b.key end
        return a.distance < b.distance
    end)
    local selected=visible[1] and visible[1].actor or nil
    return selected,visible
end

-- Route points are collected fresh every HTRouteRefreshInterval so placing,
-- deleting or switching groups in the map takes effect live. Sources: prefab
-- instances of HTWaypointClass, grouped by their RouteName variable, plus legacy
-- level actors carrying the HTRouteTag (pre-prefab maps keep working unchanged).
-- Group enablement comes from HTGroupClass control actors: a group is patrolled by
-- this monster when some control has RouteTag == HTRouteTag (empty RouteTag counts
-- as matching) and bEnabled true; a group with no control actor at all stays on
-- when its name equals HTRouteTag, otherwise it belongs to whichever monster's tag
-- controls it. Ordering: RouteIndex > 0 wins; then the legacy HT_Route_%d tag;
-- everything unordered falls to the end, tie-broken by object name.
local loadedClasses, classRetryAt = {}, 0

function M.classOf(p, key)
    local path = M.config(p, key)
    if type(path) ~= 'string' or path == '' then return nil end
    local cached = loadedClasses[path]
    if cached then return cached end
    if classRetryAt > 0 and M.data(p).clock < classRetryAt then return nil end
    local ok, cls = pcall(function()
        return UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(path))
    end)
    if ok and cls ~= nil then
        loadedClasses[path] = cls
        return cls
    end
    classRetryAt = M.data(p).clock + 10
    M.log(p, "prefab-class", "Prefab class unavailable: " .. path .. "; route falls back to tags")
    return nil
end

local function groupName(p, a)
    local n = a.RouteName
    if type(n) == 'string' and n ~= '' then return n end
    return M.config(p, "HTRouteTag")
end

-- group name -> managed?/enabled? for this monster's tag. A group with ANY control
-- actor is managed: it is patrolled only while a control whose RouteTag matches
-- (empty = matches all) is enabled. A group with no control actor at all falls back
-- to the legacy rule: on for the monster whose HTRouteTag equals the group name.
local function groupStates(p, tag)
    local states = {}
    local cls = M.classOf(p, "HTGroupClass")
    if not cls then return states end
    for _,g in pairs(UGCActorComponentUtility.GetAllActorsOfClass(p, cls) or {}) do
        if M.valid(g) then
            local name = tostring(g.GroupName or '')
            if name ~= '' then
                if states[name] == nil then states[name] = false end
                local gt = tostring(g.RouteTag or '')
                if (gt == '' or gt == tag) and g.bEnabled == true then
                    states[name] = true
                end
            end
        end
    end
    return states
end

-- Order value groups points into tiers: equal values are one tier, and a patrol
-- reaches one randomly chosen point of the next tier at a time.
local function routeOrder(a)
    local n = a.RouteIndex
    if type(n) == 'number' and n > 0 then return n end
    for _,value in pairs(a.Tags or {}) do
        local m=string.match(tostring(value),"^HT_Route_(%d+)$")
        if m then return tonumber(m) end
    end
    return math.huge
end

-- Runtime switch used by gameplay code (or the Lua console) to turn one route
-- group on/off on this monster's server copy of the control actor. The route list
-- rebuilds on the next tick instead of waiting for the refresh timer.
function M.setGroupEnabled(p, name, enabled)
    local cls = M.classOf(p, "HTGroupClass")
    if not cls then return false end
    local tag, hits = M.config(p, "HTRouteTag"), 0
    for _,g in pairs(UGCActorComponentUtility.GetAllActorsOfClass(p, cls) or {}) do
        if M.valid(g) and tostring(g.GroupName or '') == name then
            local gt = tostring(g.RouteTag or '')
            if gt == '' or gt == tag then
                g.bEnabled = enabled and true or false
                hits = hits + 1
            end
        end
    end
    if hits > 0 then
        M.data(p).routeAt = nil
        ugcprint(string.format("[HeadTeacher] group %s -> %s (%d control)",
            name, tostring(enabled and true or false), hits))
    end
    return hits > 0
end

function M.routes(p)
    local d,tag=M.data(p),M.config(p,"HTRouteTag")
    if d.route and d.routeTag==tag and d.clock < (d.routeAt or -1) + M.config(p,"HTRouteRefreshInterval") then
        return d.route
    end
    local pts, seen = {}, {}
    local function collect(list)
        for _,a in pairs(list or {}) do
            if M.valid(a) and not seen[a] then
                seen[a] = true
                pts[#pts+1] = a
            end
        end
    end
    local wcls = M.classOf(p, "HTWaypointClass")
    if wcls then collect(UGCActorComponentUtility.GetAllActorsOfClass(p, wcls)) end
    collect(GameplayStatics.GetAllActorsWithTag(p,tag,{}))

    local states = groupStates(p, tag)
    local route = {}
    for _,a in ipairs(pts) do
        local name = groupName(p, a)
        local on = states[name]
        if on == nil then on = (name == tag) end
        if on then route[#route+1] = a end
    end
    table.sort(route,function(a,b)
        local ia,ib=routeOrder(a),routeOrder(b)
        if ia~=ib then return ia<ib end
        return KismetSystemLibrary.GetObjectName(a) < KismetSystemLibrary.GetObjectName(b)
    end)
    if d.routeCount and d.routeCount ~= #route then
        ugcprint(string.format("[HeadTeacher] route size %d -> %d", d.routeCount, #route))
    end
    if #route == 0 then
        M.log(p,"route","No route actors for "..tag)
    end
    d.route,d.routeTag,d.routeAt,d.routeCount = route,tag,d.clock,#route
    return route
end

function M.feet(p)
    local v = p:K2_GetActorLocation()
    return {X=v.X,Y=v.Y,Z=v.Z-p.CapsuleComponent:GetScaledCapsuleHalfHeight()}
end

function M.arrived(p,point)
    return M.distance(M.feet(p),point:K2_GetActorLocation()) <= M.config(p,"HTWaypointRadius")
end

-- Face the waypoint's arrow: the marker carries no relative rotation, so the
-- waypoint actor's own yaw is the direction the designer pointed at.
function M.face(p, point)
    local rot = point:K2_GetActorRotation()
    p:K2_SetActorRotation({Pitch=0, Yaw=rot.Yaw, Roll=0}, true)
end

-- Seconds to stay at this point; unset or <= 0 means no wait. Legacy tagged
-- actors have no WaitTime property and read as nil.
function M.waitTime(point)
    local w = point.WaitTime
    if type(w) == 'number' and w > 0 then return w end
    return 0
end

-- Next target after arriving at route[index]: the lowest order value above the
-- current point's, or the first tier again after the last one (the route cycles,
-- it does not walk back). Points sharing an order value form one tier and one of
-- them is picked at random; the point just reached is excluded when other
-- candidates exist, so a tier of two or more keeps moving.
function M.next(route,index)
    local current, count = route[index], #route
    if not current or count <= 1 then return index end
    local cur = routeOrder(current)
    local function pick(candidates)
        if #candidates <= 1 then return candidates[1] or index end
        local moving = {}
        for _,i in ipairs(candidates) do
            if route[i] ~= current then moving[#moving+1] = i end
        end
        if #moving > 0 then candidates = moving end
        return candidates[math.random(#candidates)]
    end
    -- math.huge is a legal tier (points with no RouteIndex), so "found" must be
    -- tracked explicitly; comparing against a math.huge sentinel would skip it.
    local target, found = math.huge, false
    for _,a in ipairs(route) do
        local o = routeOrder(a)
        if o > cur and (not found or o < target) then
            target, found = o, true
        end
    end
    if found then
        local tier = {}
        for i,a in ipairs(route) do
            if routeOrder(a) == target then tier[#tier+1] = i end
        end
        return pick(tier)
    end
    local first = math.huge
    for _,a in ipairs(route) do
        local o = routeOrder(a)
        if o < first then first = o end
    end
    local tier = {}
    for i,a in ipairs(route) do
        if routeOrder(a) == first then tier[#tier+1] = i end
    end
    return pick(tier)
end

function M.stop(p)
    UGCGenericCharacterSystem.StopMove(p)
end

-- The monster must not be body-blocked by players, and must not block them either.
-- Measured 2026-10-26: the server-side capsule already answered channel 16 with Ignore,
-- but every client's copy still answered Overlap/Block, so local prediction could still
-- be shouldered. This has to run on both ends, not only under HasAuthority.
-- Channel 16 is this build's PlayerPawn channel (see setupCone), 2 is the generic Pawn
-- channel; the live player capsule's object type is 2; channel 4 is Camera.
function M.ignorePlayers(p)
    local channels = { M.config(p, "HTPlayerPawnChannel"), M.config(p, "HTPawnChannel") }
    for _, channel in ipairs(channels) do
        if M.valid(p.CapsuleComponent) then
            p.CapsuleComponent:SetCollisionResponseToChannel(channel, 0)
        end
        if M.valid(p.HitBox) then
            p.HitBox:SetCollisionResponseToChannel(channel, 0)
        end
    end
end

function M.move(p,position,speed)
    UGCGenericCharacterSystem.SetMaxSpeed(p,speed,0)
    UGCGenericCharacterSystem.MoveTo(p,position,5)
end

function M.progress(p, dt)
    local d = M.data(p)
    d.clock = d.clock + dt
end

function M.velocity(p)
    local v = UGCGenericCharacterSystem.GetCurrentVelocity(p)
    if not v then return 0 end
    return math.sqrt(v.X*v.X+v.Y*v.Y+v.Z*v.Z)
end

-- A move request captured before the target moved can be reached early: the
-- character then stands still until the next cadence tick, which reads as a
-- pause right before contact. Re-path at once whenever it is holding short, and
-- start the next path before it reaches a destination the target has left.
local HoldSlack, HoldSpeed, HoldRetry = 10, 20, 0.2
local EarlyGoal, EarlyDrift = 250, 50

function M.moveTick(task,p,position,speed,dt)
    task.MoveElapsed = (task.MoveElapsed or 100)+dt
    task.HoldElapsed = (task.HoldElapsed or 0)+dt
    local now = p:K2_GetActorLocation()
    local due = task.MoveElapsed >= M.config(p,"HTMoveInterval")
    local holding = task.MoveIssued and task.HoldElapsed >= HoldRetry
        and M.velocity(p) < HoldSpeed
        and M.distance(now,position) > HoldSlack
    local early = task.Goal and M.distance(now,task.Goal) <= EarlyGoal
        and M.distance(position,task.Goal) > EarlyDrift
    if not due and not holding and not early then return end
    task.MoveElapsed, task.HoldElapsed, task.MoveIssued = 0, 0, true
    task.Goal = {X=position.X,Y=position.Y,Z=position.Z}
    M.move(p,position,speed)
    if task.LastPosition and M.distance(now,task.LastPosition)<1 then
        task.Stalled = (task.Stalled or 0)+M.config(p,"HTMoveInterval")
        if task.Stalled >= 5 then
            M.log(p,"nav","Navigation stalled; retain target/waypoint and retry")
        end
    else task.Stalled = 0 end
    task.LastPosition = {X=now.X,Y=now.Y,Z=now.Z}
end

function M.begin(task,p,branch)
    if not p:HasAuthority() then task:FinishExecute(false); return false end
    task.MoveElapsed, task.LastPosition, task.Stalled = 100,nil,0
    task.MoveIssued, task.HoldElapsed, task.Goal = nil, 0, nil
    M.data(p)
    M.log(p,"branch:"..branch,"BT task: "..branch)
    return true
end

function M.abort(task,p)
    if M.valid(p) and p:HasAuthority() then
        M.stop(p)
    end
    task:FinishAbort()
end

return M
