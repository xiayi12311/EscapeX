-- 本地推拉提示按箱面距离选择附近箱子，并用服务端相同的抓握规则预测站位。
-- 使用 UMG 的固定屏幕位置，让按钮与描边由同一个交互目标驱动。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullConfig')
local Manager = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullManager')
local F = {}

local LOG = '[PushPull]'
local current = nil
local monitorTimer = nil
local watchedPawn = nil

local function log(text) ugcprint(LOG .. ' focus ' .. tostring(text)) end
local function valid(o) return o ~= nil and KismetSystemLibrary.IsValid(o) end

local function localPawn()
    local ok, pawn = pcall(function() return UGCGameSystem.GetLocalPlayerPawn() end)
    if ok and valid(pawn) then return pawn end
    return nil
end

local function localController()
    local ok, pc = pcall(function() return UGCGameSystem.GetLocalPlayerController() end)
    if ok and valid(pc) then return pc end
    return nil
end

local function localKey(pc)
    if not valid(pc) then return -1 end
    local ok, key = pcall(function() return UGCGameSystem.GetPlayerKeyByPlayerController(pc) end)
    if ok and type(key) == 'number' then return key end
    return -1
end

local function nextSequence(controller)
    controller.PushPullClientSequence = (controller.PushPullClientSequence or 0) + 1
    return controller.PushPullClientSequence
end

local function outline(actor, on)
    if valid(actor) then
        UGCGameSystem.DrawOutline(actor, on, Config.Interaction.OutlineThickness,
            Config.Interaction.OutlineColor)
    end
end

local function crateRecord(actor)
    local location = actor:K2_GetActorLocation()
    local rotation = actor:K2_GetActorRotation()
    local extent = actor.CrateCollision:GetScaledBoxExtent()
    return {
        X = location.X, Y = location.Y, Z = location.Z,
        Yaw = rotation.Yaw or 0,
        HalfExtentX = extent.X, HalfExtentY = extent.Y, HalfExtentZ = extent.Z,
        EdgeMargin = Config.Interaction.EdgeMargin,
        MinGripSpacing = Config.Interaction.MinGripSpacing,
        FaceEnabled = actor.CrateState.FaceEnabled,
    }
end

local function participantOf(state, key)
    return state and state.Participants and state.Participants[key] or nil
end

-- 返回玩家当前可以进入的抓握点和箱体几何，供显示和点击校验共用。
local function predictedGrip(c, actor, location)
    if not valid(actor) or not valid(actor.CrateCollision) then return nil end
    local state = actor.CrateState
    if not (state and state.Enabled and state.Participants) or participantOf(state, c.key) then return nil end
    local movement = c.pawn.CharacterMovement
    if not (valid(movement) and movement:IsMovingOnGround()) then return nil end
    local rec = crateRecord(actor)
    local grip = Manager.ResolveGrip(rec, location, state.Participants, Config.Interaction)
    return grip, rec
end

-- 从玩家位置直接探测箱体，保留墙和其他物件的遮挡判定。
local function hasClearPath(c, actor, location, crate)
    local hits = {}
    local center = {X = crate.X, Y = crate.Y, Z = crate.Z}
    local ok = KismetSystemLibrary.LineTraceMultiForObjects(c.controller, location, center, {0, 1}, false,
        {c.pawn}, 0, hits, true, {R = 1, G = 0, B = 0, A = 1}, {R = 0, G = 1, B = 0, A = 1}, 0.1)
    if not ok then return false end
    for _, entry in ipairs(hits) do
        local hit = entry.Actor and entry.Actor:Get()
        if valid(hit) then return hit == actor end
    end
    return false
end

-- 从已同步的箱子中选最近且未被挡住的目标，等距时用箱子 ID 保持顺序稳定。
local function nearestCrate(c, location)
    local bestActor, bestDistance, bestId
    for actor in pairs(c.crates) do
        local grip, rec = predictedGrip(c, actor, location)
        if grip then
            local distance = Manager.SurfaceDistance(rec, location)
            local id = actor.CrateState.CrateId
            if (not bestDistance or distance < bestDistance or (distance == bestDistance and id < bestId))
                and hasClearPath(c, actor, location, rec) then
                bestActor, bestDistance, bestId = actor, distance, id
            end
        end
    end
    return bestActor
end

-- 同步固定位置的按钮与描边目标，控件异步挂载后也能立即显示当前目标。
local function updateButton(c)
    local widget = c.widget
    if not valid(widget) then return end
    local visible = valid(c.display)
    local label = c.display == c.activeCrate and visible and Config.Interaction.ReleaseLabel
        or Config.Interaction.Label
    if visible and c.label ~= label then
        widget.WBP_Interact_Left:Configure(widget, label)
        c.label = label
    end
    widget:SetButtonVisible(visible)
    widget:SetVisibility(visible and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Collapsed)
end

local function prepareWidget(c)
    local ok, err = pcall(function()
        UGCWidgetUtility.CreateWidgetAsync(Config.Interaction.WidgetClassPath, function(widget)
            if current ~= c then
                if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
                return
            end
            if not valid(widget) then
                log('async widget creation failed; interaction UI disabled')
                return
            end
            widget:SetVisibility(ESlateVisibility.Collapsed)
            widget:AddToViewport(20)
            if not valid(widget.WBP_Interact_Left) then
                log('fixed interaction button WBP_Interact_Left is missing')
                widget:RemoveFromParent()
                UGCWidgetUtility.DestroyWidget(widget)
                return
            end
            -- 与解救队友的固定按钮共用布局，只隐藏世界目标装饰。
            widget.CP_CurrentActor:SetVisibility(ESlateVisibility.Collapsed)
            widget:HideProgressVisuals()
            widget:SetRequestHandler(function()
                local c2 = current
                if not c2 or not valid(c2.pawn) or not valid(c2.controller) then return end
                if c2.pending then return end
                local actor = c2.activeCrate or c2.display
                if not valid(actor) then return end
                local seq = nextSequence(c2.controller)
                if c2.activeCrate == actor then
                    local state = actor.CrateState
                    if not state or not state.SessionId then return end
                    UnrealNetwork.CallUnrealRPC(c2.controller, c2.controller, 'ServerReleasePushPull',
                        actor, state.SessionId, seq)
                else
                    local location = c2.pawn:K2_GetActorLocation()
                    local grip, rec = predictedGrip(c2, actor, location)
                    if not grip or not hasClearPath(c2, actor, location, rec) then return end
                    c2.pending = {actor = actor, sequence = seq}
                    UnrealNetwork.CallUnrealRPC(c2.controller, c2.controller, 'ServerRequestPushPull',
                        actor, seq)
                end
            end, function() end)
            c.widget = widget
            updateButton(c)
            log('fixed interaction widget prepared')
        end)
    end)
    if not ok then log('widget preparation failed: ' .. tostring(err)) end
end

-- 更新推拉目标，进入确认前保留原目标以免按钮切换到邻近箱子。
function F.Update()
    local c = current
    if not c or not valid(c.pawn) or not valid(c.controller) then return end
    if c.activeCrate and (not valid(c.activeCrate) or not participantOf(c.activeCrate.CrateState, c.key)) then
        c.activeCrate = nil
    end
    if c.pending and valid(c.pending.actor) then
        local state = c.pending.actor.CrateState
        if participantOf(state, c.key) then
            c.activeCrate = c.pending.actor
            c.pending = nil
        elseif not state then
            c.pending = nil
        end
    end
    local display = c.activeCrate
    if not display then
        local location = c.pawn:K2_GetActorLocation()
        if c.pending then
            local actor = c.pending.actor
            local grip, rec = predictedGrip(c, actor, location)
            if grip and hasClearPath(c, actor, location, rec) then
                display = actor
            else
                c.pending = nil
            end
        else
            display = nearestCrate(c, location)
        end
    end
    if c.display ~= display then
        outline(c.display, false)
        c.display = display
        if valid(display) then outline(display, true) end
        log('display changed actor=' .. tostring(display and KismetSystemLibrary.GetObjectName(display)))
    end
    updateButton(c)
end

function F.Begin(pawn)
    local pc = localController()
    if not valid(pc) or localPawn() ~= pawn then return false end
    if current then F.End() end
    local key = localKey(pc)
    local cls = UE.LoadClass(Config.Interaction.CrateClassPath)
    if not cls then
        log('crate class unavailable: ' .. tostring(Config.Interaction.CrateClassPath))
        return false
    end
    local c = {pawn = pawn, controller = pc, key = key, crates = {}}
    current = c
    prepareWidget(c)
    for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pawn, cls)) do
        if valid(actor) then F.CrateChanged(actor, actor.CrateState) end
    end
    c.timer = UGCTimerUtility.CreateLuaTimer(Config.Interaction.DetectInterval, F.Update, true,
        'EscapeX.PushPull.Focus')
    log('focus started key=' .. tostring(key))
    return true
end

-- 首次同步和后续状态更新都登记到同一列表，避免每次刷新扫描整张地图。
function F.CrateChanged(actor, state)
    local c = current
    if not c then return end
    c.crates[actor] = state and true or nil
    if participantOf(state, c.key) then
        c.activeCrate = actor
        c.pending = nil
    elseif c.activeCrate == actor then
        c.activeCrate = nil
    end
end

function F.RequestRejected(sequence, reason)
    local c = current
    if c and c.pending and c.pending.sequence == sequence then
        c.pending = nil
        log('request rejected: ' .. tostring(reason))
    end
end

function F.CrateRemoved(actor)
    local c = current
    if not c then return end
    c.crates[actor] = nil
    if c.activeCrate == actor then c.activeCrate = nil end
    if c.pending and c.pending.actor == actor then c.pending = nil end
    if c.display == actor then
        outline(actor, false)
        c.display = nil
        updateButton(c)
    end
end

function F.DebugState()
    local c = current
    if not c then return nil end
    local widget = c.widget
    local circle = nil
    local inner = nil
    if valid(widget) then
        if widget.Image_CircleProgress then circle = widget.Image_CircleProgress:GetVisibility() end
        if widget.WBP_Interact_Left and widget.WBP_Interact_Left.Image_Progress then
            inner = widget.WBP_Interact_Left.Image_Progress:GetVisibility()
        end
    end
    return {key=c.key, active=valid(c.activeCrate), display=valid(c.display), pending=c.pending ~= nil,
        label=c.label, visibility=valid(widget) and widget:GetVisibility(),
        progressHidden=widget and widget.ProgressHidden, circle=circle, inner=inner}
end

function F.End()
    local c = current
    if not c then return end
    if c.timer then UGCTimerUtility.RemoveLuaTimer(c.timer) end
    outline(c.display, false)
    if valid(c.widget) then c.widget:RemoveFromParent() end
    current = nil
end

function F.Monitor()
    if monitorTimer then return false end
    monitorTimer = UGCTimerUtility.CreateLuaTimer(Config.Interaction.MonitorInterval, function()
        local pawn = localPawn()
        if pawn == watchedPawn then return end
        if watchedPawn then F.End() end
        watchedPawn = pawn
        if valid(pawn) then F.Begin(pawn) end
    end, true, 'EscapeX.PushPull.FocusMonitor')
    return true
end

function F.StopMonitor()
    if monitorTimer then
        UGCTimerUtility.RemoveLuaTimer(monitorTimer)
        monitorTimer = nil
    end
    F.End()
    watchedPawn = nil
end

return F


