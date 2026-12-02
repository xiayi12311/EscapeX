local HUD = {}
local session
local PanelPath = 'Asset/UI/Backpack/WBP_BackPackPanel.WBP_BackPackPanel_C'
local BarPath = 'Asset/Blueprint/AI_PatientMonster/WBP_HospitalPropBar.WBP_HospitalPropBar_C'

local function valid(value)
    return value and UE.IsValid(value)
end

-- 背包控件与医院一样使用本地控制器作为创建上下文。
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

-- 系统切枪栏与 PC 键位菜单会在进局后动态创建。只对这两类控件添加隐藏层。
local function hideNativePanels(c)
    local classes = {
        UE.LoadClass('/Game/BluePrints/ControlInput/SwitchWeaponSlot_Mode2.SwitchWeaponSlot_Mode2_C'),
        UE.LoadClass('/Game/BluePrints/PC_Ver/UIBP/PC_Ver_LeftMenu_UIBP.PC_Ver_LeftMenu_UIBP_C'),
    }
    c.hidden = setmetatable({}, {__mode='k'})
    local function hide(widget)
        if valid(widget) and not c.hidden[widget] then
            c.hidden[widget] = true
            UGCWidgetUtility.HideWidget(widget)
        end
    end
    local function discover()
        for _, class in pairs(classes) do
            for _, widget in ipairs(UGCWidgetUtility.GetAllWidgetsOfClass(class, false)) do
                hide(widget)
            end
        end
    end
    local centerClass = UE.LoadClass('/Script/ShadowTrackerExtra.STExtraClientEventCenter')
    c.center = UGCObjectUtility.GetClassDefaultObject(centerClass):GetClientEventCenter(c.pc)
    c.onNativeWidget = function(_, widget)
        if not valid(widget) then return end
        for _, class in pairs(classes) do
            if UGCObjectUtility.IsA(widget, class) then hide(widget); return end
        end
    end
    c.center.UAEUserWidgetCreated:Add(c.onNativeWidget, c.pc)
    c.center.OnShowOrHideWidgetDelegate:Add(c.onNativeWidget, c.pc)
    discover()
    -- 部分 PC 原生面板的创建路径不会广播上述事件。
    c.discoveryTimer = UGCTimerUtility.CreateLuaTimer(0.2, discover, true)
end

function HUD.Begin(pc)
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    HUD.End()
    local bar = create(pc, BarPath)
    if not bar then return end
    local c = {pc=pc, bar=bar}
    session = c
    hideNativePanels(c)
    pc.HospitalPropBarInstance = bar
    bar:AddToViewport(16)
    ugcprint('[SchoolInventory] Quick bar attached')
    c.button = bar:GetWidgetFromName('OpenBackpack')
    if not valid(c.button) then
        ugcprint('[SchoolInventory] OpenBackpack button missing')
        return
    end
    c.toggle = function() HUD.Toggle(c) end
    c.button.OnClicked:Add(c.toggle, bar)
    ugcprint('[SchoolInventory] Backpack button bound')
end

function HUD.End(pc)
    local c = session
    if not c or (pc and c.pc ~= pc) then return end
    session = nil
    if c.discoveryTimer then UGCTimerUtility.RemoveLuaTimer(c.discoveryTimer) end
    if valid(c.center) then
        c.center.UAEUserWidgetCreated:Remove(c.onNativeWidget, c.pc)
        c.center.OnShowOrHideWidgetDelegate:Remove(c.onNativeWidget, c.pc)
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
