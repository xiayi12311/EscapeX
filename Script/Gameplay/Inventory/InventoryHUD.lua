-- 学校本地 HUD。玩家控制器调用 Begin 和 End 管理快捷栏、背包和原生 HUD 的隐藏层。
-- Toggle 由快捷栏的背包按钮触发。
local HUD = {}
local session
local PanelPath = 'Asset/UI/Backpack/WBP_BackPackPanel.WBP_BackPackPanel_C'
local BarPath = 'Asset/Blueprint/AI_PatientMonster/WBP_HospitalPropBar.WBP_HospitalPropBar_C'
-- 原生 PistolMode 的内部图层会在手枪状态切换时重新显示。
local NativePistolPath = '/Game/BluePrints/ControlInput/PistolMode.PistolMode_C'
local NativePanelPaths = {
    '/Game/BluePrints/ControlInput/SwitchWeaponSlot_Mode2.SwitchWeaponSlot_Mode2_C',
    NativePistolPath,
    '/Game/BluePrints/PC_Ver/UIBP/PC_Ver_LeftMenu_UIBP.PC_Ver_LeftMenu_UIBP_C',
    -- 消耗品由项目背包使用，避免 PC 原生消耗品轮盘盖住准星。
    '/Game/BluePrints/PC_Ver/UIBP/Expression/PCVer_ConsumeList_UIBP.PCVer_ConsumeList_UIBP_C',
    '/Game/BluePrints/ControlInput/NavigatorPanel.NavigatorPanel_C',
    '/Game/BluePrints/ControlInput/SurviveInfoPanel.SurviveInfoPanel_C',
}

-- 判断引擎对象是否仍然有效。
local function valid(value)
    return value and UE.IsValid(value)
end

-- 以本地玩家控制器为上下文创建项目控件。
local function create(pc, path)
    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(path)
    local class = UE.LoadClass(fullPath)
    if not valid(class) then
        ugcprint('[SchoolInventory] Widget class unavailable: '..fullPath)
        return nil
    end
    ugcprint('[SchoolInventory] Creating widget: '..fullPath)
    local widget = UserWidget.NewWidgetObjectBP(pc, class)
    if not valid(widget) then
        ugcprint('[SchoolInventory] Could not create widget: '..fullPath)
        return nil
    end
    return widget
end

-- 打开或关闭当前会话的背包，首次打开时创建控件。
function HUD.Toggle(c)
    if c ~= session then return end
    if valid(c.panel) then
        if c.panel:IsVisible() then c.panel:Close() else c.panel:Open() end
        return
    end
    local panel = create(c.pc, PanelPath)
    if not panel then return end
    c.panel = panel
    c.pc.BackPackPanelInstance = panel
    panel:AddToViewport(10100)
    panel:Open()
    ugcprint('[SchoolInventory] Backpack panel opened')
end

-- ****** 仅为与项目 HUD 冲突的原生控件添加隐藏层。 ******
local function hideNativePanels(c)
    local classes = {}
    for _, path in ipairs(NativePanelPaths) do
        local class = UE.LoadClass(path)
        if valid(class) then
            classes[#classes + 1] = class
        else
            ugcprint('[SchoolInventory] Native HUD class unavailable: '..path)
        end
    end
    c.hidden = setmetatable({}, {__mode='k'})
    c.pistolVisibility = setmetatable({}, {__mode='k'})
    local pistolClass = UE.LoadClass(NativePistolPath)

    -- 引擎在进入手枪状态时直接显示原生栏的子控件。这里约束根显示和两条绘制分支，
    -- 使装备动画及原生刷新不能把它盖回项目快捷栏。
    local function hidePistol(widget)
        for _, name in ipairs({'WidgetSwitcher_0', 'CanvasPanel_1'}) do
            local child = widget:GetWidgetFromName(name)
            if valid(child) then
                if c.pistolVisibility[child] == nil then c.pistolVisibility[child] = child:GetVisibility() end
                if child:GetVisibility() ~= ESlateVisibility.Collapsed then
                    child:SetVisibility(ESlateVisibility.Collapsed)
                end
            end
        end
        if widget:GetVisibility() ~= ESlateVisibility.Collapsed then
            widget:SetVisibility(ESlateVisibility.Collapsed)
        end
    end

    -- 通用隐藏层只入栈一次。手枪栏还需要克制引擎后续的直接显隐刷新。
    local function hide(widget)
        if not valid(widget) then return end
        if not c.hidden[widget] then
            c.hidden[widget] = true
            UGCWidgetUtility.HideWidget(widget)
        end
        if valid(pistolClass) and UGCObjectUtility.IsA(widget, pistolClass) then hidePistol(widget) end
    end
    -- 扫描进局时已存在的控件和未触发创建事件的控件。
    local function discover()
        for _, class in ipairs(classes) do
            for _, widget in ipairs(UGCWidgetUtility.GetAllWidgetsOfClass(class, false)) do
                hide(widget)
            end
        end
    end
    local centerClass = UE.LoadClass('/Script/ShadowTrackerExtra.STExtraClientEventCenter')
    c.center = UGCObjectUtility.GetClassDefaultObject(centerClass):GetClientEventCenter(c.pc)
    -- 原生控件创建或切换显示时，检查其类是否在隐藏名单中。
    c.onNativeWidget = function(_, widget)
        if not valid(widget) then return end
        for _, class in ipairs(classes) do
            if UGCObjectUtility.IsA(widget, class) then
                hide(widget)
                return
            end
        end
    end
    c.center.UAEUserWidgetCreated:Add(c.onNativeWidget, c.pc)
    c.center.OnShowOrHideWidgetDelegate:Add(c.onNativeWidget, c.pc)
    discover()
    -- 部分 PC 原生面板的创建路径不会广播上述事件。
    c.discoveryTimer = UGCTimerUtility.CreateLuaTimer(0.2, discover, true)
end

-- 初始化本地会话。原生 HUD 的隐藏独立于自定义快捷栏的加载结果。
function HUD.Begin(pc)
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    HUD.End()
    local c = {pc=pc}
    session = c
    hideNativePanels(c)
    local bar = create(pc, BarPath)
    if not bar then return end
    c.bar = bar
    pc.HospitalPropBarInstance = bar
    bar:AddToViewport(16)
    ugcprint('[SchoolInventory] Quick bar attached')
    c.button = bar:GetWidgetFromName('OpenBackpack')
    if not valid(c.button) then
        ugcprint('[SchoolInventory] OpenBackpack button missing')
        return
    end
    -- 将快捷栏按钮转发到本会话的背包开关。
    c.toggle = function() HUD.Toggle(c) end
    c.button.OnClicked:Add(c.toggle, bar)
    ugcprint('[SchoolInventory] Backpack button bound')
end

-- 返回本地快捷道具栏控件实例，供过场与合影阶段统一添加高级隐藏层。
function HUD.GetBarWidget(pc)
    local c = session
    if not c or (pc and c.pc ~= pc) then return nil end
    return valid(c.bar) and c.bar or nil
end

-- 若背包面板当前处于打开状态则立即收起，避免遮挡结局过场或合照界面。
function HUD.CloseIfOpen(pc)
    local c = session
    if not c or (pc and c.pc ~= pc) then return end
    if valid(c.panel) and c.panel:IsVisible() and c.panel.Close then
        c.panel:Close()
    end
end

-- 停止本地会话的扫描和事件，归还原生隐藏层并移除自定义控件。
function HUD.End(pc)
    local c = session
    if not c or (pc and c.pc ~= pc) then return end
    session = nil
    if c.discoveryTimer then UGCTimerUtility.RemoveLuaTimer(c.discoveryTimer) end
    if valid(c.center) then
        c.center.UAEUserWidgetCreated:Remove(c.onNativeWidget, c.pc)
        c.center.OnShowOrHideWidgetDelegate:Remove(c.onNativeWidget, c.pc)
    end
    for child, visibility in pairs(c.pistolVisibility or {}) do
        if valid(child) then child:SetVisibility(visibility) end
    end
    for widget in pairs(c.hidden) do
        if valid(widget) then UGCWidgetUtility.ShowWidget(widget) end
    end
    if valid(c.button) then c.button.OnClicked:Remove(c.toggle, c.bar) end
    if c.pc.BackPackPanelInstance == c.panel then c.pc.BackPackPanelInstance = nil end
    if c.pc.HospitalPropBarInstance == c.bar then c.pc.HospitalPropBarInstance = nil end
    for _, widget in pairs({c.panel,c.bar}) do
        if valid(widget) then widget:RemoveFromParent() end
    end
end

return HUD
