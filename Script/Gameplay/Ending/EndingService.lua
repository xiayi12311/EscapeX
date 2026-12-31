-- 本文件遵循 EscapeX 项目的授权约定。
-- 校门结局服务端权威状态机：串联 Boss 击败触发、阵亡队友自动复活、结局 LS 同步、
-- 校门前全队合照（站位传送/收枪/切第三人称/动作广播/越界守护）与通关结算快照派发。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingConfig')
local Env = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingEnvironment')
local StageSequence = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.StageSequence')
local Weapons = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
local PaidRevive = UGCGameSystem.UGCRequire('Script.Gameplay.Revive.PaidRevive')

local Service = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的服务端诊断日志。
local function log(message)
    ugcprint('[EndingService] ' .. tostring(message))
end

-- 读取权威服务器时钟（秒）；用于与客户端 StageSequence 保持一致的共享时间基准。
local function serverNow(context)
    local gs = UGCGameSystem.GetGameState()
    if valid(gs) then
        return gs:GetServerWorldTimeSeconds()
    end
    return KismetSystemLibrary.GetGameTimeInSeconds(context)
end

-- 在关卡中按 Tag 查找校门合照舞台蓝图实例（BP_SchoolGroupPhotoStage）；缺失返回 nil。
local function findPhotoStage(worldContext)
    local actors = GameplayStatics.GetAllActorsWithTag(worldContext, Config.World.PhotoStageTag, {})
    for _, actor in pairs(actors or {}) do
        if valid(actor) then return actor end
    end
    return nil
end

-- 收集当前所有在线未退局玩家列表，按 PlayerKey 稳定排序以保证 P1~P4 顺序在全端一致。
local function collectOnlinePlayers()
    local rows, seen = {}, {}
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(key) == 'number' and key >= 0 and not seen[key] and not UGCPlayerStateSystem.IsExit(key) then
                seen[key] = true
                local ps = UGCGameSystem.GetPlayerStateByPlayerController(pc)
                local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(key)
                local alive = UGCPlayerStateSystem.IsAlive(key) and valid(pawn) and UGCGenericCharacterSystem.IsAlive(pawn)
                local name = valid(ps) and ps.PlayerName or nil
                if type(name) ~= 'string' or name == '' then
                    name = '同学 ' .. tostring(key)
                end
                rows[#rows + 1] = {
                    Key = key,
                    PC = pc,
                    PS = ps,
                    Pawn = valid(pawn) and pawn or nil,
                    Alive = alive == true,
                    PlayerName = name,
                }
            end
        end
    end
    table.sort(rows, function(a, b) return a.Key < b.Key end)
    return rows
end

-- 取消进行中的付费复活倒计时，并将所有尚未存活的在线队友复活至校门前，保证全员共同参与毕业合照。
local function reviveDownedTeammates(gm)
    if gm.PaidReviveState and gm.PaidReviveState.Sessions then
        local activeKeys = {}
        for key in pairs(gm.PaidReviveState.Sessions) do
            activeKeys[#activeKeys + 1] = key
        end
        for _, key in ipairs(activeKeys) do
            PaidRevive.CancelForEnding(gm, key)
        end
    end

    local reviveLoc = Config.World.AutoReviveLocation
    local methodDesignated = EUGCPlayerRespawnPointSelectionMethod
        and EUGCPlayerRespawnPointSelectionMethod.DesignatedRespawnLocation or 1
    local revived = 0
    for _, row in ipairs(collectOnlinePlayers()) do
        if not row.Alive then
            UGCPlayerPawnSystem.SetDefaultPlayerRespawnPointSelectionMethod(methodDesignated, reviveLoc)
            UGCPlayerPawnSystem.RespawnPlayer(row.Key, 0, false, 0.01)
            revived = revived + 1
            log('Auto-reviving downed player for ending photo key=' .. tostring(row.Key))
        end
    end
    return revived
end

-- 构造复制给所有客户端的 EndingState 表并立即强制网络刷新。
local function publishState(gs, state)
    if not valid(gs) then return end
    gs.EndingState = state
    gs:ForceNetUpdate()
end

-- 清理服务端合影阶段挂起的定时器并恢复被禁用的 Pawn 战斗状态。
local function cleanupPhotoRuntime(runtime)
    if not runtime then return end
    if runtime.PhotoTimer then
        UGCTimerUtility.RemoveLuaTimer(runtime.PhotoTimer)
        runtime.PhotoTimer = nil
    end
    if runtime.BoundsTimer then
        UGCTimerUtility.RemoveLuaTimer(runtime.BoundsTimer)
        runtime.BoundsTimer = nil
    end
    for _, entry in ipairs(runtime.Placed or {}) do
        local pawn = entry.Pawn
        if valid(pawn) then
            for _, state in ipairs(entry.DisabledStates or {}) do
                pawn:SetPawnStateDisabled(state, false, false)
            end
        end
    end
    runtime.Placed = {}
end

-- 将单名玩家传送至指定合影站位，收起手持武器、切换第三人称并禁用开火与近战状态。
local function placePlayerForPhoto(runtime, row, slotPoint, cameraLocation)
    local pawn = row.Pawn
    local pc = row.PC
    if not valid(pawn) or not valid(pc) or not valid(pawn.CapsuleComponent) then
        return nil
    end
    local halfHeight = pawn.CapsuleComponent:GetScaledCapsuleHalfHeight() or 88
    local target = Vector.New(slotPoint.X, slotPoint.Y, slotPoint.Z + halfHeight + 4)
    local facing = KismetMathLibrary.FindLookAtRotation(target, Vector.New(cameraLocation.X, cameraLocation.Y, target.Z))

    if valid(pawn.CharacterMovement) then
        pawn.CharacterMovement:StopMovementImmediately()
    end
    -- 先尝试带扫掠的安全传送，若因边缘阻挡失败则直接精确放置到预设空旷站位，避免漏人。
    if not pawn:K2_TeleportTo(target, facing) then
        pawn:K2_SetActorLocationAndRotation(target, facing, false, {}, true)
    end

    local controlRot = pc:GetControlRotation()
    local wasFPP = UGCPlayerPawnSystem.GetIsFPP(pawn)
    local wasCrouching = pawn:IsCrouching()
    if wasFPP then
        UGCPlayerPawnSystem.SetIsFPP(pawn, false, true)
    end
    pc:SetControlRotation(facing)

    -- 收起当前武器并取消进行中的切枪，确保合照时角色保持空手自然姿态。
    Weapons.CancelSwitch(pc)
    Weapons.Holster(pawn, true)

    local disabledStates = {}
    for _, pawnState in ipairs({EPawnState.GunFire, EPawnState.MeleeAttack}) do
        if not pawn:IsPawnStateDisabled(pawnState) then
            pawn:SetPawnStateDisabled(pawnState, true, true)
            disabledStates[#disabledStates + 1] = pawnState
        end
    end

    local entry = {
        Key = row.Key,
        PC = pc,
        Pawn = pawn,
        FacingYaw = facing.Yaw,
        bWasFPP = wasFPP == true,
        bWasCrouching = wasCrouching == true,
        ControlRotation = {Pitch = controlRot.Pitch, Yaw = controlRot.Yaw, Roll = controlRot.Roll},
        DisabledStates = disabledStates,
    }
    runtime.Placed[#runtime.Placed + 1] = entry
    return entry
end

-- 构造不可变通关结算快照，汇总当前对局全队成员与耗时。
local function buildSettlementSnapshot(runtime, now)
    local rows = {}
    for _, player in ipairs(collectOnlinePlayers()) do
        rows[#rows + 1] = {
            PlayerKey = player.Key,
            PlayerName = player.PlayerName,
            StatusText = '✓ 顺利逃脱',
        }
    end
    return {
        Token = runtime.Token,
        ClearTimeSeconds = math.max(0, math.floor(now or 0)),
        Players = rows,
    }
end

-- 结束校门合影并向全体在线客户端派发通关结算快照。
local function finishGroupPhotoAndSettle(gm, runtime)
    if not valid(gm) or gm.EndingRuntime ~= runtime then return end
    if runtime.Phase == 'Settlement' then return end
    runtime.Phase = 'Settlement'
    cleanupPhotoRuntime(runtime)

    local gs = UGCGameSystem.GetGameState()
    local now = serverNow(gm)
    local snapshot = buildSettlementSnapshot(runtime, now)
    runtime.Snapshot = snapshot

    publishState(gs, {
        Phase = 'Settlement',
        Token = runtime.Token,
        Snapshot = snapshot,
    })

    for _, player in ipairs(collectOnlinePlayers()) do
        if valid(player.PC) then
            UnrealNetwork.CallUnrealRPC(player.PC, player.PC, 'ClientEndingEndGroupPhoto', runtime.Token, true)
            UnrealNetwork.CallUnrealRPC(player.PC, player.PC, 'ClientEndingShowSettlement', snapshot)
        end
    end
    log(string.format('Transitioned to Settlement token=%d players=%d', runtime.Token, #snapshot.Players))
end

-- 结局 LS 结束后进入校门全队合照阶段：传送全队就位、开启 10 秒倒计时与越界拉回守护。
local function startGroupPhoto(gm, runtime)
    if not valid(gm) or gm.EndingRuntime ~= runtime then return end
    runtime.CutsceneTimer = nil

    -- 确保服务端双开门已处于完全敞开且无碰撞状态。
    Env.SetGateOpenServer(gm, 1.0)

    local stage = findPhotoStage(gm)
    if not valid(stage) or not valid(stage.PhotoCapture) then
        log('ERROR: BP_SchoolGroupPhotoStage or PhotoCapture missing, skipping directly to Settlement')
        finishGroupPhotoAndSettle(gm, runtime)
        return
    end

    local slotPoints = stage.GetPlayerSlotLocations and stage:GetPlayerSlotLocations() or nil
    if not slotPoints or #slotPoints < 4 then
        log('ERROR: BP_SchoolGroupPhotoStage player slots incomplete, skipping directly to Settlement')
        finishGroupPhotoAndSettle(gm, runtime)
        return
    end

    local online = collectOnlinePlayers()
    local participants = {}
    for _, row in ipairs(online) do
        if row.Alive and valid(row.Pawn) and #participants < Config.GroupPhoto.MaxPlayers then
            participants[#participants + 1] = row
        end
    end

    if #participants == 0 then
        log('WARN: no alive player pawns available for group photo, proceeding directly to Settlement')
        finishGroupPhotoAndSettle(gm, runtime)
        return
    end

    runtime.Phase = 'GroupPhoto'
    runtime.Placed = {}
    runtime.Participants = participants
    runtime.Poses = {}

    local stageTransform = stage:GetTransform()
    local cameraLoc = stage.PhotoCapture:K2_GetComponentLocation()
    -- 人数少于 4 时居中选用站位，让 1~3 人依然保持画面视觉平衡。
    local slotOrderByCount = {
        [1] = {2},
        [2] = {2, 3},
        [3] = {1, 2, 3},
        [4] = {1, 2, 3, 4},
    }
    local chosenOrder = slotOrderByCount[#participants] or {1, 2, 3, 4}

    local keys = {}
    local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
    for idx, row in ipairs(participants) do
        local slotIndex = chosenOrder[idx] or idx
        local pt = slotPoints[slotIndex]
        local entry = placePlayerForPhoto(runtime, row, pt, cameraLoc)
        if entry then
            row.Placed = entry
            keys[#keys + 1] = row.Key
            local localPt = KismetMathLibrary.InverseTransformLocation(stageTransform, pt)
            minX = math.min(minX, localPt.X)
            maxX = math.max(maxX, localPt.X)
            minY = math.min(minY, localPt.Y)
            maxY = math.max(maxY, localPt.Y)
        end
    end

    local gpCfg = Config.GroupPhoto
    local now = serverNow(gm)
    local captureAt = now + gpCfg.PrepareSeconds + gpCfg.CountdownSeconds
    runtime.CaptureAt = captureAt
    runtime.Stage = stage

    local gs = UGCGameSystem.GetGameState()
    publishState(gs, {
        Phase = 'GroupPhoto',
        Token = runtime.Token,
        CaptureAt = captureAt,
    })

    -- 周期检查越界拉回并保持空手，防止微调走出镜头或误拔武器。
    local marginX = gpCfg.BoundsMarginX or 65
    local marginY = gpCfg.BoundsMarginY or 30
    runtime.BoundsTimer = UGCTimerUtility.CreateLuaTimer(gpCfg.BoundsCheckIntervalSeconds or 0.12, function()
        if not valid(gm) or gm.EndingRuntime ~= runtime or runtime.Phase ~= 'GroupPhoto' then return end
        for _, row in ipairs(participants) do
            local pawn = row.Pawn
            if valid(pawn) and UGCGenericCharacterSystem.IsAlive(pawn) then
                Weapons.Holster(pawn, true)
                local pos = KismetMathLibrary.InverseTransformLocation(stageTransform, pawn:K2_GetActorLocation())
                local clampedX = math.max(minX - marginX, math.min(maxX + marginX, pos.X))
                local clampedY = math.max(minY - marginY, math.min(maxY + marginY, pos.Y))
                if clampedX ~= pos.X or clampedY ~= pos.Y then
                    local worldClamped = KismetMathLibrary.TransformLocation(stageTransform, Vector.New(clampedX, clampedY, pos.Z))
                    pawn:K2_SetActorLocation(worldClamped, true, {}, true)
                end
            end
        end
    end, true, 'EscapeX.EndingPhotoBounds')

    -- 向全体在线客户端下发开拍 RPC（包含观战/未入镜玩家，确保镜头与结算同步）。
    local defaultFacing = participants[1].Placed and participants[1].Placed.FacingYaw or 180
    local allPresent = (#participants == #online)
    for _, row in ipairs(online) do
        if valid(row.PC) then
            local placed = row.Placed
            local payload = {
                Token = runtime.Token,
                Keys = keys,
                CaptureAt = captureAt,
                CountdownSeconds = gpCfg.CountdownSeconds,
                FacingYaw = placed and placed.FacingYaw or defaultFacing,
                bWasFPP = placed and placed.bWasFPP or false,
                bWasCrouching = placed and placed.bWasCrouching or false,
                bAllPresent = allPresent,
                ControlRotation = placed and placed.ControlRotation or {Pitch = 0, Yaw = defaultFacing, Roll = 0},
            }
            UnrealNetwork.CallUnrealRPC(row.PC, row.PC, 'ClientEndingStartGroupPhoto', payload)
        end
    end

    local totalPhotoWait = gpCfg.PrepareSeconds + gpCfg.CountdownSeconds + gpCfg.CaptureGraceSeconds
    runtime.PhotoTimer = UGCTimerUtility.CreateLuaTimer(totalPhotoWait, function()
        finishGroupPhotoAndSettle(gm, runtime)
    end, false, 'EscapeX.EndingPhotoFinish')

    log(string.format('Started GroupPhoto token=%d participants=%d captureAt=%.2f',
        runtime.Token, #participants, captureAt))
end

-- 触发校门结局全流程；在二阶段变异班主任击败或 GM 调试命令调用时生效，重复调用自动幂等忽略。
-- 参数 worldContext 需在服务器端有效；reason 用于日志标识触发来源（如 'BossDefeated' 或 'GM'）。
function Service.Trigger(worldContext, reason)
    local gm = UGCGameSystem.GetGameMode()
    if not valid(gm) or not gm:HasAuthority() then return false, 'not_authority' end
    if gm.EndingRuntime and gm.EndingRuntime.Phase ~= 'Idle' then
        log('Trigger ignored: ending already active phase=' .. tostring(gm.EndingRuntime.Phase))
        return false, 'already_active'
    end

    local gs = UGCGameSystem.GetGameState()
    if not valid(gs) then
        log('ERROR: GameState unavailable when triggering ending')
        return false, 'missing_gamestate'
    end

    gm.EndingTokenSerial = (gm.EndingTokenSerial or 0) + 1
    local token = gm.EndingTokenSerial
    local runtime = {
        Token = token,
        Phase = 'Cutscene',
        Reason = tostring(reason or 'unknown'),
        CutsceneTimer = nil,
        PhotoTimer = nil,
        BoundsTimer = nil,
        Placed = {},
    }
    gm.EndingRuntime = runtime

    -- 立即复活倒地/阵亡队友，使其在 LS 播放期间完成重生并参与随后的校门合影。
    reviveDownedTeammates(gm)

    -- 服务端先确保校门处于闭合初始状态，随后在 6.2s 由双端同步动画平开。
    Env.SetGateOpenServer(gm, 0.0)

    -- 加载并测量 LS_Ending，构建与 StageSequence 一致的共享播放时间轴。
    local seqFullPath = UGCGameSystem.GetUGCResourcesFullPath(Config.Assets.SequencePath)
    local seqObj = UE.LoadObject(seqFullPath)
    local now = serverNow(gm)
    local timeline, waitSeconds = nil, nil
    if valid(seqObj) then
        timeline, waitSeconds = StageSequence.BuildTimeline(gm, seqObj, now)
    else
        log('ERROR: cannot load ending LevelSequence ' .. tostring(seqFullPath))
    end

    if not timeline then
        local dur = Config.Cutscene.FallbackDurationSeconds or 11.5
        timeline = {Path = seqFullPath, StartsAt = now + 0.35, EndsAt = now + 0.35 + dur}
        waitSeconds = 0.35 + dur
    end
    runtime.Timeline = timeline

    publishState(gs, {
        Phase = 'Cutscene',
        Token = token,
        Sequence = timeline,
        WeatherBlendSeconds = Config.Cutscene.WeatherBlendSeconds,
        FogFadeStartSeconds = Config.Cutscene.FogFadeStartSeconds,
        FogFadeDurationSeconds = Config.Cutscene.FogFadeDurationSeconds,
        GateOpenStartSeconds = Config.Cutscene.GateOpenStartSeconds,
        GateOpenDurationSeconds = Config.Cutscene.GateOpenDurationSeconds,
    })

    -- 服务端同步切换全员白天天气，与客户端散雾和花瓣形成一体夜转昼表现。
    Env.ApplyDayWeatherAll(gm, Config.Cutscene.WeatherBlendSeconds)

    runtime.CutsceneTimer = UGCTimerUtility.CreateLuaTimer(waitSeconds, function()
        startGroupPhoto(gm, runtime)
    end, false, 'EscapeX.EndingCutsceneDone')

    log(string.format('Triggered ending token=%d reason=%s startsAt=%.2f endsAt=%.2f',
        token, runtime.Reason, timeline.StartsAt, timeline.EndsAt))
    return true
end

-- 处理客户端选择的合影动作请求，校验阶段、令牌和快门截止窗口后向全体客户端广播该玩家动作。
function Service.SelectPose(gm, pc, token, poseId)
    if not valid(gm) or not gm:HasAuthority() or not valid(pc) then return end
    local runtime = gm.EndingRuntime
    if not runtime or runtime.Phase ~= 'GroupPhoto' or runtime.Token ~= token then return end
    local pose = Config.GroupPhoto.Poses and Config.GroupPhoto.Poses[poseId]
    if not pose then
        log('WARN: rejected unknown photo pose ' .. tostring(poseId))
        return
    end
    local now = serverNow(gm)
    if now >= (runtime.CaptureAt or 0) - (Config.GroupPhoto.PoseLockBeforeShutterSeconds or 0.2) then
        return
    end

    local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key) ~= 'number' or key < 0 then return end
    local matched = false
    for _, row in ipairs(runtime.Participants or {}) do
        if row.Key == key and valid(row.Pawn) and UGCGenericCharacterSystem.IsAlive(row.Pawn) then
            matched = true
            break
        end
    end
    if not matched then return end
    if runtime.Poses[key] == poseId then return end
    runtime.Poses[key] = poseId

    for _, viewer in ipairs(collectOnlinePlayers()) do
        if valid(viewer.PC) then
            UnrealNetwork.CallUnrealRPC(viewer.PC, viewer.PC, 'ClientEndingGroupPhotoPose', token, key, poseId)
        end
    end
end

-- 在新玩家或断线重连玩家登录时同步当前结局天气与已进入的结算界面。
function Service.OnPlayerLogin(gm, pc)
    if not valid(gm) or not gm:HasAuthority() or not valid(pc) then return end
    local runtime = gm.EndingRuntime
    if not runtime or runtime.Phase == 'Idle' then return end
    Env.ApplyDayWeatherForPlayer(pc, 0.2)
    if runtime.Phase == 'Settlement' and runtime.Snapshot then
        UnrealNetwork.CallUnrealRPC(pc, pc, 'ClientEndingShowSettlement', runtime.Snapshot)
    end
end

-- 在 GameMode 卸载时释放所有服务端结局定时器与运行态缓存。
function Service.Shutdown(gm)
    if not valid(gm) then return end
    local runtime = gm.EndingRuntime
    gm.EndingRuntime = nil
    if not runtime then return end
    if runtime.CutsceneTimer then
        UGCTimerUtility.RemoveLuaTimer(runtime.CutsceneTimer)
        runtime.CutsceneTimer = nil
    end
    cleanupPhotoRuntime(runtime)
end

return Service
