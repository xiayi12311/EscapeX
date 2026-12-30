-- EscapeX 项目源码。客户端交互物高亮引导渲染器。
-- 仅在本机客户端运行：周期扫描当前关卡中的开局课桌、推拉箱子、档案袋与保安室防守关键交互物
-- （启动装置、沙漠之鹰、可封板窗户），在完成对应引导目标前开启暖金色组件高亮，完成后自动恢复正常显示。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Guide.GuideHighlightConfig')

local View = {}
-- 以本地控制器为键保存渲染状态，控制器销毁后自动回收。
local states = setmetatable({}, {__mode = 'k'})
-- 蓝图类缓存：避免每轮刷新重复加载同一资源路径。
local classCache = {}
-- 角名与窗点蓝图的组件命名对应，符号表示拐点在窗框局部 Y/Z 轴的方向。
local windowCorners = {
    {Name = 'TopLeft', Y = -1, Z = 1},
    {Name = 'TopRight', Y = 1, Z = 1},
    {Name = 'BottomLeft', Y = -1, Z = -1},
    {Name = 'BottomRight', Y = 1, Z = -1},
}
-- 蓝图角标使用引擎基础立方体，三个轴的原始边长均为 100 厘米。
local guideMeshSize = 100

-- 校验引擎对象是否仍有效，避免销毁后继续访问导致崩溃。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 按资源路径加载并缓存蓝图类；相对路径自动补全 UGC 资源根路径。
local function loadClass(path)
    if type(path) ~= 'string' then return nil end
    local fullPath = path
    if fullPath:sub(1, 1) ~= '/' then
        fullPath = UGCGameSystem.GetUGCResourcesFullPath(fullPath)
    end
    local cached = classCache[fullPath]
    if cached == nil then
        cached = UE.LoadClass(fullPath) or false
        classCache[fullPath] = cached
    end
    return cached or nil
end

-- 判断组件是否命中高亮过滤规则：filter 为 'all' 时高亮全部图元，否则仅高亮名称在列表中的组件。
local function matchesFilter(component, filter)
    if filter == 'all' or filter == nil then return true end
    local name = KismetSystemLibrary.GetObjectName(component)
    for _, allowed in ipairs(filter) do
        if allowed == name then return true end
    end
    return false
end

-- 为单个 Actor 的指定图元组件开启或关闭引擎高亮。
local function setActorHighlight(actor, enabled, filter)
    local primitive = loadClass('/Script/Engine.PrimitiveComponent')
    if not primitive then return end
    local ok, err = pcall(function()
        for _, component in pairs(UGCActorComponentUtility.GetComponentsByOwner(actor) or {}) do
            if valid(component) and UE.IsA(component, primitive) and matchesFilter(component, filter) then
                component:SetHighlightCanBeOccluded(Config.CanBeOccluded == true)
                component:OverrideHighlightColor(true, Config.HighlightColor)
                component:SetDrawHighlight(enabled == true)
            end
        end
    end)
    if not ok then
        ugcprint('[GuideHighlight] set highlight failed actor='
            .. tostring(KismetSystemLibrary.GetObjectName(actor)) .. ' error=' .. tostring(err))
    end
end

-- 按类与名称查找地图中的唯一目标 Actor；名称不匹配的同类实例会被跳过。
local function findNamedActor(pc, classPath, targetName)
    local class = loadClass(classPath)
    if not valid(class) then return nil end
    for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, class) or {}) do
        if valid(actor) and (not targetName or KismetSystemLibrary.GetObjectName(actor) == targetName) then
            return actor
        end
    end
    return nil
end

-- 判断开局课桌是否已结束高亮引导。
-- 任意玩家一旦开始/完成搜桌、教室空气墙已解除，或该课桌本局曾离开 Closed 状态，
-- 均永久关闭开局高亮；后续被班主任抓住触发洗牌重置（ResetVersion 递增）不再重新亮起。
local function isDeskInteracted(state, desk)
    if state.DeskInteracted then return true end
    local gameState = UGCGameSystem.GetGameState()
    if valid(gameState) then
        if gameState.ClassAirWallsRemoved then
            state.DeskInteracted = true
            return true
        end
        local progress = gameState.ClassroomSearchProgress
        if progress and (progress.Started == true or progress.Completed == true) then
            state.DeskInteracted = true
            return true
        end
    end
    local deskState = desk.DeskState
    if deskState and deskState.State ~= 'Closed' then
        state.DeskInteracted = true
        return true
    end
    return false
end

-- 判断守点窗户高亮引导是否应永久关闭：
-- 任一玩家完成首次装板（复制槽位出现 ':1' 或本机装板成功回调）或进入操场/守点终态后即关闭。
local function isWindowGuideDone(state, pc, windows, defenseLeavingRoom)
    if state.WindowGuideDone then return true end
    if defenseLeavingRoom or pc.InstalledDefenseBoard == true then
        state.WindowGuideDone = true
        return true
    end
    for _, win in ipairs(windows) do
        local slots = win.DefenseBoardSlots
        -- 槽位格式为 slot:fraction:installed（例如 '1:1.0:0' 为预装板，'1:1.0:1' 为玩家安装板）；
        -- 必须按段匹配末尾 ':1'，避免把预装板血量 '1.0' 误判为玩家装板。
        if type(slots) == 'string' then
            for entry in string.gmatch(slots, '[^,]+') do
                if entry:match('^%d+:[^:]+:1$') then
                    state.WindowGuideDone = true
                    return true
                end
            end
        end
    end
    return false
end

-- 读取蓝图预制网格和单窗校准数据。组件不齐时保留诊断并跳过该窗。
local function buildWindowGuide(window)
    local components = {}
    for _, component in pairs(UGCActorComponentUtility.GetComponentsByOwner(window) or {}) do
        if valid(component) then components[KismetSystemLibrary.GetObjectName(component)] = component end
    end
    local anchor = components.WindowGuideAnchor
    if not anchor then return nil, 'WindowGuideAnchor' end
    local origin, size = anchor.RelativeLocation, anchor.RelativeScale3D
    local config = Config.DefenseWindow
    local corners = {}
    for _, spec in ipairs(windowCorners) do
        local prefix = 'WindowGuide' .. spec.Name
        local horizontal, vertical = components[prefix .. 'Horizontal'], components[prefix .. 'Vertical']
        if not horizontal or not vertical then return nil, prefix end
        corners[#corners + 1] = {
            Position = {X = origin.X, Y = origin.Y + spec.Y * size.Y * config.HalfWidth,
                Z = origin.Z + spec.Z * size.Z * config.HalfHeight},
            Horizontal = horizontal,
            Vertical = vertical,
            Y = spec.Y,
            Z = spec.Z,
        }
    end
    return corners
end

-- 更新两条短边的长度和中心点，使缩放围绕固定的窗角拐点发生。
local function poseWindowGuide(corners, pulseScale)
    local config = Config.DefenseWindow
    local horizontalLength = config.HorizontalLength * pulseScale
    local verticalLength = config.VerticalLength * pulseScale
    local depth, stroke = config.Depth / guideMeshSize, config.StrokeWidth / guideMeshSize
    for _, corner in ipairs(corners) do
        local pos = corner.Position
        if valid(corner.Horizontal) and valid(corner.Vertical) then
            corner.Horizontal:K2_SetRelativeLocation(
                {X = pos.X, Y = pos.Y - corner.Y * horizontalLength / 2, Z = pos.Z}, false, {}, true)
            corner.Vertical:K2_SetRelativeLocation(
                {X = pos.X, Y = pos.Y, Z = pos.Z - corner.Z * verticalLength / 2}, false, {}, true)
            corner.Horizontal:SetRelativeScale3D(
                {X = depth, Y = horizontalLength / guideMeshSize + stroke, Z = stroke})
            corner.Vertical:SetRelativeScale3D(
                {X = depth, Y = stroke, Z = verticalLength / guideMeshSize + stroke})
        end
    end
end

-- 只在进入或退出引导时更新可见性与暖金色。遮挡由引擎处理。
local function setWindowGuideVisible(corners, visible)
    for _, corner in ipairs(corners) do
        for _, component in ipairs({corner.Horizontal, corner.Vertical}) do
            if valid(component) then
                if visible then
                    component:SetHighlightCanBeOccluded(true)
                    component:OverrideHighlightColor(true, Config.DefenseWindow.Color)
                end
                component:SetDrawHighlight(visible)
                component:SetVisibility(visible, false)
            end
        end
    end
end

-- 按复制的引导状态同步窗点。只有存在有效角标时才启动本地动效定时器。
local function updateWindowGuides(state, pc, desired)
    for window, corners in pairs(state.WindowGuides) do
        if not desired[window] then
            if corners then setWindowGuideVisible(corners, false) end
            state.WindowGuides[window] = nil
        end
    end
    local hasVisibleGuide = false
    local config = Config.DefenseWindow
    for window in pairs(desired) do
        if state.WindowGuides[window] == nil then
            local corners, missing = buildWindowGuide(window)
            -- false 标记本窗缺少资产组件，防止周期扫描反复输出同一错误。
            state.WindowGuides[window] = corners or false
            if corners then
                poseWindowGuide(corners, config.PulseMinScale)
                setWindowGuideVisible(corners, true)
            else
                ugcprint('[GuideHighlight] window guide component missing: '
                    .. KismetSystemLibrary.GetObjectName(window) .. ' ' .. missing)
            end
        end
        hasVisibleGuide = hasVisibleGuide or state.WindowGuides[window] ~= false
    end
    if hasVisibleGuide and not state.WindowTimer then
        local startedAt = GameplayStatics.GetTimeSeconds(pc)
        state.WindowTimer = UGCTimerUtility.CreateLuaTimer(config.AnimationInterval, function()
            if not valid(pc) then return end
            local elapsed = GameplayStatics.GetTimeSeconds(pc) - startedAt
            local wave = (1 - math.cos(elapsed / config.PulsePeriod * 2 * math.pi)) / 2
            local scale = config.PulseMinScale + (config.PulseMaxScale - config.PulseMinScale) * wave
            for _, corners in pairs(state.WindowGuides) do
                if corners then poseWindowGuide(corners, scale) end
            end
        end, true, 'EscapeX.WindowGuide.Pulse')
    elseif not hasVisibleGuide and state.WindowTimer then
        UGCTimerUtility.RemoveLuaTimer(state.WindowTimer)
        state.WindowTimer = nil
    end
end

-- 汇总当前应当保持高亮的目标集合及其组件过滤规则。
local function collectDesired(state, pc)
    local desired = {}
    if not valid(state.Desk) then
        state.Desk = findNamedActor(pc, Config.OpeningDesk.ClassPath, Config.OpeningDesk.TargetName)
    end
    if valid(state.Desk) and not isDeskInteracted(state, state.Desk) then
        desired[state.Desk] = 'all'
    end

    local crateClass = loadClass(Config.Crate.ClassPath)
    if valid(crateClass) then
        for _, crate in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, crateClass) or {}) do
            if valid(crate) then
                local crateState = crate.CrateState
                if crateState and crateState.Enabled ~= false and crateState.Interacted ~= true then
                    desired[crate] = Config.Crate.HighlightComponents
                end
            end
        end
    end

    local bagClass = loadClass(Config.GirlBag.ClassPath)
    if valid(bagClass) then
        for _, bag in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, bagClass) or {}) do
            if valid(bag) and bag.BagTaken ~= true then
                desired[bag] = 'all'
            end
        end
    end

    -- 扫描守点启动装置：未启动前高亮装置本体，同时读取阶段快照判断是否已进入撤往操场/终态。
    local defenseLeavingRoom = false
    local startCfg = Config.DefenseStart
    local startClass = startCfg and loadClass(startCfg.ClassPath)
    if valid(startClass) then
        for _, point in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, startClass) or {}) do
            if valid(point) and point.Enabled == true then
                if point.DefenseStarted ~= true then
                    desired[point] = startCfg.HighlightComponents
                end
                local hud = point.DefenseHUDState
                if hud and (hud.Phase == 'Succeeded' or hud.Phase == 'Failed' or hud.BossState ~= nil) then
                    defenseLeavingRoom = true
                end
            end
        end
    end

    -- 扫描沙漠之鹰展示商品：本机未曾购买、未售罄且尚未进入操场阶段时保持高亮。
    local eagleCfg = Config.DesertEagle
    local purchased = pc.PurchasedDisplayCommodities
    if eagleCfg and not defenseLeavingRoom and not (purchased and purchased[eagleCfg.CommodityID]) then
        local displayClass = loadClass(eagleCfg.ClassPath)
        if valid(displayClass) then
            for _, display in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, displayClass) or {}) do
                if valid(display) and display.CommodityID == eagleCfg.CommodityID
                    and display.RemainingSales ~= 0 then
                    desired[display] = eagleCfg.HighlightComponents
                end
            end
        end
    end

    -- 窗角沿用全队首次装板和撤往操场的关闭条件，持续显示期间无需读取准星状态。
    local windowGuides = {}
    local winCfg = Config.DefenseWindow
    local winClass = not state.WindowGuideDone and winCfg and loadClass(winCfg.ClassPath)
    if valid(winClass) then
        local enabledWindows = {}
        for _, win in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, winClass) or {}) do
            if valid(win) and win.Enabled == true then
                enabledWindows[#enabledWindows + 1] = win
            end
        end
        if #enabledWindows > 0 and not isWindowGuideDone(state, pc, enabledWindows, defenseLeavingRoom) then
            for _, win in ipairs(enabledWindows) do
                windowGuides[win] = true
            end
        end
    end

    return desired, windowGuides
end

-- 对比期望集合与当前已高亮集合，只对发生变化的 Actor 或其过滤规则写入/撤销高亮。
local function refresh(pc)
    local state = states[pc]
    if not state or not valid(pc) then return end
    local desired, windows = collectDesired(state, pc)
    for actor, filter in pairs(state.Highlighted) do
        if desired[actor] ~= filter then
            if valid(actor) then setActorHighlight(actor, false, filter) end
            state.Highlighted[actor] = nil
        end
    end
    for actor, filter in pairs(desired) do
        if not state.Highlighted[actor] and valid(actor) then
            setActorHighlight(actor, true, filter)
            state.Highlighted[actor] = filter
        end
    end
    updateWindowGuides(state, pc, windows)
end

-- 在本地玩家控制器上启动高亮引导定时刷新；专用服务器与非本地控制器直接忽略。
function View.Begin(pc)
    if UGCGameSystem.IsServer() or not valid(pc) then return end
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    if states[pc] then View.End(pc) end
    local state = {Highlighted = {}, WindowGuides = {}, DeskInteracted = false, WindowGuideDone = false}
    states[pc] = state
    state.Timer = UGCTimerUtility.CreateLuaTimer(Config.RefreshInterval, function()
        refresh(pc)
    end, true, 'EscapeX.GuideHighlight.View')
    refresh(pc)
end

-- 停止本地刷新定时器，并撤销本客户端为所有目标写入的高亮。
function View.End(pc)
    local state = states[pc]
    if not state then return end
    states[pc] = nil
    if state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer) end
    updateWindowGuides(state, pc, {})
    for actor, filter in pairs(state.Highlighted) do
        if valid(actor) then setActorHighlight(actor, false, filter) end
    end
    state.Highlighted = {}
end

return View
