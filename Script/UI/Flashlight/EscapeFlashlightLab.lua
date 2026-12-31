-- 本地调参面板。发布客户端可切换光源，试雾和计时仍保留 PIE 限制。
local Lab = {}
local Fog = UGCGameSystem.UGCRequire('Script.Common.Flashlight.TestFog')
local Controller = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Controller')
local G, UI = UGCGameSystem, UGCWidgetUtility
local valid = UGCGameSystem.UGCRequire("Script.Common.Flashlight.SurfaceRegions").IsValid
local Bands = UGCGameSystem.UGCRequire('Script.Common.Flashlight.DistanceBands')
local Perf = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Performance')
function Lab.Log(event, info)
    if not G.IsDebug() then return end
    ugcprint("[OLA] type=event module=EscapeLight side=client event="..event.." "..info)
end

-- 用同一组按钮切换四页参数，索引与控件在画面上的顺序一致。
local buttons = {"Prev", "Power", "Next", "Beam", "Level", "Mask", "Fade", "Aim", "Pitch", "Distance", "Fog", "Tune"}
local switches = {
    power = {"开灯", "bEnabled", Controller.SetEnabled, "关灯"},
    beam = {"光束", "bBeam", Controller.SetBeamEnabled},
    mask = {"暗角", "bMask", Controller.SetMaskEnabled},
    fade = {"衰减", "bDistanceFade", Controller.SetDistanceFadeEnabled},
    follow = {"准星", "bFollow", Controller.SetFollowAim, "随灯"},
    pitch = {"限角", "bLimit", Controller.SetPitchLimited},
    sky = {"天窗", "bRevealSky", Controller.SetSkyRevealEnabled},
    fog = {"试雾", "bTestFog", Controller.SetTestFogEnabled},
    slack = {"容差", "bSurfaceSlack", Controller.SetSurfaceSlack},
    refine = {"补采", "bAdaptive", Controller.SetAdaptiveSampling},
}
local pages = {
    [0] = {"power", "beam", "mask", "fade", "follow", "pitch", 4, "sky", "fog", 1, 2, 3},
    {"density", "start", "cutoff", "opacity", "color", "grid", "refine", "slack", "export"},
    {"intensity", "range", "angle", "LampFadeStartCm", "LampFadeEndCm", "beamOpacity", "LampNearGain", "LampFarGain", "export"},
    {"innerAlpha", "outerAlpha", "mask", "innerRadius", "outerRadius", "follow", "fadeIn", "fadeOut", "export"},
    {"powerLevel", "radius", "source", "inner", "outer", "beam", "env", "lights", "export"},
}
local bottom = {[10] = "−", [11] = "返回", [12] = "+"}

-- 上下界和步长使用存储单位，scale 只影响显示。距离按厘米存储，半径为屏幕短边的比例。
local items = {
    powerLevel = {name = "光强", step = 10000, fine = 100, min = 0, max = 500000, fmt = "%.0f"},
    radius = {name = "光照半径", step = 100, fine = 10, min = 50, max = 10000, scale = .01, fmt = "%.1f 米"},
    inner = {name = "内半角", step = 1, fine = .1, max = 79, fmt = "%.1f°"},
    outer = {name = "外半角", step = 1, fine = .1, min = 1, max = 80, fmt = "%.1f°"},
    density = {name = "密度", step = .05, fine = .01, max = 1},
    start = {name = "起雾", step = 100, fine = 10, max = 20000, scale = .01, fmt = "%.1f 米"},
    cutoff = {name = "截止", step = 10000, fine = 1000, max = 500000, scale = .01, fmt = "%.0f 米"},
    opacity = {name = "不透明度", step = .05, fine = .01, max = 1, scale = 100, fmt = "%.0f%%"},
    color = {name = "雾色"}, grid = {name = "采样"},
    intensity = {name = "亮度", step = .1, fine = .01, max = 10},
    range = {name = "照射距离", step = 100, fine = 10, min = 50, max = 10000, scale = .01, fmt = "%.1f 米"},
    angle = {name = "光锥半角", step = 1, fine = .1, min = 2, max = 60, fmt = "%.1f°"},
    LampFadeStartCm = {name = "衰减起点", step = 100, fine = 10, max = 9990, scale = .01, fmt = "%.1f 米"},
    LampFadeEndCm = {name = "衰减终点", step = 100, fine = 10, max = 10000, scale = .01, fmt = "%.1f 米"},
    LampNearGain = {name = "近端倍率", step = .1, fine = .01, max = 10},
    LampFarGain = {name = "远端倍率", step = .1, fine = .01, max = 10},
    beamOpacity = {name = "光束浓度", step = .05, fine = .01, max = 1, scale = 100, fmt = "%.0f%%"},
    innerAlpha = {name = "中心暗度", step = .05, fine = .01, max = 1, scale = 100, fmt = "%.0f%%"},
    outerAlpha = {name = "外围暗度", step = .05, fine = .01, max = 1, scale = 100, fmt = "%.0f%%"},
    innerRadius = {name = "起始半径", step = .05, fine = .01, max = 2, scale = 100, fmt = "%.0f%%"},
    outerRadius = {name = "结束半径", step = .05, fine = .01, min = .01, max = 2, scale = 100, fmt = "%.0f%%"},
    fadeIn = {name = "淡入时间", step = .1, fine = .01, max = 20, fmt = "%.2f 秒"},
    fadeOut = {name = "淡出时间", step = .1, fine = .01, max = 20, fmt = "%.2f 秒"},
}
local maskKeys = {innerAlpha = true, outerAlpha = true, innerRadius = true, outerRadius = true}

function Lab.Value(s, key)
    if key == "angle" then return math.deg(math.atan(s.control.cone)) end
    if s.spot[key] ~= nil then return s.spot[key] end
    if s.tuning[key] ~= nil then return s.tuning[key] end
    if s.page == 1 then return Fog.Settings(s)[key] end
    return s.control[key]
end

function Lab.Adjust(s, sign)
    local key = s.selected
    local item, c, p, b = items[key], s.control, s.pawn, s.tuning
    if key == "grid" then
        if s.bFine then
            Controller.SetStillGridSize(p, math.max(c.gridSize, math.max(c.gridSize, c.stillGridSize)+sign))
        else
            Controller.SetRayGridSize(p, c.gridSize+sign)
        end
        return
    end
    local o = Fog.Settings(s)
    if key == "color" then
        o.color = (o.color-1+sign)%#o.palette+1
        Fog.Refresh(s, key)
        return
    end
    local low, high = item.min or 0, item.max
    if key == "inner" then high = s.spot.outer-1
    elseif key == "outer" then low = s.spot.inner+1
    elseif key == "start" and o.cutoff>0 then high = math.min(high, o.cutoff-100)
    elseif key == "cutoff" then low = o.start+100
    elseif key == "LampFadeStartCm" then high = math.min(high, b.LampFadeEndCm-10)
    elseif key == "LampFadeEndCm" then low = b.LampFadeStartCm+10
    elseif key == "LampNearGain" then low = b.LampFarGain
    elseif key == "LampFarGain" then high = b.LampNearGain
    elseif key == "innerRadius" then high = c.outerRadius-.01
    elseif key == "outerRadius" then low = c.innerRadius+.01
    elseif key == "innerAlpha" then high = c.outerAlpha
    elseif key == "outerAlpha" then low = c.innerAlpha end
    local old = Lab.Value(s, key)
    local nextValue = old+sign*(s.bFine and item.fine or item.step)
    local value = math.max(low, math.min(high, math.floor(nextValue*100+.5)/100))
    if math.abs(value-old)<.000001 then return end
    if s.spot[key] ~= nil then
        s.spot[key] = value
        if s.mode == "spot" then c.bChanged = true end
    elseif s.page == 1 then
        o[key] = value
        Fog.Refresh(s, key)
    elseif b[key] ~= nil then
        b[key] = value
        s.bandConfig = Bands.Config(b)
        c.bChanged = true
    elseif maskKeys[key] then
        Controller.SetMaskConfig(p, {[key] = value})
    elseif key == "angle" then
        Controller.Change(p, "cone", math.tan(math.rad(value)))
    elseif key == "intensity" then
        Controller.SetIntensity(p, value)
    else
        Controller.Change(p, key, value)
    end
end

-- 输出运行时快照，不改组件默认值。各组共用一个编号，方便从日志里取回整套参数。
function Lab.Export(s)
    if not G.IsDebug() then return end
    local c, b, o = s.control, s.tuning, Fog.Settings(s)
    local color = o.palette[o.color]
    Perf.Flush(s)
    s.exports = s.exports+1
    local id = "id="..s.exports.." run="..(s.perf and s.perf.run or "off").." group="
    local function write(group, fmt, ...)
        Lab.Log("tuning", id..group.." "..string.format(fmt, ...))
    end
    write("light", "on=%s brightness=%.3f range_cm=%.0f half_deg=%.2f beam=%s beam_opacity=%.3f pitch_limit=%s up=%s down=%s",
        tostring(c.bEnabled), c.intensity, c.range, Lab.Value(s, "angle"), tostring(c.bBeam), c.beamOpacity, tostring(c.bLimit), tostring(c.up), tostring(c.down))
    write("spot", "mode=%s intensity=%.0f radius_cm=%.0f inner_deg=%.1f outer_deg=%.1f",
        s.mode, s.spot.powerLevel, s.spot.radius, s.spot.inner, s.spot.outer)
    write("attenuation", "enabled=%s start_cm=%.0f end_cm=%.0f near=%.3f far=%.3f power=%.3f",
        tostring(c.bDistanceFade), b.LampFadeStartCm, b.LampFadeEndCm, b.LampNearGain, b.LampFarGain, b.LampFalloffPower)
    write("mask", "enabled=%s follow=%s inner_alpha=%.3f outer_alpha=%.3f inner_radius=%.3f outer_radius=%.3f fade_in=%.2f fade_out=%.2f target=%.2f sky=%s",
        tostring(c.bMask), tostring(c.bFollow), c.innerAlpha, c.outerAlpha, c.innerRadius, c.outerRadius, c.fadeIn, c.fadeOut, c.target, tostring(c.bRevealSky))
    write("fog", "enabled=%s density=%.3f start_cm=%.0f cutoff_cm=%.0f opacity=%.3f color=%s rgb=%s",
        tostring(c.bTestFog), o.density, o.start, o.cutoff, o.opacity, color.name, color.R and string.format("%.5f,%.5f,%.5f", color.R, color.G, color.B) or "original")
    write("sampling", "moving=%d still=%d adaptive=%s update_hz=%.1f budget_ms=%.2f batch=%d slack=%s",
        c.gridSize, math.max(c.gridSize, c.stillGridSize), tostring(c.bAdaptive), 1/c.rate, c.refineMs, c.refineLimit, tostring(c.bSurfaceSlack))
    s.notice = 1.6
end

-- 文件内使用。只读客户端实际动态灯数量。部分移动端不会向脚本开放此值。
local mobileLights = "r.MobileNumDynamicPointLights"
function Lab.ReadLights()
    if not KismetSystemLibrary or not KismetSystemLibrary.GetConsoleVariableIntValue then return end
    local ok, value = pcall(KismetSystemLibrary.GetConsoleVariableIntValue, mobileLights)
    if ok then return tonumber(value) end
end

-- 仅在 PIE 本地显式点击时切到 4。原值发生外部变化时不再写回。
function Lab.ToggleLights(s)
    if not G.IsDebug() or G.GetPlatformInfo() ~= "PIE" then return end
    local value = Lab.ReadLights()
    s.lightCount = value
    local previous = s.previousLights
    if previous and value ~= 4 then s.previousLights = nil return end
    if not value or value<0 or value>4 or (not previous and value == 4) then return end
    if not previous and (s.mode ~= "spot" or not s.control.bEnabled) then return end
    local pc = G.GetLocalPlayerController()
    if not valid(pc) or not KismetSystemLibrary.ExecuteConsoleCommand then return end
    local ok = pcall(KismetSystemLibrary.ExecuteConsoleCommand, pc, mobileLights.." "..(previous or 4), pc, false)
    s.lightCount = Lab.ReadLights()
    if previous then
        if s.lightCount ~= 4 then s.previousLights = nil end
    elseif ok and s.lightCount == 4 then
        s.previousLights = value
    end
end

function Lab.Label(s, key)
    local c = s.control
    if items[key] then return items[key].name end
    if key == "lights" then
        if s.previousLights then return "还原灯数" end
        if s.mode == "spot" and c.bEnabled and s.lightCount and s.lightCount<4
            and G.IsDebug() and G.GetPlatformInfo() == "PIE" then return "试 4 灯" end
        return "动态灯 "..tostring(s.lightCount or "?")
    end
    if key == 4 then return "光源设置" end
    if key == "source" then return s.mode == "spot" and "切到 D+" or "用聚光灯" end
    if key == "fog" and not Fog.Available() then return "试雾 PIE" end
    if key == "env" then return c.target == 0 and "回暗区" or "进亮区" end
    if key == "export" then return G.IsDebug() and "输出配置" or "仅调试可导出" end
    if type(key) == "number" then return "设置 "..key end
    local switch = switches[key]
    local bOn = c[switch[2]]
    if switch[4] then return bOn and switch[4] or switch[1] end
    return switch[1]..(bOn and " 开" or " 关")
end

function Lab.RefreshSettings(s)
    local w, c, key = s.w, s.control, s.selected
    local item = items[key]
    local value, hint
    if key == "grid" then
        local n = s.bFine and math.max(c.gridSize, c.stillGridSize) or c.gridSize
        value = (s.bFine and "静止 " or "移动 ")..n.." × "..n
        hint = "移动 "..c.gridSize.."  静止 "..math.max(c.gridSize, c.stillGridSize).."  再点采样切换"
    elseif key == "color" then
        local o = Fog.Settings(s)
        value = o.palette[o.color].name
        hint = "用 − / + 切换雾色"
    else
        local fmt, scale = item.fmt or "%.2f", item.scale or 1
        value = string.format(fmt, Lab.Value(s, key)*scale)
        local step = s.bFine and item.fine or item.step
        hint = "步长 "..string.format(fmt, step*scale).."  ·  再点切换"
        if key == "innerRadius" or key == "outerRadius" then hint = "短边占比  "..hint end
    end
    if s.page == 4 and s.mode == "spot" and s.lightCount == 0 then hint = "设备动态灯为 0，可能无光"
    elseif s.page == 4 and s.mode ~= "spot" then hint = "当前 D+，点「用聚光灯」启用"
    elseif s.page == 2 and s.mode == "spot" and key ~= "beamOpacity" then hint = "D+ 参数，聚光灯请到光源设置调整"
    elseif s.page == 1 and key ~= "grid" and not c.bTestFog then hint = "试雾已关，开启后显示效果"
    elseif s.tuning[key] and not c.bDistanceFade then hint = "衰减已关，开启后显示效果"
    elseif key == "beamOpacity" and not c.bBeam then hint = "光束已关，开启后显示效果"
    elseif s.page == 3 and not c.bMask then hint = "暗角已关，开启后显示效果" end
    w.LabTitle:SetText(s.page.."  "..item.name.."  "..value)
    w.LabInfo:SetText(s.notice>0 and ("已输出配置  #"..s.exports) or hint)
end

function Lab.Refresh(s)
    local w, c = s.w, s.control
    if s.previousLights and (s.mode ~= "spot" or not c.bEnabled) then Lab.ToggleLights(s) end
    if s.page == 0 then
        w.LabTitle:SetText(s.mode == "spot" and string.format("聚光灯  %.0f", s.spot.powerLevel) or string.format("D+  亮度 %.2f", c.intensity))
        s.statTime = 1
    else
        Lab.RefreshSettings(s)
    end
    for i, name in ipairs(buttons) do
        local key = pages[s.page][i]
        w["Lbl"..name]:SetText(key and Lab.Label(s, key) or bottom[i])
        local btn = w["Btn"..name]
        if btn.SetBackgroundColor then
            local bActive = key and (key == "power" or key == s.selected)
            btn:SetBackgroundColor(bActive and {R = .015, G = .44, B = .38, A = 1} or {R = .053, G = .105, B = .15, A = .98})
        end
    end
end

function Lab.ShowError(s)
    if s.previousLights then Lab.ToggleLights(s) end
    s.w.LabInfo:SetText("手电筒异常，请查看日志")
end

function Lab.Action(s, i)
    local key = pages[s.page][i]
    local switch = switches[key]
    s.notice = 0
    if key == "lights" then
        Lab.ToggleLights(s)
    elseif key == "source" then
        s.mode = s.mode == "spot" and "patch" or "spot"
        s.lightCount = Lab.ReadLights()
        s.control.bChanged = true
    elseif switch then
        switch[3](s.pawn, not s.control[switch[2]])
    elseif key == "env" then
        Controller.FadeEnvironment(s.pawn, s.control.target == 0 and 1 or 0)
    elseif key == "export" then
        Lab.Export(s)
    elseif type(key) == "number" then
        s.page, s.selected, s.bFine = key, pages[key][1], false
        if key == 4 then s.lightCount = Lab.ReadLights() end
    elseif items[key] then
        s.bFine = key == s.selected and not s.bFine
        s.selected = key
    elseif i == 11 then
        s.page, s.selected = 0, nil
    else
        Lab.Adjust(s, i == 10 and -1 or 1)
    end
    Lab.Refresh(s)
end

-- 左下方预留原生攻击键的触控区域，面板收起后仍只保留展开按钮。
function Lab.LayoutControls(w)
    local function place(item, x, y, width, height)
        local slot = UI.SlotAsCanvasSlot(item)
        slot:SetPosition(Vector2D.New(x, y))
        slot:SetSize(Vector2D.New(width, height))
    end
    place(w.LabBack, 22, 58, 368, 230)
    place(w.LabTitle, 36, 62, 263, 33)
    place(w.LabInfo, 36, 94, 345, 26)
    place(w.BtnFold, 304, 65, 74, 37)
    local buttons = {w.BtnPrev, w.BtnPower, w.BtnNext, w.BtnBeam, w.BtnLevel, w.BtnMask, w.BtnFade, w.BtnAim, w.BtnPitch, w.BtnDistance, w.BtnFog, w.BtnTune}
    for i, button in ipairs(buttons) do
        local column, row = (i-1)%3, math.floor((i-1)/3)
        place(button, 33+118*column, 119+41*row, 110, 38)
    end
end

function Lab.Fold(s)
    local w = s.w
    s.bFolded = not s.bFolded
    local bHide = s.bFolded
    w.LblFold:SetText(bHide and "展开" or "收起")
    for _, name in ipairs({"LabTitle", "LabBack", "LabInfo", "BtnPrev", "BtnNext", "BtnBeam", "BtnMask", "BtnLevel", "BtnPower", "BtnFade", "BtnAim", "BtnPitch", "BtnDistance", "BtnFog", "BtnTune"}) do
        w[name]:SetVisibility(bHide and ESlateVisibility.Collapsed or (name:sub(1, 3) == "Btn" and ESlateVisibility.Visible or ESlateVisibility.HitTestInvisible))
    end
    UI.SlotAsCanvasSlot(w.BtnFold):SetPosition(Vector2D.New(bHide and 22 or 304, 65))
end

function Lab.Listen(s, key, index)
    local button = s.w["Btn"..key]
    local callback = function()
        if s.bClosed or not valid(s.pawn) then return end
        if index then Lab.Action(s, index) else Lab.Fold(s) end
    end
    button.OnClicked:Add(callback, s.w)
    s.buttons[key] = callback
end

function Lab.Open(s, pc)
    if G.IsServer() then return end
    s.mode = "patch"
    s.statTime, s.time, s.frames, s.fps = 0, 0, 0, 0
    s.page, s.exports, s.notice = 0, 0, 0
    s.buttons = {}
    local bp = s.component
    s.tuning = {
        LampFadeStartCm = bp.LampFadeStartCm or 200, LampFadeEndCm = bp.LampFadeEndCm or 1200,
        LampNearGain = s.bandConfig.gains[1], LampFarGain = s.bandConfig.gains[3],
        LampFalloffPower = bp.LampFalloffPower or 2,
    }
    local cls = UE.LoadClass(G.GetUGCResourcesFullPath("Asset/UI/Flashlight/WBP_FlashlightLab.WBP_FlashlightLab_C"))
    if not valid(cls) then error("lab widget missing") end
    local w = UserWidget.NewWidgetObjectBP(pc, cls)
    if not valid(w) then error("lab widget not created") end
    -- OE 在挂到屏幕时才实例化 WidgetTree，必须等 AddToViewport 返回后绑定按钮。
    w:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
    w:AddToViewport(150)
    if not valid(w.BtnPrev) then
        w:RemoveFromParent()
        error("lab controls missing")
    end
    s.w = w
    Lab.LayoutControls(w)
    w.LampMask:SetVisibility(ESlateVisibility.Collapsed)
    Lab.Listen(s, "Fold")
    for i, key in ipairs(buttons) do Lab.Listen(s, key, i) end
    local c = s.control
    Lab.Refresh(s)
    Lab.Frame(s, 0)
    Lab.Log("ready", string.format("mode=patch brightness=%.3f range_cm=%.0f half_deg=%.2f mask=%s",
        c.intensity, c.range, Lab.Value(s, "angle"), tostring(c.bMask)))
end

function Lab.Frame(s, dt)
    s.statTime = s.statTime+dt
    s.time = s.time+dt
    s.frames = s.frames+1
    if s.time >= .5 then
        s.fps = math.floor(s.frames/s.time+.5)
        s.frames, s.time = 0, 0
    end
    if s.notice>0 then
        s.notice = s.notice-dt
        if s.notice <= 0 and s.page ~= 0 then Lab.RefreshSettings(s) end
    end
    if s.page == 0 and not s.bFolded and s.statTime >= .2 then
        s.statTime = 0
        local spot = s.mode == "spot" and s.spot
        s.w.LabInfo:SetText(string.format("%d FPS  /  %.1f 米  /  %.1f°", s.fps,
            (spot and spot.radius or s.control.range)*.01, spot and spot.outer or Lab.Value(s, "angle")))
    end
end

function Lab.Close(s)
    if s.previousLights then Lab.ToggleLights(s) end
    if valid(s.w) then
        for key, cb in pairs(s.buttons) do
            local button = s.w["Btn"..key]
            if valid(button) then button.OnClicked:Remove(cb, s.w) end
        end
        s.w:RemoveFromParent()
    end
    s.w, s.buttons = nil, nil
end
return Lab
