-- 本文件遵循 EscapeX 项目的授权约定。
-- 校门结局客户端总控：负责同步播放 LS_Ending 过场、调度散雾/花瓣/双开门/音频/配音/BGM、
-- 抑制干扰战斗 HUD、驱动校门全队合照抓帧（RenderTarget2D + 白闪）以及展示通关结算界面。

local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingConfig')
local Env = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingEnvironment')
local StageSequence = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.StageSequence')
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local BgmService = UGCGameSystem.UGCRequire('Script.Gameplay.BGM.BgmService')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local GlobalHUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local InventoryHUD = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryHUD')
local DefenseWaveHUD = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWaveHUD')
local ShopPresentation = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseShopPresentation')
local PaidReviveView = UGCGameSystem.UGCRequire('Script.Gameplay.Revive.PaidReviveView')

local Client = {}

-- 按本地 PlayerController 弱引用持有结局客户端会话，控制器销毁后自动回收。
local sessions = setmetatable({}, {__mode = 'k'})

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的客户端诊断日志。
local function log(message)
    ugcprint('[EndingClient] ' .. tostring(message))
end

-- 仅当传入控制器为本机有效客户端控制器时返回会话表，服务端或非本地控制器返回 nil。
local function sessionFor(pc)
    if not valid(pc) or KismetSystemLibrary.IsDedicatedServer(pc) then return nil end
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return nil end
    local session = sessions[pc]
    if not session then
        session = {
            pc = pc,
            cutsceneToken = 0,
            cueTimers = {},
            hiddenWidgets = {},
            crosshairHidden = false,
            photoRound = nil,
            photoTexture = nil,
            settlementWidget = nil,
            settlementToken = 0,
        }
        sessions[pc] = session
    end
    return session
end

-- 仅对尚未被本模块压栈的控件增加 1 层高级隐藏计数，确保退出时精准恢复原状。
local function hideWidgetOverlay(session, widget)
    if not valid(widget) or session.hiddenWidgets[widget] then return end
    UGCBlueprintFunctionLibrary.AddAdvancedCollapsedCount(widget, 1)
    session.hiddenWidgets[widget] = true
end

-- 撤销本模块压栈的全部高级隐藏计数与准星隐藏状态。
local function restoreAllOverlays(session)
    for widget in pairs(session.hiddenWidgets) do
        if valid(widget) then
            UGCBlueprintFunctionLibrary.SubAdvancedCollapsedCount(widget, 1)
        end
    end
    session.hiddenWidgets = {}
    if session.crosshairHidden then
        session.crosshairHidden = false
        UGCWidgetManagerSystem.SetCrosshairVisibility(true)
    end
end

-- 抑制原主界面、快捷栏、守点血条、商店、复活窗等战斗干扰 UI；
-- hideGlobalHud 为 false 时保留 GlobalHUD 以展示结局过场配音字幕，合照与结算时一并隐藏。
local function suppressBattleHUD(pc, session, hideGlobalHud)
    ShopPresentation.Close(pc)
    PaidReviveView.Close(pc)
    InventoryHUD.CloseIfOpen(pc)

    hideWidgetOverlay(session, UGCWidgetManagerSystem.GetMainUI())
    hideWidgetOverlay(session, UGCWidgetManagerSystem.GetMainControlUI())
    hideWidgetOverlay(session, UGCWidgetManagerSystem.GetShootingUIPanel())
    hideWidgetOverlay(session, InventoryHUD.GetBarWidget(pc))
    hideWidgetOverlay(session, DefenseWaveHUD.GetWidget(pc))

    if hideGlobalHud then
        hideWidgetOverlay(session, GlobalHUD.GetWidget(pc))
    else
        -- 过场期间隐藏顶部任务条与金币/重要提示，仅保留顶部通用字幕区用于 VO045~VO048 播报。
        for _, subName in ipairs({'PanelLayout', 'GoldPanel', 'CompletionPanel', 'ItemNotices'}) do
            hideWidgetOverlay(session, GlobalHUD.GetSubWidget(pc, subName))
        end
    end

    if not session.crosshairHidden then
        UGCWidgetManagerSystem.SetCrosshairVisibility(false)
        session.crosshairHidden = true
    end
end

-- 清除过场期间挂起的所有本地音画节点定时器。
local function clearCueTimers(session)
    for _, timer in ipairs(session.cueTimers or {}) do
        UGCTimerUtility.RemoveLuaTimer(timer)
    end
    session.cueTimers = {}
end

-- 按相对开播偏移秒数调度单次过场回调；若因迟加入已略过节点，可由 catchUp 决定是否立即补触发。
local function scheduleCue(session, startsAt, offsetSeconds, catchUp, fn)
    local now = Clock.ApproxServerNow(session.pc) or startsAt
    local target = startsAt + offsetSeconds
    local delay = target - now
    if delay <= 0 then
        if catchUp then fn() end
        return
    end
    local timer = UGCTimerUtility.CreateLuaTimer(delay, function()
        if sessions[session.pc] == session then
            fn()
        end
    end, false, 'EscapeX.EndingCue')
    session.cueTimers[#session.cueTimers + 1] = timer
end

-- 在场景中按 Tag 查找校门合照舞台实例（BP_SchoolGroupPhotoStage）。
local function findPhotoStage(pc)
    local actors = GameplayStatics.GetAllActorsWithTag(pc, Config.World.PhotoStageTag, {})
    for _, actor in pairs(actors or {}) do
        if valid(actor) then return actor end
    end
    return nil
end

-- 停止指定玩家当前正在播放的合影动态动作蒙太奇。
local function stopPoseMontage(round, playerKey)
    local playing = round.PoseAnimations[playerKey]
    if playing and valid(playing.Animator) and valid(playing.Montage) then
        playing.Animator:Montage_Stop(0.1, playing.Montage)
    end
    round.PoseAnimations[playerKey] = nil
end

-- 在本机角色网格上播放或快门定格指定玩家的合影动作；bAtShutter 为 true 时跳到最佳定格帧并暂停。
local function playPoseLocal(round, playerKey, bAtShutter)
    local poseId = round.Poses[playerKey]
    local pose = poseId and Config.GroupPhoto.Poses[poseId] or nil
    if not pose or not pose.Animation then return end

    local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(playerKey)
    local mesh = valid(pawn) and pawn:GetMeshComponent() or nil
    local animator = valid(mesh) and mesh:GetAnimInstance() or nil
    if not valid(animator) then return end

    local playing = round.PoseAnimations[playerKey]
    if bAtShutter and playing and playing.Animator == animator and valid(playing.Montage)
        and animator:Montage_IsActive(playing.Montage) then
        animator:Montage_SetPosition(playing.Montage, pose.PhotoTime or 1.0)
        animator:Montage_Pause(playing.Montage)
        return
    end

    stopPoseMontage(round, playerKey)
    local anim = UGCObjectUtility.LoadObject(pose.Animation)
    if not valid(anim) then
        log('ERROR: failed to load pose animation ' .. tostring(pose.Animation))
        return
    end
    local startPos = bAtShutter and (pose.PhotoTime or 1.0) or 0
    local blendIn = bAtShutter and 0 or 0.12
    local montage = animator:PlaySlotAnimationAsDynamicMontage(
        anim, pose.Slot or 'DefaultSlot', blendIn, 0.15, 1, 1, -1, startPos
    )
    if valid(montage) then
        round.PoseAnimations[playerKey] = {Animator = animator, Montage = montage}
        if bAtShutter then
            animator:Montage_Pause(montage)
        end
    end
end

-- 在客户端创建并挂载一个结局 UMG 控件。
local function createOverlayWidget(pc, assetPath, zOrder, interactive)
    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(assetPath)
    local cls = UE.LoadClass(fullPath)
    if not valid(cls) then
        log('ERROR: cannot load widget class ' .. tostring(fullPath))
        return nil
    end
    local widget = UserWidget.NewWidgetObjectBP(pc, cls)
    if not valid(widget) then
        log('ERROR: NewWidgetObjectBP failed for ' .. tostring(fullPath))
        return nil
    end
    widget:AddToViewport(zOrder)
    widget:SetVisibility(interactive and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.HitTestInvisible)
    return widget
end

-- 执行校门合影快门抓帧：创建 768×432 RenderTarget2D、调用 CaptureScene、播放白闪与快门音并停播 MEnd 与 S_Day。
local function capturePhotoNow(pc, session, round)
    local stage = round.Stage
    local capture = valid(stage) and stage.PhotoCapture or nil
    if not valid(capture) then
        log('ERROR: PhotoCapture missing at shutter time')
        return
    end

    local width = Config.GroupPhoto.RenderTargetWidth or 768
    local height = Config.GroupPhoto.RenderTargetHeight or 432
    local rt = KismetRenderingLibrary.CreateRenderTarget2D(
        pc, width, height, ETextureRenderTargetFormat.RTF_RGBA16f, false
    )
    if not valid(rt) then
        log('ERROR: CreateRenderTarget2D returned invalid texture')
        return
    end

    capture.TextureTarget = rt
    capture:CaptureScene()
    session.photoTexture = rt
    pc.EndingPhotoTexture = rt
    log(string.format('Captured group photo RenderTarget2D %dx%d token=%d', width, height, round.Token))

    -- 快门声与全屏白闪，同时结束结局 BGM 与天亮环境底噪以衔接通关结算音效 S_Win。
    Sfx.PlayEndingSfx(pc, 'S_Photo')
    BgmService.NotifyEndingFinished(pc)
    Sfx.StopEndingDayLoop(pc)

    local flash = createOverlayWidget(pc, Config.Assets.FlashWidgetPath, Config.GroupPhoto.FlashZOrder or 10002, false)
    if valid(flash) then
        round.Flash = flash
        local whiteTex = UGCObjectUtility.LoadObject(Config.Assets.FlashTexturePath)
        if valid(whiteTex) and flash.SetFlashTexture then
            flash:SetFlashTexture(whiteTex)
        end
        if flash.PlayFlash then
            flash:PlayFlash(Config.GroupPhoto.FlashDurationSeconds or 0.22)
        end
    end
end

-- 清理客户端本轮校门合影的 UI、定时器与动作蒙太奇；进入结算时保持定机位相机与 HUD 抑制不闪烁。
local function finishLocalGroupPhoto(pc, session, keepPicture, keepStageCamera)
    local round = session.photoRound
    session.photoRound = nil
    if not keepPicture then
        session.photoTexture = nil
        pc.EndingPhotoTexture = nil
    end
    if not round then return end

    if round.MoveForward then
        UGCGameSystem.SetMoveInputEventEnable(pc, false, false)
    end
    if round.Timer then
        UGCTimerUtility.RemoveLuaTimer(round.Timer)
        round.Timer = nil
    end
    if valid(round.HUD) then
        if round.HUD.UnbindControls then round.HUD:UnbindControls() end
        round.HUD:RemoveFromParent()
    end
    if valid(round.Flash) then
        round.Flash:RemoveFromParent()
    end
    for key in pairs(round.PoseAnimations or {}) do
        stopPoseMontage(round, key)
    end
    if valid(round.Pawn) and round.bJumpPressed then
        round.Pawn:StopJumping()
    end
    if not keepStageCamera then
        if round.bLookLocked then
            pc:SetIgnoreLookInput(false)
        end
        if valid(round.Pawn) and UGCGameSystem.GetLocalPlayerPawn() == round.Pawn and round.bWasFPP then
            round.Pawn:LocalSwitchPersonMode(true, false, true)
        end
        local view = valid(round.PreviousView) and round.PreviousView or UGCGameSystem.GetLocalPlayerPawn()
        if valid(view) then
            pc:SetViewTargetWithBlend(view, 0, EViewTargetBlendFunction.VTBlend_Linear, 0, false)
        end
    end
end

-- 校门合影客户端高频刷新：驱动倒计时、P1~P4 头顶标牌投影、快门前 0.17s 定格动作与归零瞬间抓帧。
local function tickGroupPhoto(pc, session, round)
    local gs = UGCGameSystem.GetGameState()
    if not valid(gs) or not valid(round.Stage) then
        finishLocalGroupPhoto(pc, session, false, false)
        return
    end
    local remaining = (round.CaptureAt or 0) - gs:GetServerWorldTimeSeconds()
    if remaining < -1.5 then
        return
    end

    if remaining > 0 and valid(round.Pawn) and pc:GetViewTarget() == round.Pawn then
        pc:SetViewTargetWithBlend(round.Stage, 0, EViewTargetBlendFunction.VTBlend_Linear, 0, false)
    end

    -- 快门前 0.17 秒锁定所有人的动态动作到最佳展示帧，避免快门抓到回正过渡。
    local pinWindow = Config.GroupPhoto.PosePinBeforeShutterSeconds or 0.17
    if remaining <= pinWindow and not round.bPosesPinned then
        round.bPosesPinned = true
        for key in pairs(round.Poses) do
            local ok, err = pcall(playPoseLocal, round, key, true)
            if not ok then log('ERROR: pin pose failed: ' .. tostring(err)) end
        end
    end

    if remaining <= 0 then
        if not round.bCaptured then
            round.bCaptured = true
            if valid(round.HUD) then
                round.HUD:HideAllMarkers()
                round.HUD:SetVisibility(ESlateVisibility.Collapsed)
            end
            if remaining > -0.6 then
                local ok, err = pcall(capturePhotoNow, pc, session, round)
                if not ok then log('ERROR: capturePhotoNow failed: ' .. tostring(err)) end
            end
        end
        return
    end

    local hud = round.HUD
    if valid(hud) then
        local secs = math.ceil(remaining)
        hud:SetCountdownText(secs <= (round.CountdownSeconds or 10) and tostring(secs) or '')

        -- 将 P1~P4 标牌投影到各玩家胶囊体头顶，并按相机画幅黑边补偏。
        local offsetX, offsetY = 0, 0
        local cam = round.Stage.CameraComponent
        local scale = WidgetLayoutLibrary.GetViewportScale(pc)
        if valid(cam) and scale and scale > 0 and cam.bConstrainAspectRatio and (cam.AspectRatio or 0) > 0 then
            local vp = WidgetLayoutLibrary.GetViewportSize(pc)
            offsetX = math.max(0, vp.X - vp.Y * cam.AspectRatio) / (2 * scale)
            offsetY = math.max(0, vp.Y - vp.X / cam.AspectRatio) / (2 * scale)
        end
        for index, key in ipairs(round.Keys or {}) do
            local marker = hud:GetPlayerMarker(index)
            if valid(marker) then
                local pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(key)
                local screen = nil
                if valid(pawn) and valid(pawn.CapsuleComponent) then
                    local loc = pawn:K2_GetActorLocation()
                    local head = Vector.New(loc.X, loc.Y, loc.Z + pawn.CapsuleComponent:GetScaledCapsuleHalfHeight() + 26)
                    local projected, pt = WidgetLayoutLibrary.ProjectWorldLocationToWidgetPosition(pc, head)
                    if projected and pt then
                        screen = Vector2D.New(pt.X + offsetX, pt.Y + offsetY)
                    end
                end
                marker:SetVisibility(screen and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
                if screen and valid(marker.Slot) then
                    marker.Slot:SetPosition(screen)
                end
            end
        end
    end
end

-- 启动结局 LS 过场与全部同步环境/音画节点（天空运镜、散雾、花瓣、双开门、BGM/SFX/VO）。
local function startCutsceneLocal(pc, session, state)
    local token = tonumber(state.Token) or 0
    if token <= 0 or session.cutsceneToken == token then return end
    session.cutsceneToken = token

    clearCueTimers(session)
    suppressBattleHUD(pc, session, false)

    local timeline = state.Sequence
    if timeline then
        StageSequence.RefreshLocal(pc, 'EndingCutscene', timeline)
    else
        log('ERROR: EndingState Cutscene missing Sequence timeline')
    end

    local startsAt = (timeline and timeline.StartsAt) or (Clock.ApproxServerNow(pc) or 0)
    local c = Config.Cutscene
    local fogStart = tonumber(state.FogFadeStartSeconds) or c.FogFadeStartSeconds or 0
    local fogDur = tonumber(state.FogFadeDurationSeconds) or c.FogFadeDurationSeconds or 4.5
    local gateStart = tonumber(state.GateOpenStartSeconds) or c.GateOpenStartSeconds or 6.2
    local gateDur = tonumber(state.GateOpenDurationSeconds) or c.GateOpenDurationSeconds or 3.0

    -- 0.0s：启动散雾、天空/校门飘落花瓣与下课铃（S_ClassEnd）。
    scheduleCue(session, startsAt, fogStart, true, function()
        Env.StartFogFadeLocal(pc, startsAt + fogStart, fogDur)
        Env.SpawnPetalsLocal(pc)
    end)
    scheduleCue(session, startsAt, c.ClassEndBellOffset or 0.0, false, function()
        Sfx.PlayEndingSfx(pc, 'S_ClassEnd')
    end)
    -- 1.2s：广播「下课了。」
    scheduleCue(session, startsAt, c.VO046Offset or 1.2, false, function()
        VoiceOver.PlayLocal(pc, 'VO046', nil, {AllowReserved = true})
    end)
    -- 3.3s：下课铃后淡入结局 BGM（MEnd）与天亮环境循环底噪（S_Day）。
    scheduleCue(session, startsAt, c.EndingMusicOffset or 3.3, true, function()
        BgmService.NotifyEndingStarted(pc)
        Sfx.PlayEndingSfx(pc, 'S_Day')
    end)
    -- 3.8s：广播「同学们，回家吧。」
    scheduleCue(session, startsAt, c.VO047Offset or 3.8, false, function()
        VoiceOver.PlayLocal(pc, 'VO047', nil, {AllowReserved = true})
    end)
    -- 6.2s：切镜头至东侧校门，双扇门平滑向外打开并播校门解锁音（S_Open）。
    scheduleCue(session, startsAt, gateStart, true, function()
        Env.StartGateOpenLocal(pc, startsAt + gateStart, gateDur)
        Sfx.PlayEndingSfx(pc, 'S_Open', Config.World.GateSoundLocation)
    end)
    -- 7.0s：玩家「门开了。」
    scheduleCue(session, startsAt, c.VO045Offset or 7.0, false, function()
        VoiceOver.PlayLocal(pc, 'VO045', nil, {AllowReserved = true})
    end)
    -- 9.3s：女孩「谢谢。」
    scheduleCue(session, startsAt, c.VO048Offset or 9.3, false, function()
        VoiceOver.PlayLocal(pc, 'VO048', nil, {AllowReserved = true})
    end)

    log(string.format('Started ending cutscene local token=%d startsAt=%.2f', token, startsAt))
end

-- 响应 UGCGameState.EndingState 复制变化，驱动客户端切入过场或补同步迟加入环境。
function Client.RefreshFromGameState(pc, gs)
    local session = sessionFor(pc)
    if not session or not valid(gs) then return end
    local state = gs.EndingState
    if type(state) ~= 'table' and type(state) ~= 'userdata' then return end
    local phase = state.Phase
    if phase == 'Cutscene' then
        startCutsceneLocal(pc, session, state)
    elseif phase == 'GroupPhoto' or phase == 'Settlement' then
        -- 迟加入客户端确保雾气已散、花瓣存在、双门敞开。
        Env.StartFogFadeLocal(pc, 0, 0.1)
        Env.SpawnPetalsLocal(pc)
        Env.StartGateOpenLocal(pc, 0, 0.1)
        if phase == 'Settlement' and state.Snapshot then
            Client.ShowSettlement(pc, state.Snapshot)
        end
    end
end

-- 接收服务端开拍 RPC：关闭 LS、切定机位校门舞台、隐藏全部干扰 HUD 并挂载 8 动作合影界面。
function Client.StartGroupPhoto(pc, photo)
    local session = sessionFor(pc)
    if not session or not photo then return end
    clearCueTimers(session)
    StageSequence.ClearLocal(pc, 'EndingCutscene')
    finishLocalGroupPhoto(pc, session, false, false)

    -- 确保进入合影时双门完全敞开、花瓣持续飘落、全量战斗 UI（含 GlobalHUD）已抑制。
    Env.StartFogFadeLocal(pc, 0, 0.1)
    Env.SpawnPetalsLocal(pc)
    Env.StartGateOpenLocal(pc, 0, 0.1)
    suppressBattleHUD(pc, session, true)

    local stage = findPhotoStage(pc)
    if not valid(stage) then
        log('ERROR: BP_SchoolGroupPhotoStage missing on client')
        return
    end

    local localPawn = UGCGameSystem.GetLocalPlayerPawn()
    if photo.bWasFPP and valid(localPawn) then
        localPawn:LocalSwitchPersonMode(false, false, true)
    end
    pc:SetIgnoreLookInput(true)
    pc:SetViewTargetWithBlend(stage, 0, EViewTargetBlendFunction.VTBlend_Linear, 0, false)
    pc:SetControlRotation(Rotator.New(0, photo.FacingYaw or 180, 0))
    pc.bShowMouseCursor = true

    local hud = createOverlayWidget(pc, Config.Assets.GroupPhotoWidgetPath, Config.GroupPhoto.HUDZOrder or 10001, true)
    local round = {
        Token = photo.Token,
        Keys = photo.Keys or {},
        CaptureAt = photo.CaptureAt,
        CountdownSeconds = photo.CountdownSeconds or Config.GroupPhoto.CountdownSeconds or 10,
        Stage = stage,
        PreviousView = pc:GetViewTarget(),
        ControlRotation = photo.ControlRotation,
        Pawn = localPawn,
        bWasFPP = photo.bWasFPP == true,
        bWasCrouching = photo.bWasCrouching == true,
        bLookLocked = true,
        HUD = hud,
        Poses = {},
        PoseAnimations = {},
    }
    session.photoRound = round

    -- 开启屏幕方向微调移动，使玩家可在镜头前左右前后小步调整站位。
    local cam = stage.CameraComponent
    if valid(cam) and valid(localPawn) then
        local moveRot = Rotator.New(0, cam:K2_GetComponentRotation().Yaw, 0)
        round.MoveForward = KismetMathLibrary.GetForwardVector(moveRot)
        round.MoveRight = KismetMathLibrary.GetRightVector(moveRot)
        UGCGameSystem.SetMoveInputEventEnable(pc, true, true)
    end

    if valid(hud) then
        local count = #(round.Keys or {})
        local header = photo.bAllPresent
            and string.format('毕业合影 · 全体到齐（%d人）', count)
            or string.format('毕业合影 · %d名同学入镜', count)
        hud:SetHeaderText(header)
        hud:SetCountdownText(tostring(round.CountdownSeconds))
        hud:HideAllMarkers()
        hud:BindControls(pc, {
            OnSelectPose = function(poseId)
                if session.photoRound ~= round or round.bCaptured then return end
                UnrealNetwork.CallUnrealRPC(pc, pc, 'ServerEndingSelectPhotoPose', round.Token, poseId)
            end,
            OnJumpPressed = function()
                if session.photoRound == round and not round.bCaptured and valid(round.Pawn) then
                    round.bJumpPressed = true
                    round.Pawn:Jump()
                end
            end,
            OnJumpReleased = function()
                round.bJumpPressed = false
                if valid(round.Pawn) then round.Pawn:StopJumping() end
            end,
            OnCrouchClicked = function()
                if session.photoRound ~= round or round.bCaptured or not valid(round.Pawn) then return end
                local gs = UGCGameSystem.GetGameState()
                if not valid(gs) or gs:GetServerWorldTimeSeconds() >= round.CaptureAt - 0.2 then return end
                local targetPose = round.Pawn:IsCrouching() and ESTEPoseState.Stand or ESTEPoseState.Crouch
                if UGCPlayerPawnSystem.SwitchPoseState(round.Pawn, targetPose) then
                    UnrealNetwork.CallUnrealRPC(pc, pc, 'ServerEndingSelectPhotoPose', round.Token, 'Stand')
                end
            end,
        })
    end

    round.Timer = UGCTimerUtility.CreateLuaTimer(Config.GroupPhoto.ClientTickIntervalSeconds or 0.04, function()
        if valid(pc) and sessions[pc] == session and session.photoRound == round then
            tickGroupPhoto(pc, session, round)
        end
    end, true, 'EscapeX.EndingPhotoTick')

    log(string.format('Started local group photo token=%d keys=%d', tonumber(round.Token) or 0, #(round.Keys or {})))
end

-- 接收服务端广播的队友动作 RPC，在本地对应角色上立即播放该动作。
function Client.OnGroupPhotoPose(pc, token, playerKey, poseId)
    local session = sessionFor(pc)
    local round = session and session.photoRound
    if not round or round.Token ~= token or round.bCaptured then return end
    if not (Config.GroupPhoto.Poses and Config.GroupPhoto.Poses[poseId]) then return end
    stopPoseMontage(round, playerKey)
    round.Poses[playerKey] = poseId
    local ok, err = pcall(playPoseLocal, round, playerKey, round.bPosesPinned == true)
    if not ok then
        log('ERROR: playPoseLocal failed: ' .. tostring(err))
    end
end

-- 处理合照阶段的微调移动输入；未处于合照阶段时返回 false，交还给其他逻辑。
function Client.HandleMoveEvent(pc, axis)
    local session = sessionFor(pc)
    local round = session and session.photoRound
    if not round or round.bCaptured or not round.MoveForward then return false end
    local pawn = round.Pawn
    if not valid(pawn) or pc:K2_GetPawn() ~= pawn then return false end
    pawn:AddMovementInput(round.MoveForward, axis.Y, false)
    pawn:AddMovementInput(round.MoveRight, axis.X, false)
    return true
end

-- 接收服务端合照结束 RPC；保留刚拍下的 RenderTarget2D 并维持校门定机位背景以衔接结算界面。
function Client.EndGroupPhoto(pc, token, keepPicture)
    local session = sessionFor(pc)
    if not session then return end
    if session.photoRound and token ~= nil and session.photoRound.Token ~= token then return end
    finishLocalGroupPhoto(pc, session, keepPicture == true, keepPicture == true)
end

-- 展示学校通关结算界面，绑定本地抓拍合照与返回大厅回调；同一 Token 幂等防重入。
function Client.ShowSettlement(pc, snapshot)
    local session = sessionFor(pc)
    if not session or not snapshot then return end
    local token = tonumber(snapshot.Token) or 1
    if session.settlementToken == token and valid(session.settlementWidget) then
        return
    end
    session.settlementToken = token

    -- 保险收尾：确保过场与合影控件均已移除、结局循环底噪停播、全部战斗 UI 保持隐藏。
    clearCueTimers(session)
    StageSequence.ClearLocal(pc, 'EndingCutscene')
    finishLocalGroupPhoto(pc, session, true, true)
    BgmService.NotifyEndingFinished(pc)
    Sfx.StopEndingDayLoop(pc)
    suppressBattleHUD(pc, session, true)

    pc:SetIgnoreLookInput(true)
    pc.bShowMouseCursor = true

    if valid(session.settlementWidget) then
        session.settlementWidget:RemoveFromParent()
        session.settlementWidget = nil
    end

    local widget = createOverlayWidget(pc, Config.Assets.SettlementWidgetPath, Config.GroupPhoto.SettlementZOrder or 10005, true)
    if not valid(widget) then return end
    session.settlementWidget = widget

    local photoTex = session.photoTexture or pc.EndingPhotoTexture
    if widget.InitUI then
        widget:InitUI(snapshot, photoTex, function()
            log('Player clicked ReturnToLobby on settlement screen')
            if UGCGameSystem.IsUGCPIE and UGCGameSystem.IsUGCPIE() then
                log('ReturnToLobby invoked in PIE (calling safely)')
            end
            local ok, err = pcall(function()
                UGCGameSystem.ReturnToLobby()
            end)
            if not ok then
                log('WARN: ReturnToLobby call raised: ' .. tostring(err))
            end
        end)
    end

    Sfx.PlayEndingSfx(pc, 'S_Win')
    log(string.format('Showing ending settlement token=%d hasPhoto=%s players=%d',
        token, tostring(valid(photoTex)), #(snapshot.Players or {})))
end

-- 清理客户端结局全部状态、定时器、粒子、UI 与 HUD 抑制栈；控制器离局时调用。
function Client.End(pc)
    local session = sessions[pc]
    if not session then return end
    sessions[pc] = nil
    clearCueTimers(session)
    StageSequence.ClearLocal(pc, 'EndingCutscene')
    finishLocalGroupPhoto(pc, session, false, false)
    if valid(session.settlementWidget) then
        session.settlementWidget:RemoveFromParent()
        session.settlementWidget = nil
    end
    restoreAllOverlays(session)
    Env.CleanupLocal(pc)
end

return Client
