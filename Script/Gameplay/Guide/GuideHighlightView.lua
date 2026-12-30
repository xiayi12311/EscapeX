-- EscapeX 项目源码。客户端交互物高亮引导渲染器。
-- 仅在本机客户端运行：周期扫描当前关卡中的开局课桌、推拉箱子、档案袋与保安室防守关键交互物
-- （启动装置、沙漠之鹰、可封板窗户），在完成对应引导目标前开启暖金色组件高亮，完成后自动恢复正常显示。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.Guide.GuideHighlightConfig')

local View = {}
-- 以本地控制器为键保存渲染状态，控制器销毁后自动回收。
local states = setmetatable({}, {__mode = 'k'})
-- 蓝图类缓存：避免每轮刷新重复加载同一资源路径。
local classCache = {}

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

-- 为单个 Actor 的指定图元组件开启或关闭高亮。
-- 当 spec.ToggleVisibility 为真时，会同步开关这些纯引导边框网格的可见性，确保关闭引导后不留视觉占位。
local function setActorHighlight(actor, enabled, spec)
    local primitive = loadClass('/Script/Engine.PrimitiveComponent')
    if not primitive then return end
    local filter = type(spec) == 'table' and spec.Filter or spec
    local toggleVisibility = type(spec) == 'table' and spec.ToggleVisibility == true
    local ok, err = pcall(function()
        for _, component in pairs(UGCActorComponentUtility.GetComponentsByOwner(actor) or {}) do
            if valid(component) and UE.IsA(component, primitive) and matchesFilter(component, filter) then
                if toggleVisibility then
                    component:SetVisibility(enabled == true, false)
                end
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

-- 对比两份高亮规格是否等价，避免未变化时重复写入组件高亮状态。
local function sameSpec(a, b)
    if a == b then return true end
    if type(a) ~= 'table' or type(b) ~= 'table' then return false end
    return a.Filter == b.Filter and a.ToggleVisibility == b.ToggleVisibility
end

-- 汇总当前应当保持高亮的目标集合及其组件过滤规则。
local function collectDesired(state, pc)
    local desired = {}
    if not valid(state.Desk) then
        state.Desk = findNamedActor(pc, Config.OpeningDesk.ClassPath, Config.OpeningDesk.TargetName)
    end
    if valid(state.Desk) and not isDeskInteracted(state, state.Desk) then
        desired[state.Desk] = {Filter = 'all', ToggleVisibility = false}
    end

    local crateClass = loadClass(Config.Crate.ClassPath)
    if valid(crateClass) then
        local crateSpec = {Filter = Config.Crate.HighlightComponents, ToggleVisibility = false}
        for _, crate in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, crateClass) or {}) do
            if valid(crate) then
                local crateState = crate.CrateState
                if crateState and crateState.Enabled ~= false and crateState.Interacted ~= true then
                    desired[crate] = crateSpec
                end
            end
        end
    end

    local bagClass = loadClass(Config.GirlBag.ClassPath)
    if valid(bagClass) then
        local bagSpec = {Filter = 'all', ToggleVisibility = false}
        for _, bag in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, bagClass) or {}) do
            if valid(bag) and bag.BagTaken ~= true then
                desired[bag] = bagSpec
            end
        end
    end

    -- 扫描守点启动装置：未启动前高亮装置本体，同时读取阶段快照判断是否已进入撤往操场/终态。
    local defenseLeavingRoom = false
    local startCfg = Config.DefenseStart
    local startClass = startCfg and loadClass(startCfg.ClassPath)
    if valid(startClass) then
        local startSpec = {Filter = startCfg.HighlightComponents, ToggleVisibility = false}
        for _, point in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, startClass) or {}) do
            if valid(point) and point.Enabled == true then
                if point.DefenseStarted ~= true then
                    desired[point] = startSpec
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
            local eagleSpec = {Filter = eagleCfg.HighlightComponents, ToggleVisibility = false}
            for _, display in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, displayClass) or {}) do
                if valid(display) and display.CommodityID == eagleCfg.CommodityID
                    and display.RemainingSales ~= 0 then
                    desired[display] = eagleSpec
                end
            end
        end
    end

    -- 扫描保安室可封板窗户：首次完成装板或进入操场阶段前显示并高亮 4 条引导窗框。
    local winCfg = Config.DefenseWindow
    local winClass = winCfg and loadClass(winCfg.ClassPath)
    if valid(winClass) then
        local enabledWindows = {}
        for _, win in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pc, winClass) or {}) do
            if valid(win) and win.Enabled == true then
                enabledWindows[#enabledWindows + 1] = win
            end
        end
        if #enabledWindows > 0 and not isWindowGuideDone(state, pc, enabledWindows, defenseLeavingRoom) then
            local winSpec = {
                Filter = winCfg.HighlightComponents,
                ToggleVisibility = winCfg.ToggleVisibility == true,
            }
            for _, win in ipairs(enabledWindows) do
                desired[win] = winSpec
            end
        end
    end

    return desired
end

-- 对比期望集合与当前已高亮集合，只对发生变化的 Actor 或其过滤规则写入/撤销高亮。
local function refresh(pc)
    local state = states[pc]
    if not state or not valid(pc) then return end
    local desired = collectDesired(state, pc)
    for actor, spec in pairs(state.Highlighted) do
        if not sameSpec(desired[actor], spec) then
            if valid(actor) then setActorHighlight(actor, false, spec) end
            state.Highlighted[actor] = nil
        end
    end
    for actor, spec in pairs(desired) do
        if not state.Highlighted[actor] and valid(actor) then
            setActorHighlight(actor, true, spec)
            state.Highlighted[actor] = spec
        end
    end
end

-- 在本地玩家控制器上启动高亮引导定时刷新；专用服务器与非本地控制器直接忽略。
function View.Begin(pc)
    if UGCGameSystem.IsServer() or not valid(pc) then return end
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    if states[pc] then View.End(pc) end
    local state = {Highlighted = {}, DeskInteracted = false, WindowGuideDone = false, Desk = nil}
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
    for actor, spec in pairs(state.Highlighted) do
        if valid(actor) then setActorHighlight(actor, false, spec) end
    end
    state.Highlighted = {}
end

return View
