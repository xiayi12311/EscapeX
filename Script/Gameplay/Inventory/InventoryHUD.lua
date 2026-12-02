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

function HUD.Begin(pc)
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    HUD.End()
    local bar = create(pc, BarPath)
    if not bar then return end
    local c = {pc=pc, bar=bar}
    session = c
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
    if valid(c.button) then c.button.OnClicked:Remove(c.toggle, c.bar) end
    if c.pc.BackPackPanelInstance == c.panel then c.pc.BackPackPanelInstance = nil end
    if c.pc.HospitalPropBarInstance == c.bar then c.pc.HospitalPropBarInstance = nil end
    for _, widget in pairs({c.panel,c.bar}) do
        if valid(widget) then widget:RemoveFromParent() end
    end
end

return HUD
