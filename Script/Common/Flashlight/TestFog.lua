-- 只供本地 PIE 对照，不改天气序列或关卡资产。
local Fog = {}
local G = UGCGameSystem
local Actors = UGCActorComponentUtility
-- 仅供 PIE 试雾。800 米覆盖当前地图的远山，天空盒位于截止距离之外。
local TEST_CUTOFF_CM = 80000

function Fog.Available()
    return not G.IsServer() and G.IsDebug() and G.GetPlatformInfo() == "PIE"
end

-- 天空盒也带有高度雾。两份雾同时可见时，重新注册地图雾可能使它失去显示优先权。
-- 试雾期间只隐藏天空盒的雾组件，让天气继续更新它的参数。仅记录本次隐藏的组件。
function Fog.HideWeatherFog(pawn, saved)
    local skyClass = UGCObjectUtility.FindClass("STExtraSkyBox")
    local fogClass = UGCObjectUtility.FindClass("ExponentialHeightFogComponent")
    if not skyClass or not UE.IsValid(skyClass) or not fogClass or not UE.IsValid(fogClass) then return end
    for _, sky in ipairs(Actors.GetAllActorsOfClass(pawn, skyClass) or {}) do
        if UE.IsValid(sky) then
            for _, c in ipairs(Actors.GetComponentsByClass(sky, fogClass) or {}) do
                if UE.IsValid(c) and c ~= saved.component and c.bVisible then
                    saved.hidden[#saved.hidden+1] = c
                    c:SetVisibility(false, false)
                end
            end
        end
    end
end

-- 色值为线性 RGB；仅试雾默认纯黑，关闭后恢复原来的各层颜色。
Fog.colors = {
    {name = "纯黑", R = 0, G = 0, B = 0, A = 1},
    {name = "墨蓝", R = .002, G = .005, B = .012, A = 1},
    {name = "蓝灰", R = .018, G = .034, B = .06, A = 1},
    {name = "深灰", R = .025, G = .025, B = .025, A = 1},
    {name = "冷白", R = .447, G = .638, B = 1, A = 1},
    {name = "原色"},
}

function Fog.Settings(s)
    if not s.fogOptions then
        local bp = s.component
        local start = math.max(0, bp.LampFogStartCm or 100)
        local cutoff = bp.LampFogCutoffCm or TEST_CUTOFF_CM
        local palette, index = Fog.colors, 1
        local custom = Fog.CopyColor(bp.LampFogColor)
        if custom then
            custom.A = 1
            for i, item in ipairs(palette) do
                if Fog.SameColor(custom, item) then index = i break end
            end
            if not Fog.SameColor(custom, palette[index]) then
                palette = {}
                for i, item in ipairs(Fog.colors) do palette[i] = item end
                custom.name = "蓝图"
                index = #palette+1
                palette[index] = custom
            end
        end
        s.fogOptions = {density = math.max(0, bp.LampFogDensity or .8), start = start,
            cutoff = cutoff>0 and math.max(start+1, cutoff) or 0,
            opacity = math.max(0, math.min(1, bp.LampFogMaxOpacity or .95)), color = index, palette = palette}
    end
    return s.fogOptions
end

-- 颜色结构体可能是引擎字段的引用，保存分量快照。
function Fog.CopyColor(v)
    if v then return {R = v.R, G = v.G, B = v.B, A = v.A} end
end

function Fog.SameColor(v, t)
    return v and t and v.R == t.R and v.G == t.G and v.B == t.B and v.A == t.A
end

function Fog.SetColors(saved, options)
    local c = saved.component
    if not saved.base then return end
    local preset = options.palette[options.color]
    local color = preset.R and Fog.CopyColor(preset) or nil
    if saved.low then
        c.CustomFogLow_Color = color or saved.low
        c.CustomFogHigh_Color = color or saved.high
        saved.appliedLow = Fog.CopyColor(c.CustomFogLow_Color)
        saved.appliedHigh = Fog.CopyColor(c.CustomFogHigh_Color)
    end
    if saved.directional then
        c:SetDirectionalInscatteringColor(color or saved.directional)
        saved.appliedDirectional = Fog.CopyColor(c.DirectionalInscatteringColor)
    end
    c:SetFogInscatteringColor(color or saved.base)
    saved.appliedBase = Fog.CopyColor(c.FogInscatteringColor)
end

-- 仅在调参或开启时写入，不逐帧覆盖天气控制器。
function Fog.Refresh(s, key)
    local saved = s.savedFog
    if not saved or not UE.IsValid(saved.component) then return end
    local c, options = saved.component, Fog.Settings(s)
    if not key or key == "density" then
        c:SetFogDensity(options.density)
        saved.appliedDensity = c.FogDensity
    end
    if not key or key == "start" then
        c:SetStartDistance(options.start)
        saved.appliedStart = c.StartDistance
    end
    if saved.cutoff and (not key or key == "cutoff") then
        c:SetFogCutoffDistance(options.cutoff)
        saved.appliedCutoff = c.FogCutoffDistance
    end
    if saved.opacity and (not key or key == "opacity") then
        c:SetFogMaxOpacity(options.opacity)
        saved.appliedOpacity = c.FogMaxOpacity
    end
    if not key or key == "color" then Fog.SetColors(saved, options) end
end

function Fog.Restore(s)
    s.fogRetry, s.fogTries = nil, nil
    local saved = s.savedFog
    s.savedFog = nil
    if not saved then return end
    -- 先恢复天气雾。即使地图雾已随关卡卸载，也不能留下被隐藏的天空盒雾。
    for _, skyFog in ipairs(saved.hidden or {}) do
        if UE.IsValid(skyFog) and not skyFog.bVisible then skyFog:SetVisibility(true, false) end
    end
    local c = saved.component
    if not UE.IsValid(c) then return end
    if saved.appliedOpacity and c.FogMaxOpacity == saved.appliedOpacity then c:SetFogMaxOpacity(saved.opacity) end
    if saved.low and Fog.SameColor(c.CustomFogLow_Color, saved.appliedLow) then c.CustomFogLow_Color = saved.low end
    if saved.high and Fog.SameColor(c.CustomFogHigh_Color, saved.appliedHigh) then c.CustomFogHigh_Color = saved.high end
    if saved.base and Fog.SameColor(c.FogInscatteringColor, saved.appliedBase) then c:SetFogInscatteringColor(saved.base) end
    if saved.directional and Fog.SameColor(c.DirectionalInscatteringColor, saved.appliedDirectional) then
        c:SetDirectionalInscatteringColor(saved.directional)
    end
    if c.FogDensity == saved.appliedDensity then c:SetFogDensity(saved.density) end
    if c.StartDistance == saved.appliedStart then c:SetStartDistance(saved.start) end
    if saved.appliedCutoff and c.FogCutoffDistance == saved.appliedCutoff then
        c:SetFogCutoffDistance(saved.cutoff)
    end
    ugcprint("[OLA] type=event module=EscapeLight side=client event=fog_restore density="..tostring(c.FogDensity).." start="..tostring(c.StartDistance))
end

function Fog.Apply(s)
    local cls = UGCObjectUtility.FindClass("ExponentialHeightFog")
    if not cls or not UE.IsValid(cls) then return false end
    local actors = Actors.GetAllActorsOfClass(s.pawn, cls)
    if not actors or #actors ~= 1 or not UE.IsValid(actors[1]) then return false end
    local c = Actors.GetRootComponent(actors[1])
    if not c or not UE.IsValid(c) or c.bVisible == false or not c.SetFogDensity or not c.SetStartDistance then return false end
    local saved = {component = c, density = c.FogDensity, start = c.StartDistance, hidden = {}}
    if c.SetFogCutoffDistance then saved.cutoff = c.FogCutoffDistance end
    if c.SetFogMaxOpacity then saved.opacity = c.FogMaxOpacity end
    if c.SetFogInscatteringColor then
        saved.base = Fog.CopyColor(c.FogInscatteringColor)
        if c.SetDirectionalInscatteringColor then saved.directional = Fog.CopyColor(c.DirectionalInscatteringColor) end
        if c.bUseCustomFog then
            saved.low = Fog.CopyColor(c.CustomFogLow_Color)
            saved.high = Fog.CopyColor(c.CustomFogHigh_Color)
        end
    end
    s.savedFog = saved
    Fog.Refresh(s)
    Fog.HideWeatherFog(s.pawn, saved)
    ugcprint(string.format("[OLA] type=event module=EscapeLight side=client event=fog_apply old_density=%.4f old_start=%.1f density=%.4f start=%.1f sky_hidden=%d cutoff=%.1f",
        saved.density, saved.start, saved.appliedDensity, saved.appliedStart, #saved.hidden, saved.appliedCutoff or 0))
    return true
end

-- 只在进入 PIE 或手动开启时查找，给关卡几秒加载时间。之后不再争抢天气写入权。
function Fog.Update(s, dt)
    if not s.control.bTestFog then
        Fog.Restore(s)
        return
    end
    if s.savedFog then return end
    s.fogRetry = (s.fogRetry or 0)-dt
    if s.fogRetry>0 then return end
    s.fogTries = (s.fogTries or 0)+1
    s.fogRetry = .5
    local bOK, result = pcall(Fog.Apply, s)
    if not bOK or (not result and s.fogTries >= 10) then
        Fog.Restore(s)
        s.control.bTestFog = false
        s.control.bChanged = true
        ugcprint("[OLA] type=event module=EscapeLight side=client event=fog_unavailable reason="..(bOK and "no_unique_fog" or tostring(result)))
    end
end

return Fog
