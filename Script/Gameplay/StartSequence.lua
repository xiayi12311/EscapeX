-- Local open-match LevelSequence + server control locks (TeacherShow/Capture pattern).
-- Play is client-local; freeze/restore is authority-only via PC ServerRPCs.
local M = {}
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local VoiceOverConfig = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverConfig')
local BgmService = UGCGameSystem.UGCRequire('Script.Gameplay.BGM.BgmService')
local GroundRouteView = UGCGameSystem.UGCRequire('Script.Gameplay.Route.GroundRouteView')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local SfxMonitor = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxMonitor')

local DEFAULT_RELATIVE_PATH = 'Asset/Sequences/LS_Start.LS_Start'
-- 缓存已异步预加载的开场序列资产，避免 PlayLocal 时同步 LoadObject 冲刷异步加载队列。
local preloadedSequences = {}

-- 按配置与实测时长计算开场三条广播的延迟，VO002/VO003 依次接在上一条播完之后。
local function buildOpeningSteps()
    local settings = VoiceOverConfig.OpeningSequence or {}
    local entries = VoiceOverConfig.Entries or {}
    local firstDelay = tonumber(settings.BellDelaySeconds) or 0
    local function audioSeconds(id)
        local entry = entries[id]
        local seconds = entry and tonumber(entry.AudioDuration)
        return seconds or 0
    end
    local secondDelay = firstDelay + audioSeconds('VO001') + (tonumber(settings.RepeatGapSeconds) or 0)
    local thirdDelay = secondDelay + audioSeconds('VO002') + (tonumber(settings.GlitchGapSeconds) or 0)
    return {
        {Id = 'VO001', Delay = firstDelay},
        {Id = 'VO002', Delay = secondDelay},
        {Id = 'VO003', Delay = thirdDelay},
    }
end

-- Same tags as CaptureService / BP_TeacherShowTrigger. SetDynamicStateDisabled is
-- reference-counted per tag, so our GameMode-owned locks stack with theirs.
local controlTags = {
    'PawnState.Movement.Walking', 'PawnState.Action.Sprint',
    'PawnState.Action.Jump', 'PawnState.Action.Vault',
    'PawnState.Action.HoldWeapon', 'PawnState.Action.HoldGrenade',
    'PawnState.Action.MeleeAttack', 'PawnState.Action.Pick',
    'PawnState.Action.SwitchWeapon', 'PawnState.Action.UseConsumables',
    'PawnState.Gun.GunFire', 'PawnState.Gun.GunADS',
    'PawnState.Pose.Crouch', 'PawnState.Pose.Prone',
}

local function valid(o)
    return o ~= nil and KismetSystemLibrary.IsValid(o)
end

local function stopPawnMotion(pawn)
    if not valid(pawn) then return end
    local move = pawn.CharacterMovement
    if valid(move) then
        move:StopMovementImmediately()
    end
end

local function setPlayerFrozen(gm, pawn, frozen)
    if not valid(pawn) then return false end
    gm.StartSequenceFreezeLocks = gm.StartSequenceFreezeLocks or {}
    if frozen then
        if gm.StartSequenceFreezeLocks[pawn] then return true end
        local acquired = {}
        local ok, err = pcall(function()
            for _, tag in ipairs(controlTags) do
                assert(UGCGameplayTagSystem.IsValidTag(tag), 'invalid start-sequence control tag: ' .. tag)
                UGCPersistEffectSystem.SetDynamicStateDisabled(pawn, tag, true, true)
                acquired[#acquired + 1] = tag
            end
        end)
        gm.StartSequenceFreezeLocks[pawn] = acquired
        if not ok then
            for _, tag in ipairs(acquired) do
                UGCPersistEffectSystem.SetDynamicStateDisabled(pawn, tag, false, false)
            end
            gm.StartSequenceFreezeLocks[pawn] = nil
            ugcprint('[StartSequence] control lock failed: ' .. tostring(err))
            return false
        end
        stopPawnMotion(pawn)
        return true
    end
    local tags = gm.StartSequenceFreezeLocks[pawn]
    if not tags then return true end
    for _, tag in ipairs(tags) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(pawn, tag, false, false)
    end
    gm.StartSequenceFreezeLocks[pawn] = nil
    return true
end

-- 按单个玩家控制器独立冻结其对应 Pawn，避免多人加载节奏不同时互相拖延解冻时机。
function M.ServerFreezePlayer(gm, controller)
    if not (valid(gm) and gm:HasAuthority() and valid(controller)) then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if not valid(pawn) then return end
    gm.StartSequenceFrozenByController = gm.StartSequenceFrozenByController or {}
    if gm.StartSequenceFrozenByController[controller] == pawn then return end
    if setPlayerFrozen(gm, pawn, true) then
        gm.StartSequenceFrozenByController[controller] = pawn
        ugcprint('[StartSequence] froze player for opening sequence')
    end
end

-- 仅恢复发起结束回报的该名玩家，确保开场过场一结束即可立刻自由移动。
function M.ServerRestorePlayer(gm, controller)
    if not (valid(gm) and gm:HasAuthority() and valid(controller)) then return end
    local map = gm.StartSequenceFrozenByController
    local pawn = (map and map[controller]) or UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if map then map[controller] = nil end
    if valid(pawn) then
        setPlayerFrozen(gm, pawn, false)
        ugcprint('[StartSequence] restored player after opening sequence')
    end
end

--- Authority: legacy batch entry preserved for compatibility; new callers use ServerFreezePlayer.
function M.ServerFreezeAll(gm)
    if not (valid(gm) and gm:HasAuthority()) then return end
    gm.StartSequenceFreezeCount = (gm.StartSequenceFreezeCount or 0) + 1
    if gm.StartSequenceFreezeCount > 1 then return end
    gm.StartSequenceFreezeLocks = {}
    for _, pawn in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        setPlayerFrozen(gm, pawn, true)
    end
    ugcprint('[StartSequence] froze all players for opening sequence')
end

function M.ServerRestoreAll(gm)
    if not (valid(gm) and gm:HasAuthority()) then return end
    local count = gm.StartSequenceFreezeCount or 0
    if count <= 0 then return end
    gm.StartSequenceFreezeCount = count - 1
    if gm.StartSequenceFreezeCount > 0 then return end
    for pawn, _ in pairs(gm.StartSequenceFreezeLocks or {}) do
        setPlayerFrozen(gm, pawn, false)
    end
    gm.StartSequenceFreezeLocks = {}
    ugcprint('[StartSequence] restored all players after opening sequence')
end

local function requestServerFreeze(controller)
    if controller.StartSequenceFreezePlayers == false then return end
    UnrealNetwork.CallUnrealRPC(controller, controller, 'ServerRPC_StartSequenceFreeze')
end

local function requestServerRestore(controller)
    if controller.StartSequenceFreezePlayers == false then return end
    UnrealNetwork.CallUnrealRPC(controller, controller, 'ServerRPC_StartSequenceRestore')
end

local function release(controller)
    if not controller then return end
    if valid(controller.StartSequencePlayer) then
        pcall(function() controller.StartSequencePlayer:Stop() end)
    end
    if valid(controller.StartSequenceActor) then
        pcall(function() controller.StartSequenceActor:K2_DestroyActor() end)
    end
    controller.StartSequencePlayer = nil
    controller.StartSequenceActor = nil
end

-- 在开场说明图期间异步预加载开场 LevelSequence，避免切入过场时同步 LoadObject 卡顿。
function M.PreloadLocal(controller)
    if not valid(controller) or controller ~= UGCGameSystem.GetLocalPlayerController() then return end
    if controller.StartSequenceEnabled == false then return end
    local relative = controller.StartSequencePath
    if type(relative) ~= 'string' or relative == '' then
        relative = DEFAULT_RELATIVE_PATH
    end
    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(relative)
    if valid(preloadedSequences[fullPath]) then return end
    -- AsyncLoadObject 接受字符串路径，在开场说明图期间后台预加载 LS_Start。
    UGCObjectUtility.AsyncLoadObject(fullPath, function(loaded)
        if valid(loaded) then preloadedSequences[fullPath] = loaded end
    end, nil)
end

function M.OnFinished(controller)
    if not valid(controller) then return end
    controller.StartSequencePlayer = nil
    if valid(controller.StartSequenceActor) then
        controller.StartSequenceActor:K2_DestroyActor()
    end
    controller.StartSequenceActor = nil
    if controller == UGCGameSystem.GetLocalPlayerController() then
        -- 过场镜头切回瞬间立即解除本机冻结并刷新地面引导线，不再等待下一次 0.1s 绘制节拍。
        if controller.StartSequenceFreezeRequested then
            controller.StartSequenceFreezeRequested = false
            requestServerRestore(controller)
        end
        GroundRouteView.Refresh(controller)
        -- 排队接续播报苏醒台词 VO004，避免在 LS_Start 裁剪至 10.123s 时掐断正在收尾的 VO003 广播。
        VoiceOver.PlayLocal(controller, 'VO004', 0, {Queue = true})
        -- 广播结束后才进入走廊/教室 BGM，避免压住开场铃声与广播。
        BgmService.NotifyOpeningFinished(controller)
    end
end

--- Play LS_Start (or BP override path) for the local player only.
---@param controller APlayerController
function M.PlayLocal(controller)
    if not valid(controller) then return end
    if controller ~= UGCGameSystem.GetLocalPlayerController() then return end
    if controller.StartSequenceEnabled == false then return end
    if controller.StartSequencePlayed then return end

    local relative = controller.StartSequencePath
    if type(relative) ~= 'string' or relative == '' then
        relative = DEFAULT_RELATIVE_PATH
    end
    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(relative)
    local cached = preloadedSequences[fullPath]
    local sequence = valid(cached) and cached or UE.LoadObject(fullPath)
    if not valid(sequence) then
        ugcprint('[StartSequence] sequence not found: ' .. tostring(fullPath))
        return
    end
    preloadedSequences[fullPath] = sequence

    local playRate = tonumber(controller.StartSequencePlayRate) or 1
    if playRate <= 0 then playRate = 1 end

    local playerClass = UE.LoadClass('/Script/LevelSequence.LevelSequencePlayer')
    local factory = valid(playerClass) and UGCObjectUtility.GetClassDefaultObject(playerClass)
    if not valid(factory) then
        ugcprint('[StartSequence] failed to load LevelSequencePlayer factory')
        return
    end

    release(controller)
    local player, sequenceActor = factory.CreateLevelSequencePlayer(
        controller,
        sequence,
        {
            LoopCount = 0,
            PlayRate = playRate,
            StartTime = 0,
            bRestoreState = controller.StartSequenceRestoreState == true,
        },
        nil
    )
    if not (valid(player) and valid(sequenceActor)) then
        ugcprint('[StartSequence] failed to create LevelSequence player')
        return
    end

    controller.StartSequencePlayed = true
    controller.StartSequencePlayer = player
    controller.StartSequenceActor = sequenceActor
    requestServerFreeze(controller)
    if controller.StartSequenceFreezePlayers ~= false then
        controller.StartSequenceFreezeRequested = true
    end
    player.OnFinished:Add(M.OnFinished, controller)
    player:Play()
    -- 按配置与实测时长计算开场三条广播的延迟，VO002/VO003 依次接在上一条播完之后。
    local steps = buildOpeningSteps()
    -- 清理旧的开场音效定时器，防止重复起播残留。
    local function clearOpeningSfxTimers(ctrl)
        for _, timer in ipairs(ctrl.OpeningSfxTimers or {}) do
            UGCTimerUtility.RemoveLuaTimer(timer)
        end
        ctrl.OpeningSfxTimers = {}
    end
    clearOpeningSfxTimers(controller)
    -- 开播瞬间响起上课铃（S_ClassBegin）并启动走廊日光灯电流底噪（S_Electric）。
    Sfx.PlayLocal(controller, 'S_ClassBegin')
    SfxMonitor.StartCorridorElectric(controller)
    -- 广播接通（VO001 前）与第三次变调前（VO003 前）各播放一次喇叭杂音（S_Radio）。
    local radioDelays = {
        math.max(0.05, (steps[1] and steps[1].Delay or 0.5) - 0.10),
        math.max(0.20, (steps[3] and steps[3].Delay or 7.0) - 0.35),
    }
    for _, delay in ipairs(radioDelays) do
        local timer = UGCTimerUtility.CreateLuaTimer(delay, function()
            if valid(controller) then Sfx.PlayLocal(controller, 'S_Radio') end
        end, false, 'EscapeX.SFX.OpeningRadio')
        controller.OpeningSfxTimers[#controller.OpeningSfxTimers + 1] = timer
    end
    -- 开播后按配置延迟依次播报开场广播（VO001 -> VO002 -> VO003）。
    VoiceOver.PlaySequenceLocal(controller, steps)
    ugcprint('[StartSequence] playing ' .. tostring(relative))
end

function M.StopLocal(controller)
    if not valid(controller) then return end
    if controller ~= UGCGameSystem.GetLocalPlayerController() then return end
    for _, timer in ipairs(controller.OpeningSfxTimers or {}) do
        UGCTimerUtility.RemoveLuaTimer(timer)
    end
    controller.OpeningSfxTimers = nil
    release(controller)
    VoiceOver.StopLocal(controller)
    SfxMonitor.StopCorridorElectric(controller)
    if controller.StartSequenceFreezeRequested then
        controller.StartSequenceFreezeRequested = false
        requestServerRestore(controller)
    end
end

return M
