-- 本地屏幕遮罩独立于 3D 投影。图集中每格一条径向 SmoothStep 曲线，留 8px 黑边。
local Mask = {}
local UI = UGCWidgetUtility


function Mask.Create(pc)
    if UGCGameSystem.IsServer() then return end
    local path = UGCGameSystem.GetUGCResourcesFullPath
    local cls = UE.LoadClass(path("Asset/UI/Flashlight/WBP_FlashlightMask.WBP_FlashlightMask_C"))
    local atlas = UGCObjectUtility.LoadObject(path("Asset/Flashlight/T_LampAlphaLUT.T_LampAlphaLUT"))
    assert(cls and atlas and UE.IsValid(cls) and UE.IsValid(atlas), "mask asset missing")
    local main = Mask.Layer(pc, cls, atlas)
    local bOK, sky = pcall(Mask.Layer, pc, cls, atlas)
    if not bOK then
        main.w:RemoveFromParent()
        error(sky)
    end
    main.skyLayer = sky
    return main
end

-- 两份遮罩共用渐变图集。每份只负责一个矩形分区，分界处不重复绘制。
function Mask.Layer(pc, cls, atlas)
    local w = UserWidget.NewWidgetObjectBP(pc, cls)
    assert(w and UE.IsValid(w), "mask widget unavailable")
    w:AddToViewport(-1)
    w:SetVisibility(ESlateVisibility.Collapsed)
    local m = {pc = pc, w = w, bShown = false, entries = {}}
    for _, key in ipairs({"ShadeBase", "ShadeClip", "ShadeAtlas", "ShadeLeft", "ShadeRight", "ShadeTop", "ShadeBottom"}) do
        local item = w[key]
        if not item then
            w:RemoveFromParent()
            error("missing mask image "..key)
        end
        m.entries[key] = {item = item, slot = UI.SlotAsCanvasSlot(item)}
    end
    w.ShadeAtlas:SetBrushFromTexture(atlas, false)
    return m
end

-- 文件内使用。矩形共边且互不叠加。只写发生变化的插槽。
function Mask.Rect(r, x, y, width, height)
    local bVisible = width>0 and height>0
    if r.bVisible ~= bVisible then
        r.item:SetVisibility(bVisible and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
        r.bVisible = bVisible
    end
    if not bVisible then return end
    if x ~= r.x or y ~= r.y then
        r.slot:SetPosition(Vector2D.New(x, y))
        r.x, r.y = x, y
    end
    if width ~= r.width or height ~= r.height then
        r.slot:SetSize(Vector2D.New(width, height))
        r.width, r.height = width, height
    end
end

-- 文件内使用。圆心允许在屏幕外，矩形裁到视口内，图集采样位置不随裁切改变。
function Mask.Layout(m, w, topY, bottomY, x, y, radius, ratio)
    local items = m.entries
    Mask.Rect(items.ShadeBase, 0, topY, w, bottomY-topY)
    local side = math.max(2, math.floor(radius*256/120+.5))
    local left, top = math.floor(x-side*.5+.5), math.floor(y-side*.5+.5)
    local x0, x1 = math.max(0, math.min(w, left)), math.max(0, math.min(w, left+side))
    local y0, y1 = math.max(topY, math.min(bottomY, top)), math.max(topY, math.min(bottomY, top+side))
    Mask.Rect(items.ShadeTop, 0, topY, w, y0-topY)
    Mask.Rect(items.ShadeBottom, 0, y1, w, bottomY-y1)
    Mask.Rect(items.ShadeLeft, 0, y0, x0, y1-y0)
    Mask.Rect(items.ShadeRight, x1, y0, w-x1, y1-y0)
    Mask.Rect(items.ShadeClip, x0, y0, x1-x0, y1-y0)
    local index = math.floor(ratio*63+.5)
    Mask.Rect(items.ShadeAtlas, left-x0-(index%8)*side, top-y0-math.floor(index/8)*side, 8*side, 8*side)
    m.tile = index
end

-- 视角取自真实相机，不使用已限角的手电方向。仅抬头且启用遮罩时检测。
-- 正上方查 50 米内的屋顶，视线查 15 米内的墙和屋檐。独立忽略表保留场景遮挡物。
function Mask.UpdateSky(m, c, pawn, rig, eye, rot, dt)
    if not c.bMask or c.weight <= 0 or not c.bRevealSky then
        m.skyOpen, m.skyTime, m.bSkyClear = 0, nil, false
        return
    end
    local pitch = (rot.Pitch+180)%360-180
    m.skyPitch, m.skyYaw = pitch, rot.Yaw
    local target = 0
    if pitch >= c.skyMinPitch then
        m.skyTime = (m.skyTime or 0)-dt
        if m.skyTime <= 0 then
            m.skyTime = c.skyInterval
            m.skyHit = m.skyHit or UGCObjectUtility.NewStruct("HitResult")
            m.skyIgnore = m.skyIgnore or {pawn, rig}
            local query = UGCSceneQueryUtility.QueryByLineWithChannel
            local channel = ECollisionChannel.ECC_Visibility
            local top = Vector.New(eye.X, eye.Y, eye.Z+5000)
            local bBlocked = query(m.skyHit, pawn, eye, top, m.skyIgnore, channel)
            if not bBlocked and pitch<89.99 then
                local yaw, angle = math.rad(rot.Yaw), math.rad(pitch)
                local xy = 1500*math.cos(angle)
                local look = Vector.New(eye.X+xy*math.cos(yaw), eye.Y+xy*math.sin(yaw), eye.Z+1500*math.sin(angle))
                bBlocked = query(m.skyHit, pawn, eye, look, m.skyIgnore, channel)
            end
            m.bSkyClear = not bBlocked
        end
        if m.bSkyClear then target = 1 end
    else
        m.skyTime, m.bSkyClear = nil, false
    end
    -- 角度只决定视口内露出哪一部分。过渡只改变天窗的通透度。
    local x = m.skyOpen or 0
    if x ~= target then
        local step = c.skyFade>0 and dt/c.skyFade or 1
        m.skyOpen = x<target and math.min(x+step, target) or math.max(x-step, target)
    end
end

-- 把世界正上方投到屏幕。第二个同深度的点给出半角对应的像素半径，
-- 避免将水平 FOV 当垂直 FOV，或在超宽屏上把窗口拉成椭圆。
function Mask.SkyCircle(m, c, eye)
    if not m.skyOpen or m.skyOpen <= 0 or m.skyPitch <= 0 then return end
    local top = Vector.New(eye.X, eye.Y, eye.Z+1000)
    local bInFront, p = m.pc:ProjectWorldLocationToScreen(top, Vector2D.New(0, 0), false)
    if not bInFront or not p then return end
    local x, y = p.X/m.dpi, p.Y/m.dpi
    local yaw = math.rad(m.skyYaw)
    local r = 1000*math.sin(math.rad(m.skyPitch))*c.skyTangent
    local side = Vector.New(top.X-math.sin(yaw)*r, top.Y+math.cos(yaw)*r, top.Z)
    local bOK, q = m.pc:ProjectWorldLocationToScreen(side, Vector2D.New(0, 0), false)
    if not bOK or not q then return end
    local radius = math.sqrt((q.X/m.dpi-x)^2+(q.Y/m.dpi-y)^2)
    if radius<1 or y+radius <= 0 or y-radius >= m.height or x+radius <= 0 or x-radius >= m.width then return end
    return x, y, radius
end

-- 渐变图集的透光曲线。常规视角两个圆心在同一竖线上。
function Mask.Opening(d, r, ratio)
    if d >= r then return 0 end
    if d <= r*ratio then return 1 end
    local t = (d/r-ratio)/(1-ratio)
    return 1-t*t*(3-2*t)
end

-- 没有重叠时从黑边中间切开。重叠时在两个圆心间找透光量相同的位置。
-- 只做水平分区，半径不同的情况下分界线两翼是近似值。
function Mask.Divide(sy, sr, si, sg, ly, lr, li, lg)
    if sy+sr <= ly-lr then return (sy+sr+ly-lr)*.5 end
    local low, high = math.max(sy, ly-lr), math.min(ly, sy+sr)
    for i = 1, 12 do
        local mid = (low+high)*.5
        if sg*Mask.Opening(mid-sy, sr, si)>lg*Mask.Opening(ly-mid, lr, li) then
            low = mid
        else
            high = mid
        end
    end
    return (low+high)*.5
end

function Mask.HideLayer(layer)
    if layer and layer.bShown then
        if UE.IsValid(layer.w) then layer.w:SetVisibility(ESlateVisibility.Collapsed) end
        layer.bShown = false
    end
end

function Mask.Hide(m)
    Mask.HideLayer(m)
    Mask.HideLayer(m.skyLayer)
end

function Mask.Draw(m, width, y0, y1, x, y, r, ratio, base, outer)
    if y1 <= y0 then Mask.HideLayer(m) return end
    local w = m.w
    if x ~= m.x or y ~= m.y or width ~= m.w0 or y0 ~= m.y0 or y1 ~= m.y1 or m.radius ~= r or ratio ~= m.ratio then
        Mask.Layout(m, width, y0, y1, x, y, r, ratio)
        m.x, m.y, m.w0, m.y0, m.y1, m.radius, m.ratio = x, y, width, y0, y1, r, ratio
    end
    -- 仅在自己的分区内合成底色和渐变，整体淡出权重只计算一次。
    local shade = base<1 and (outer-base)/(1-base) or 0
    if m.base ~= base then
        w.ShadeBase:SetRenderOpacity(base)
        m.base = base
    end
    if m.shade ~= shade then
        w.ShadeAtlas:SetRenderOpacity(shade)
        w.ShadeTop:SetRenderOpacity(shade)
        w.ShadeBottom:SetRenderOpacity(shade)
        w.ShadeLeft:SetRenderOpacity(shade)
        w.ShadeRight:SetRenderOpacity(shade)
        m.shade = shade
    end
    if not m.bShown then w:SetVisibility(ESlateVisibility.HitTestInvisible) end
    m.bShown = true
end

function Mask.Update(m, c, eye, forward, bLimited, dt, scaleFactor, opacity)
    if not c.bMask or c.weight <= 0 then Mask.Hide(m) return end
    m.timer = (m.timer or 0)-dt
    if not (m.bShown or m.skyLayer.bShown) or m.timer <= 0 then
        local viewport = UI.GetViewportSize()
        local scale = UI.GetViewportScale()
        if not viewport or viewport.X <= 0 or viewport.Y <= 0 or not scale or scale <= 0 then return end
        m.width, m.height, m.dpi = viewport.X/scale, viewport.Y/scale, scale
        m.timer = .25
    end
    local width, height = m.width, m.height
    local x, y = width*.5, height*.5
    if bLimited and c.bFollow and c.bEnabled then
        local point = Vector.New(eye.X+forward.X*1000, eye.Y+forward.Y*1000, eye.Z+forward.Z*1000)
        local bFront, pos = m.pc:ProjectWorldLocationToScreen(point, Vector2D.New(0, 0), false)
        if bFront and pos then x, y = pos.X/m.dpi, pos.Y/m.dpi else y = -3*height end
    end
    local r = math.min(width, height)*c.outerRadius*scaleFactor
    local ratio = c.innerRadius/c.outerRadius
    local outer = (opacity or c.outerAlpha)*c.weight
    local base = c.bEnabled and math.min(outer, c.innerAlpha*c.weight) or outer
    local sky = m.skyLayer
    local sx, sy, sr = Mask.SkyCircle(m, c, eye)
    if not sx then
        Mask.HideLayer(sky)
        Mask.Draw(m, width, 0, height, x, y, r, ratio, base, outer)
        return
    end
    local t = m.skyOpen
    local clear = t*t*(3-2*t)
    local skyBase = outer*(1-clear)
    if base >= outer or y-r >= height or y+r <= 0 or sy >= y then
        if base<outer and y+r>0 and y-r<height then
            -- 正上方与未限角的光圈重心重合，保留两者较亮的中心。
            sr = math.max(r, sr)
            skyBase = math.min(base, skyBase)
        end
        Mask.HideLayer(m)
        Mask.Draw(sky, width, 0, height, sx, sy, sr, c.skyRatio, skyBase, outer)
        return
    end
    local split = Mask.Divide(sy, sr, c.skyRatio, outer-skyBase, y, r, ratio, outer-base)
    split = math.max(0, math.min(height, math.floor(split*m.dpi+.5)/m.dpi))
    Mask.Draw(sky, width, 0, split, sx, sy, sr, c.skyRatio, skyBase, outer)
    Mask.Draw(m, width, split, height, x, y, r, ratio, base, outer)
end

function Mask.Destroy(m)
    if not m then return end
    if m.skyLayer and UE.IsValid(m.skyLayer.w) then m.skyLayer.w:RemoveFromParent() end
    if UE.IsValid(m.w) then m.w:RemoveFromParent() end
end

return Mask
