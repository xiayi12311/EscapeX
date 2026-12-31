-- Engine adapter for capture/carry/imprison. Public entry points are server-only;
-- all gameplay decisions live in CaptureManager. This file only translates between
-- the manager and the engine: player lookups, replicated payloads, attachment, states.
local Manager = UGCGameSystem.UGCRequire('Script.Gameplay.Capture.CaptureManager')
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Capture.CaptureConfig')
local HT = UGCGameSystem.UGCRequire('Script.AI.HeadTeacher.HTCommon')
local Presentation = UGCGameSystem.UGCRequire('Script.Gameplay.Capture.CapturePresentation')
local GMState = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMPlayerState')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local Service = {}

local LOG = '[HTCapture]'
local active = nil        -- the manager owned by the GameMode, kept for emit's error paths

local function log(text) ugcprint(LOG .. ' ' .. tostring(text)) end
local function valid(o) return o ~= nil and KismetSystemLibrary.IsValid(o) end

-- Measured 2026-10-26 on this DS: UGCGameSystem.GetServerTimeSec() returns whole epoch
-- seconds (two samples 0.1s apart differ by 0.000000), so every sub-second rule silently
-- degenerates to a 1-second throttle (struggle interval, pickup/put-down beats, rescue
-- duration). GetTimeSeconds is the float world clock: same reading as
-- KismetSystemLibrary.GetGameTimeInSeconds, 0.100220 over 0.1s.
local clockWarned = false
local function makeClock(world)
    return function()
        local ok, t = pcall(function() return UGCGameSystem.GetTimeSeconds(world) end)
        if ok and type(t) == 'number' then return t end
        -- A frozen clock silently stops every timer in the state machine, so say it once.
        if not clockWarned then
            clockWarned = true
            log('CLOCK UNAVAILABLE (GetTimeSeconds failed): all capture timings are frozen')
        end
        return 0
    end
end

local function pawnOf(key)
    local ok, pawn = pcall(function() return UGCGameSystem.GetPlayerPawnByPlayerKey(key) end)
    if not ok or not valid(pawn) then return nil end
    return pawn
end

local function keyOf(controller)
    if not valid(controller) then return -1 end
    local ok, key = pcall(function()
        return UGCGameSystem.GetPlayerKeyByPlayerController(controller)
    end)
    if ok and type(key) == 'number' then return key end
    return -1
end

-- The captured player must be alive and still in the round. Health alone is not
-- enough: an eliminated player keeps a valid pawn handle for a short while.
local function validatePlayer(key)
    local pawn = pawnOf(key)
    if not pawn then return false, 'PLAYER_UNAVAILABLE' end
    local okAlive, alive = pcall(function() return UGCPlayerStateSystem.IsAlive(key) end)
    if not (okAlive and alive) then return false, 'PLAYER_DEAD' end
    local okExit, exited = pcall(function() return UGCPlayerStateSystem.IsExit(key) end)
    if okExit and exited then return false, 'PLAYER_UNAVAILABLE' end
    return true
end

-- A rescuer has to be a living player standing inside the post's radius.
local function validateRescuer(post, key, radius)
    local pawn = pawnOf(key)
    if not pawn then return false, 'RESCUER_UNAVAILABLE' end
    local okAlive, alive = pcall(function() return UGCPlayerStateSystem.IsAlive(key) end)
    if not (okAlive and alive) then return false, 'RESCUER_DEAD' end
    if not (post and valid(post.actor) and valid(post.actor.BindPoint)) then
        return false, 'POST_UNAVAILABLE'
    end
    local point = post.actor.BindPoint:K2_GetComponentLocation()
    local p = pawn:K2_GetActorLocation()
    local dx, dy, dz = p.X - point.X, p.Y - point.Y, p.Z - point.Z
    if dx * dx + dy * dy + dz * dz > radius * radius then return false, 'RESCUER_TOO_FAR' end
    return true
end

-- Imprisonment also activates the engine's team-damage punishment warning. Gameplay
-- capture instead owns one disable reference per action (raw/api/1947713df52a.json).
-- Removing our references preserves locks owned by other skills. Interacting stays
-- enabled so the prisoner can still use the native break-free button.
local controlTags = {
    'PawnState.Movement.Walking', 'PawnState.Action.Sprint',
    'PawnState.Action.Jump', 'PawnState.Action.Vault',
    'PawnState.Action.HoldWeapon', 'PawnState.Action.HoldGrenade',
    'PawnState.Action.MeleeAttack', 'PawnState.Action.Pick',
    'PawnState.Action.SwitchWeapon', 'PawnState.Action.UseConsumables',
    'PawnState.Gun.GunFire', 'PawnState.Gun.GunADS',
    'PawnState.Pose.Crouch', 'PawnState.Pose.Prone',
}
local controlLocks = {}
local function setFrozen(pawn, frozen)
    if pawn == nil then return false end
    if not valid(pawn) then controlLocks[pawn] = nil; return false end
    if frozen and controlLocks[pawn] then return true end
    if not frozen then
        local tags = controlLocks[pawn]
        if not tags then return true end
        for _, tag in ipairs(tags) do
            UGCPersistEffectSystem.SetDynamicStateDisabled(pawn, tag, false, false)
        end
        controlLocks[pawn] = nil
        return true
    end
    local acquired = {}
    local ok, err = pcall(function()
        for _, tag in ipairs(controlTags) do
            assert(UGCGameplayTagSystem.IsValidTag(tag), 'invalid capture control tag: ' .. tag)
            UGCPersistEffectSystem.SetDynamicStateDisabled(pawn, tag, true, true)
            acquired[#acquired + 1] = tag
        end
    end)
    controlLocks[pawn] = acquired
    if not ok then
        setFrozen(pawn, false)
        log('capture control lock failed: ' .. tostring(err))
        return false
    end
    return true
end

local function setInvincible(pawn, on)
    if not valid(pawn) then return end
    local ok, applied = pcall(GMState.SetCaptureInvincible, pawn, on)
    if not ok or not applied then log('Could not change capture invincibility: '..tostring(applied)) end
end

-- The UGCPlayerPawnSystem wrapper leaves native optional arguments unset in this
-- build, so a client-side call logs ShouldShowPrompt but never commits. The DS
-- character implementation accepts the complete signature and replicates the pose.
local function forceStanding(pawn)
    if not valid(pawn) then return false end
    if pawn.PoseState == ESTEPoseState.Stand then return true end
    local ok, changed = pcall(function()
        return pawn:SwitchPoseState(ESTEPoseState.Stand, true, true, false, false)
    end)
    if not ok or changed == false then
        log('force standing failed: ' .. tostring(changed))
        return false
    end
    log('forced captured player to stand before applying control locks')
    return true
end

-- Server-side attach keeps the authoritative position glued to the carrier. The
-- owning client attaches its own pawn locally for the visual (CapturePresentation):
-- measured 2026-10-26 that a server-only attach tracks on the server but does not
-- move the player on their own screen, so both ends must attach.
local function attach(pawn, actor, socketName)
    if not (valid(pawn) and valid(actor)) then return false, 'INVALID_ACTOR' end
    if socketName and socketName ~= '' and valid(actor.Mesh) then
        local okSocket, exists = pcall(function() return actor.Mesh:DoesSocketExist(socketName) end)
        if not (okSocket and exists) then return false, 'SOCKET_MISSING' end
        local ok, err = pcall(function() return pawn:K2_AttachToActor(actor, socketName, 2, 2, 2, false) end)
        if not ok then return false, tostring(err) end
        if err == false then return false, 'ATTACH_RETURNED_FALSE' end
        return true
    end
    if valid(actor.BindPoint) then
        local ok, err = pcall(function()
            return pawn:K2_AttachToComponent(actor.BindPoint, '', 2, 2, 2, false)
        end)
        if not ok then return false, tostring(err) end
        if err == false then return false, 'ATTACH_RETURNED_FALSE' end
        return true
    end
    return false, 'NO_ATTACH_TARGET'
end

local function detach(pawn)
    if not valid(pawn) then return end
    pcall(function() return pawn:K2_DetachFromActor(2, 2, 2) end)
end

-- Measured 2026-10-26: while attached, the carried pawn kept simulating Walking
-- (CharacterMovement.UpdatedComponent is the same RootComponent that is attached,
-- MovementMode=1 on both ends), and its relative offset drifted monotonically by
-- hundreds of centimetres as the carrier walked. A carried body must not run its own
-- ground movement; restore it only after the detach, on every exit path.
local movementTicks = {} -- pawn -> tick state owned by this capture
local function setSimulatedMovement(pawn, on)
    if not valid(pawn) then if pawn then movementTicks[pawn] = nil end; return end
    local ok, err = pcall(function()
        local cm = pawn.CharacterMovement
        if cm == nil then error('captured pawn has no CharacterMovement') end
        if not on then
            if movementTicks[pawn] == nil then
                movementTicks[pawn] = {enabled = cm:IsComponentTickEnabled()}
            end
            cm:SetMovementMode(0) -- MOVE_None
            -- Native 2026-10-27: None alone still drifted ~7 m in 8 s. Suspending
            -- movement Tick on both ends removed it (DS 0, client <0.003 cm).
            cm:SetComponentTickEnabled(false)
        else
            cm:SetMovementMode(1) -- Walking, after detach
            local saved = movementTicks[pawn]
            if saved then
                cm:SetComponentTickEnabled(saved.enabled)
                movementTicks[pawn] = nil
            end
        end
    end)
    if not ok then log('setSimulatedMovement(' .. tostring(on) .. ') failed: ' .. tostring(err)) end
end

-- Carrier jitter during escort: the hung player capsule overlaps the monster body.
-- Channel ignore on BeginPlay is not enough once the pawn is attached on-side;
-- mutual IgnoreActorWhenMoving + NoCollision on the pawn capsule removes the shove.
local carryPairs = {} -- pawn -> {monster=, capsuleEnabled=}
local function setMoveIgnore(comp, actor, ignore)
    if not (valid(comp) and valid(actor)) then return end
    pcall(function() return comp:IgnoreActorWhenMoving(actor, ignore == true) end)
end

local function setCarryPairCollision(pawn, monster, enable)
    if not valid(pawn) then
        if pawn then carryPairs[pawn] = nil end
        return
    end
    if enable then
        if not valid(monster) then return end
        local saved = carryPairs[pawn]
        if not saved then
            local enabled = 3
            pcall(function()
                if valid(pawn.CapsuleComponent) then
                    enabled = pawn.CapsuleComponent:GetCollisionEnabled()
                end
            end)
            carryPairs[pawn] = {monster = monster, capsuleEnabled = enabled}
        else
            saved.monster = monster
        end
        setMoveIgnore(pawn.CapsuleComponent, monster, true)
        setMoveIgnore(monster.CapsuleComponent, pawn, true)
        if valid(monster.HitBox) then setMoveIgnore(monster.HitBox, pawn, true) end
        pcall(function()
            if valid(pawn.CapsuleComponent) then
                pawn.CapsuleComponent:SetCollisionEnabled(0) -- NoCollision
            end
        end)
        HT.ignorePlayers(monster)
    else
        local saved = carryPairs[pawn]
        local m = monster or (saved and saved.monster)
        if valid(m) then
            setMoveIgnore(pawn.CapsuleComponent, m, false)
            setMoveIgnore(m.CapsuleComponent, pawn, false)
            if valid(m.HitBox) then setMoveIgnore(m.HitBox, pawn, false) end
        end
        local restore = (saved and saved.capsuleEnabled) or 3
        pcall(function()
            if valid(pawn.CapsuleComponent) then
                pawn.CapsuleComponent:SetCollisionEnabled(restore)
            end
        end)
        carryPairs[pawn] = nil
    end
end

-- BindPoint cannot be raised through the editor scripting layer (RelativeLocation is
-- a struct property this binding refuses to set), so the bind height is a post
-- variable applied after attaching. Designers can also move BindPoint in the BP.
local function applyBindOffset(pawn, offset)
    if not valid(pawn) then return false end
    if not offset or offset == 0 then return true end
    local ok, err = pcall(function()
        return pawn:K2_SetActorRelativeLocation({X = 0, Y = 0, Z = offset}, false, {}, true)
    end)
    if not ok then log('bind offset failed: ' .. tostring(err)) end
    return ok
end

local function bindHeight(post)
    if post and valid(post.actor) then
        local v = post.actor.BindHeightOffset
        if type(v) == 'number' then return v end
    end
    return Config.Defaults.BindHeightOffset
end

-- Hang pose on the carrier after SnapToTarget attach. Actor-space centimetres /
-- degrees; HTCarryOffset* blueprint vars override HTCommon.Defaults per instance.
local function carryOffsetOf(monster)
    return {
        X = HT.config(monster, 'HTCarryOffsetX'),
        Y = HT.config(monster, 'HTCarryOffsetY'),
        Z = HT.config(monster, 'HTCarryOffsetZ'),
        Pitch = HT.config(monster, 'HTCarryOffsetPitch'),
        Yaw = HT.config(monster, 'HTCarryOffsetYaw'),
        Roll = HT.config(monster, 'HTCarryOffsetRoll'),
    }
end

local function applyCarryOffset(pawn, offset)
    if not valid(pawn) or type(offset) ~= 'table' then return true end
    local x = tonumber(offset.X) or 0
    local y = tonumber(offset.Y) or 0
    local z = tonumber(offset.Z) or 0
    local pitch = tonumber(offset.Pitch) or 0
    local yaw = tonumber(offset.Yaw) or 0
    local roll = tonumber(offset.Roll) or 0
    local ok, err = pcall(function()
        return pawn:K2_SetActorRelativeLocation({X = x, Y = y, Z = z}, false, {}, true)
    end)
    if not ok then log('carry offset location failed: ' .. tostring(err)); return false end
    if pitch ~= 0 or yaw ~= 0 or roll ~= 0 then
        ok, err = pcall(function()
            return pawn:K2_SetActorRelativeRotation(
                {Pitch = pitch, Yaw = yaw, Roll = roll}, false, {}, true)
        end)
        if not ok then log('carry offset rotation failed: ' .. tostring(err)); return false end
    end
    return true
end

local function placeAt(pawn, location)
    if not (valid(pawn) and location) then return false end
    -- bTeleport is required: UGCActorComponentUtility.SetActorLocation does not
    -- move Pawns (measured, recipes/chase-moveto-stutter.md).
    local ok, err = pcall(function() return pawn:K2_SetActorLocation(location, false, {}, true) end)
    if not ok then log('place failed: ' .. tostring(err)) end
    return ok
end

-- Replicated payloads. Whole-table replacement, one atomic synced field per actor
-- (same contract as the searchable desk). The monster only advertises a holder while
-- it is actually carrying: once the player is bound, the post owns them, and leaving
-- a stale "Imprisoned" on the monster would outlive the escort forever.
local function publishMonster(monster, data)
    if not valid(monster) then return end
    local held = (data.State == 'Grabbing' or data.State == 'Carrying' or data.State == 'PuttingDown')
    local current = monster.HTCaptureState
    if not held then
        -- The monster is freed from a session as soon as the player is bound, so it can
        -- be escorting somebody new when an older session finally releases. Never clear
        -- another session's state.
        if current and current.SessionId and current.SessionId ~= data.SessionId then return end
        monster.HTCaptureState = {PlayerKey = -1, Stage = 'None', SessionId = -1,
            Revision = data.Revision,
            VisionSignature = current and current.VisionSignature,
            VisionPlayerKeys = current and current.VisionPlayerKeys,
            VisionProgress = current and current.VisionProgress,
            VisionLockedKey = current and current.VisionLockedKey}
        return
    end
    monster.HTCaptureState = {
        SessionId = data.SessionId, PlayerKey = data.PlayerKey, PostId = data.PostId,
        Stage = data.State, Revision = data.Revision, CarrySocket = data.CarrySocket,
        CarryOffsetX = data.CarryOffsetX, CarryOffsetY = data.CarryOffsetY,
        CarryOffsetZ = data.CarryOffsetZ, CarryOffsetPitch = data.CarryOffsetPitch,
        CarryOffsetYaw = data.CarryOffsetYaw, CarryOffsetRoll = data.CarryOffsetRoll,
        VisionSignature = current and current.VisionSignature,
        VisionPlayerKeys = current and current.VisionPlayerKeys,
        VisionProgress = current and current.VisionProgress,
        VisionLockedKey = current and current.VisionLockedKey,
    }
end

local function publishPost(post, data)
    if not valid(post.actor) then return end
    -- SessionId must ride on every payload, including Free: the client's staleness guard
    -- treats a new session as permission to accept a lower revision, which is what
    -- happens after the service is rebuilt without restarting the clients.
    if data.State ~= 'Imprisoned' then
        post.actor.PrisonState = {PlayerKey = -1, State = 'Free', PostId = post.id,
            SessionId = data.SessionId, Revision = data.Revision}
        return
    end
    -- Durations, not absolute timestamps: the world clock restarts per machine, so a
    -- client-side countdown built from server time would be wrong. Enforcement stays on
    -- the server regardless of what a display shows.
    local wait = nil
    if data.StruggleExpiresAt then
        wait = math.max(0, data.StruggleExpiresAt - UGCGameSystem.GetTimeSeconds(post.actor) )
    end
    local rescueLeft = nil
    if data.RescueEndsAt then
        rescueLeft = math.max(0, data.RescueEndsAt - UGCGameSystem.GetTimeSeconds(post.actor))
    end
    post.actor.PrisonState = {
        PlayerKey = data.PlayerKey, State = data.State, PostId = post.id,
        SessionId = data.SessionId,
        Revision = data.Revision, Struggle = data.Struggle, StruggleNeed = data.StruggleNeed,
        StruggleDecayPerSecond = data.StruggleDecayPerSecond,
        StruggleReady = data.StruggleReady, StruggleWaitSeconds = wait,
        RescuerKey = data.RescuerKey, RescueSeconds = rescueLeft,
        RescueDuration = data.RescueDuration,
    }
end

local function failSession(sessionId, reason)
    if not active then
        log('cannot fail session ' .. tostring(sessionId) .. ': service already shut down')
        return
    end
    active:Release(sessionId, reason)
    active:FlushEvents()
end

-- Cleanup has to target the pawn that was captured, not whatever GetPlayerPawnByPlayerKey
-- happens to return at release time (respawn or a transient lookup failure would otherwise
-- leave the frozen/invincible flags set on the old pawn forever).
local pawnsBySession = {}
local function pawnFor(data)
    local cached = pawnsBySession[data.SessionId]
    if cached and valid(cached) then return cached end
    local pawn = pawnOf(data.PlayerKey)
    if pawn then pawnsBySession[data.SessionId] = pawn end
    return pawn
end

-- 被绑时判断场上是否还有另一名在线、存活、未退局且未被抓捕/囚禁的队友。
local function hasFreeTeammate(capturedKey)
    local manager = active
    if not manager then return false end
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(key) == 'number' and key >= 0 and key ~= capturedKey then
                local ok = validatePlayer(key)
                if ok and not manager:IsBusy(key) then
                    return true
                end
            end
        end
    end
    return false
end

local function emit(data, kind, reason, post, monster)
    local pawn = pawnFor(data)
    if kind == 'SessionStarted' then
        -- Capture starts from any locomotion pose. Leave crouch/prone before the
        -- control locks are applied so the standing transition cannot be rejected.
        if not forceStanding(pawn) then
            failSession(data.SessionId, 'FORCE_STAND_FAILED')
            return
        end
        -- Freeze at the grab itself: waiting for Carrying leaves the pickup window open
        -- and the player can walk out of reach before being attached.
        if not setFrozen(pawn, true) then
            failSession(data.SessionId, 'CONTROL_LOCK_FAILED')
            return
        end
        setInvincible(pawn, true)
        -- Keep player visible during grab (no SetActorHiddenInGame).
        setCarryPairCollision(pawn, monster, true)
        -- 抓捕瞬间在目标/班主任位置定位播低频抓捕音（S_Grab）。
        local grabHost = valid(pawn) and pawn or monster
        if valid(grabHost) then
            Sfx.PlayAtLocationAll(grabHost, 'S_Grab', grabHost:K2_GetActorLocation())
        end
    elseif kind == 'Carrying' then
        Presentation.SetConcealed(pawn, false)
        setSimulatedMovement(pawn, false)
        setCarryPairCollision(pawn, monster, true)
        local ok, err = attach(pawn, monster, data.CarrySocket)
        if not ok then
            log('server carry attach failed (' .. tostring(err) .. '); releasing session')
            setSimulatedMovement(pawn, true)
            setCarryPairCollision(pawn, monster, false)
            failSession(data.SessionId, 'CARRY_ATTACH_FAILED')
            -- failSession already emitted Released; publishing the stale Carrying
            -- snapshot afterwards would re-attach the player on their own client.
            return
        end
        if not applyCarryOffset(pawn, data.CarryOffset or carryOffsetOf(monster)) then
            setCarryPairCollision(pawn, monster, false)
            failSession(data.SessionId, 'CARRY_OFFSET_FAILED')
            return
        end
    elseif kind == 'Imprisoned' then
        detach(pawn)
        setCarryPairCollision(pawn, monster, false)
        Presentation.SetConcealed(pawn, false)
        local ok, err = attach(pawn, post and post.actor or nil, nil)
        if not ok then
            -- A post without a usable bind point cannot hold anyone: say so and let
            -- the player go instead of pretending the bind happened.
            log('post bind failed (' .. tostring(err) .. ') for ' .. tostring(post and post.id)
                .. '; releasing player')
            failSession(data.SessionId, 'POST_BIND_FAILED')
            return
        end
        if not applyBindOffset(pawn, bindHeight(post)) then
            failSession(data.SessionId, 'POST_BIND_OFFSET_FAILED')
            return
        end
        -- 绑上柱子时在柱子位置定位播绳索收紧音（S_Rope）。
        local bindHost = (post and valid(post.actor)) and post.actor or pawn
        if valid(bindHost) then
            Sfx.PlayAtLocationAll(bindHost, 'S_Rope', bindHost:K2_GetActorLocation())
        end
        -- 被绑后若仍有自由存活队友在场，全队播报求救台词。
        if hasFreeTeammate(data.PlayerKey) then
            VoiceOver.PlayAll(pawn or (post and post.actor), 'VO017')
        end
    elseif kind == 'Released' then
        Presentation.SetConcealed(pawn, false)
        setFrozen(pawn, false)
        setInvincible(pawn, false)
        detach(pawn)
        setCarryPairCollision(pawn, monster, false)
        setSimulatedMovement(pawn, true)
        -- Only a player who was actually bound gets re-anchored at the post; an escort
        -- that failed halfway must be released where they stand (plan section 7).
        if data.WasBound and post and post.location then
            placeAt(pawn, {X = post.location.X, Y = post.location.Y,
                Z = post.location.Z + bindHeight(post)})
        end
        pawnsBySession[data.SessionId] = nil
        local releaseHost = valid(pawn) and pawn or (post and valid(post.actor) and post.actor or monster)
        if reason == 'RESCUED' then
            if valid(releaseHost) then
                Sfx.PlayAtLocationAll(releaseHost, 'S_Free', releaseHost:K2_GetActorLocation())
                Sfx.PlayAll(releaseHost, 'S_Save')
            end
            Sfx.PlayForPlayer(data.PlayerKey, 'S_Revive')
            VoiceOver.PlayAll(pawn or (post and post.actor), 'VO018')
        elseif reason == 'BROKE_FREE' then
            if valid(releaseHost) then
                Sfx.PlayAtLocationAll(releaseHost, 'S_Free', releaseHost:K2_GetActorLocation())
            end
            VoiceOver.PlayForPlayer(data.PlayerKey, 'VO019')
        end
    end
    publishMonster(monster, data)
    if post then publishPost(post, data) end
    if not pawn and kind ~= 'SessionStarted' then
        log('no pawn handle for player=' .. tostring(data.PlayerKey) .. ' kind=' .. tostring(kind)
            .. '; state bookkeeping only')
    end
    log(string.format('kind=%s player=%s post=%s reason=%s rev=%s', tostring(kind),
        tostring(data.PlayerKey), tostring(data.PostId), tostring(reason), tostring(data.Revision)))
end

function Service.GetManager(gm)
    if not valid(gm) or not gm:HasAuthority() then return nil, 'SERVER_ONLY' end
    return gm.CaptureManager
end

function Service.Setup(gm)
    if not (valid(gm) and gm:HasAuthority()) or gm.CaptureManager then return end
    local clock = makeClock(gm)
    gm.CaptureManager = Manager.new({
        now = clock,
        validatePlayer = validatePlayer,
        validateRescuer = validateRescuer,
        emit = emit,
        log = log,
    }, Config)
    active = gm.CaptureManager
    log(string.format('clock source=%s first read=%.4f', 'UGCGameSystem.GetTimeSeconds', clock()))
    gm.CaptureTimer = UGCTimerUtility.CreateLuaTimer(0.1, function()
        if not valid(gm) or not gm.CaptureManager then return end
        gm.CaptureManager:Update()
    end, true, 'EscapeX.Capture.Update')
    log('server service initialized')
end

function Service.Shutdown(gm)
    if valid(gm) and gm.CaptureManager then
        gm.CaptureManager:ReleaseAll('SERVER_SHUTDOWN')
        gm.CaptureManager = nil
    end
    active = nil
    if valid(gm) and gm.CaptureTimer then
        UGCTimerUtility.RemoveLuaTimer(gm.CaptureTimer)
        gm.CaptureTimer = nil
    end
end

-- Post identity. The blueprint's PostId is an IntProperty (this build's
-- blueprint_add_member_variable maps the 'str' keyword to int and the variable cannot
-- be removed or retyped from the scripting layer), and Lua treats 0 as truthy, so the
-- id must be resolved by type and value - a plain `actor.PostId or name` would make
-- every unconfigured post collide on id 0.
local function postIdOf(actor)
    local configured = actor.PostId
    if type(configured) == 'string' and configured ~= '' then
        return configured
    end
    if type(configured) == 'number' and configured > 0 then
        return tostring(math.floor(configured))
    end
    return KismetSystemLibrary.GetObjectName(actor)
end

function Service.RegisterPost(gm, actor)
    local m, reason = Service.GetManager(gm)
    if not m then return false, reason or 'SERVICE_NOT_READY' end
    if not valid(actor) then return false, 'INVALID_POST' end
    if not valid(actor.BindPoint) then return false, 'POST_MISSING_BIND_POINT' end
    local id = postIdOf(actor)
    local location = actor:K2_GetActorLocation()
    local ok, detail = m:RegisterPost(actor, id, {
        Location = {X = location.X, Y = location.Y, Z = location.Z},
        RescueRadius = actor.RescueRadius,
        RescueDuration = actor.RescueDuration,
        StrugglePresses = actor.StrugglePresses,
    })
    m:FlushEvents()
    if ok then log('post registered id=' .. tostring(id)) end
    return ok, detail
end

function Service.UnregisterPost(gm, actor)
    local m, reason = Service.GetManager(gm)
    if not m then return false, reason or 'SERVICE_NOT_READY' end
    local ok, detail = m:UnregisterPost(actor)
    m:FlushEvents()
    return ok, detail
end

function Service.StartCapture(gm, monster, target)
    local m, reason = Service.GetManager(gm)
    if not m then return false, reason or 'SERVICE_NOT_READY' end
    if not (valid(monster) and valid(target)) then return false, 'INVALID_ACTOR' end
    if GMState.IsInvisible(target) then return false, 'GM_INVISIBLE' end
    local key = UGCGameSystem.GetPlayerKeyByPlayerPawn(target)
    if key == nil or key < 0 then return false, 'INVALID_PLAYER_KEY' end
    local socket = HT.config(monster, 'HTCarrySocket')
    local okSocket, exists = pcall(function()
        return valid(monster.Mesh) and monster.Mesh:DoesSocketExist(socket)
    end)
    if not (okSocket and exists) then return false, 'CARRY_SOCKET_MISSING' end
    -- 只对逃往体育馆阶段生成的班主任取消等待，不影响教室里的抓捕。
    local gymRun = gm.Class2GymRun
    local immediateStruggle = gymRun and gymRun.Teacher == monster
    local started, sessionId = m:StartSession(key, monster, {
        PickupDuration = HT.config(monster, 'HTPickupDuration'),
        PutDownDuration = HT.config(monster, 'HTPutDownDuration'),
        EscortTimeout = HT.config(monster, 'HTEscortTimeout'),
        ImprisonDuration = immediateStruggle and 0 or HT.config(monster, 'HTImprisonDuration'),
        StruggleInterval = HT.config(monster, 'HTStruggleInterval'),
        EscortSpeed = HT.config(monster, 'HTEscortSpeed'),
        ArriveRadius = HT.config(monster, 'HTArriveRadius'),
        CarrySocket = socket,
        CarryOffset = carryOffsetOf(monster),
        CarryOffsetX = HT.config(monster, 'HTCarryOffsetX'),
        CarryOffsetY = HT.config(monster, 'HTCarryOffsetY'),
        CarryOffsetZ = HT.config(monster, 'HTCarryOffsetZ'),
        CarryOffsetPitch = HT.config(monster, 'HTCarryOffsetPitch'),
        CarryOffsetYaw = HT.config(monster, 'HTCarryOffsetYaw'),
        CarryOffsetRoll = HT.config(monster, 'HTCarryOffsetRoll'),
    }, nil)
    m:FlushEvents()
    if started and not m:GetSnapshot(sessionId) then
        return false, 'CONTROL_LOCK_FAILED'
    end
    -- StartSession rejects duplicate/invalid grabs. Notify once, only after the
    -- SessionStarted effects succeeded; later carry/bind/release stages do not reset.
    if started then gm:OnPlayerCaptured(key, sessionId) end
    log((started and 'capture started player=' or 'capture refused player=') .. tostring(key)
        .. ' result=' .. tostring(sessionId))
    return started and true or false, sessionId
end

function Service.SessionOfMonster(gm, monster)
    local m = Service.GetManager(gm)
    if not m then return nil end
    local s = m:SessionOfMonster(monster)
    return s and s.id or nil
end

function Service.Snapshot(gm, sessionId)
    local m = Service.GetManager(gm)
    if not m then return nil end
    return m:GetSnapshot(sessionId)
end

function Service.NearestFreePosts(gm, fromVec, limit)
    local m = Service.GetManager(gm)
    if not m then return {}, 'SERVICE_NOT_READY' end
    return m:NearestFreePosts(fromVec, limit)
end

-- Read-only access to an already claimed post (free-post listings exclude it).
function Service.PostById(gm, postId)
    local m = Service.GetManager(gm)
    if not m then return nil end
    return m.posts[postId]
end

function Service.ClaimPost(gm, sessionId, postId)
    local m = Service.GetManager(gm)
    if not m then return false, 'SERVICE_NOT_READY' end
    local ok, detail = m:ClaimPost(sessionId, postId)
    m:FlushEvents()
    return ok, detail
end

function Service.MarkArrived(gm, sessionId)
    local m = Service.GetManager(gm)
    if not m then return false, 'SERVICE_NOT_READY' end
    local ok, detail = m:MarkArrived(sessionId)
    m:FlushEvents()
    return ok, detail
end

function Service.CancelMonster(gm, monster, reason)
    local m = Service.GetManager(gm)
    if not m then return false, 'SERVICE_NOT_READY' end
    local ok, detail = m:CancelMonster(monster, reason or 'MONSTER_DESTROYED')
    m:FlushEvents()
    return ok, detail
end

function Service.CancelPlayer(gm, playerKeyOrController, reason)
    local m = Service.GetManager(gm)
    if not m then return false, 'SERVICE_NOT_READY' end
    local key = playerKeyOrController
    if type(key) ~= 'number' then key = keyOf(playerKeyOrController) end
    if key == nil or key < 0 then return false, 'INVALID_PLAYER_KEY' end
    local ok, detail = m:CancelPlayer(key, reason or 'PLAYER_UNAVAILABLE')
    m:FlushEvents()
    return ok, detail
end

-- Bound player mashing the post's struggle action.
function Service.Struggle(gm, post, pc)
    local m, reason = Service.GetManager(gm)
    if not m then return false, reason or 'SERVICE_NOT_READY' end
    if not valid(post) then return false, 'INVALID_POST' end
    local key = keyOf(pc)
    if key < 0 then return false, 'INVALID_PLAYER_KEY' end
    local d = m:FindPost(post)
    if not d or not d.session then return false, 'NOT_IMPRISONED' end
    local snapshot = m:GetSnapshot(d.session)
    if not snapshot or snapshot.PlayerKey ~= key then return false, 'NOT_PRISONER' end
    -- count and need are what a progress display consumes
    local ok, count, need = m:RegisterStruggle(key)
    m:FlushEvents()
    return ok, count, need
end

-- Exposed for blueprint shells that must resolve a controller to a PlayerKey in their
-- Check callbacks; keeps the pcall discipline in one place.
function Service.KeyOf(controller)
    return keyOf(controller)
end

-- Same questions the rescue action will be judged by, so the button never offers what
-- the server is about to reject: a player standing just outside the radius would
-- otherwise click, be refused, and see nothing happen.
function Service.CanRescue(gm, post, pc)
    local m = Service.GetManager(gm)
    if not m then return false, 'SERVICE_NOT_READY' end
    if not valid(post) then return false, 'INVALID_POST' end
    local d = m:FindPost(post)
    if not d or not d.session then return false, 'NOT_IMPRISONED' end
    local snapshot = m:GetSnapshot(d.session)
    if not snapshot then return false, 'NOT_IMPRISONED' end
    local key = keyOf(pc)
    if key < 0 then return false, 'INVALID_PLAYER_KEY' end
    if key == snapshot.PlayerKey then return false, 'SELF_RESCUE' end
    if m:IsBusy(key) then return false, 'RESCUER_BUSY' end
    return validateRescuer(d, key, d.rescueRadius)
end

-- Teammate pressing the post's rescue action; progress then runs on the server clock.
function Service.Rescue(gm, post, pc)
    local m, reason = Service.GetManager(gm)
    if not m then return false, reason or 'SERVICE_NOT_READY' end
    if not valid(post) then return false, 'INVALID_POST' end
    local rescuer = keyOf(pc)
    if rescuer < 0 then return false, 'INVALID_PLAYER_KEY' end
    local d = m:FindPost(post)
    if not d or not d.session then return false, 'NOT_IMPRISONED' end
    local snapshot = m:GetSnapshot(d.session)
    if not snapshot then return false, 'NOT_IMPRISONED' end
    local ok, detail = m:StartRescue(snapshot.PlayerKey, rescuer)
    m:FlushEvents()
    return ok, detail
end

-- Elimination and disconnect events hand over either a controller or a pawn; take
-- whichever resolves (same fallback the auto-revive helper uses).
function Service.CancelRescue(gm,post,pc,sessionId)
    local m=Service.GetManager(gm)
    local d=m and m:FindPost(post)
    local s=d and m:GetSession(sessionId)
    if not s or d.session~=sessionId or s.rescuer~=keyOf(pc) then return end
    m:CancelRescue(s.player,'BUTTON_RELEASED')
    m:FlushEvents()
end

function Service.CancelVictim(gm, controller, pawn, reason)
    local key = -1
    local okC, c = pcall(function() return UGCGameSystem.GetPlayerKeyByPlayerController(controller) end)
    if okC and valid(controller) and type(c) == 'number' then key = c end
    if key < 0 then
        local okP, p = pcall(function() return UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn) end)
        if okP and valid(pawn) and type(p) == 'number' then key = p end
    end
    if key < 0 then return false, 'INVALID_PLAYER_KEY' end
    return Service.CancelPlayer(gm, key, reason)
end

-- Read-only helpers for the interaction Check callbacks.
function Service.PrisonerOf(gm, post)
    local m = Service.GetManager(gm)
    if not m then return nil end
    local d = m:FindPost(post)
    if not d or not d.session then return nil end
    return m:GetSnapshot(d.session)
end

function Service.IsBusy(gm, playerKey)
    local m = Service.GetManager(gm)
    if not m then return false end
    return m:IsBusy(playerKey)
end

return Service
