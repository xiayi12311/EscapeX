-- 凸面与有向盒的裁剪。输入为世界坐标，顶点法线属于面，结果可直接用于投影。
local Geometry = {}

function Geometry.ToWorld(frame, x, y, z)
    local a, b, c = frame[1], frame[2], frame[3]
    return {
        X = frame.X + x*a.X + y*b.X + z*c.X,
        Y = frame.Y + x*a.Y + y*b.Y + z*c.Y,
        Z = frame.Z + x*a.Z + y*b.Z + z*c.Z,
    }
end

-- 在注册时把局部盒转换为世界坐标 AABB。实例的三个轴已包含缩放和镜像。
function Geometry.WorldBounds(center, axes, sx, sy, sz)
    local a,b,c = axes[1],axes[2],axes[3]
    return {
        X=center.X, Y=center.Y, Z=center.Z,
        ex=math.abs(a.X)*sx+math.abs(b.X)*sy+math.abs(c.X)*sz,
        ey=math.abs(a.Y)*sx+math.abs(b.Y)*sy+math.abs(c.Y)*sz,
        ez=math.abs(a.Z)*sx+math.abs(b.Z)*sy+math.abs(c.Z)*sz,
    }
end

-- 精确面只保留在区域并集内的部分。一次性合并区域和实例的限制，避免跨框重复投影。
function Geometry.RegionBounds(model, boxes, padding)
    local x0,y0,z0 = math.huge,math.huge,math.huge
    local x1,y1,z1 = -x0,-y0,-z0
    for _,box in ipairs(boxes) do
        local b = box.bounds
        x0,y0,z0 = math.min(x0,b.X-b.ex),math.min(y0,b.Y-b.ey),math.min(z0,b.Z-b.ez)
        x1,y1,z1 = math.max(x1,b.X+b.ex),math.max(y1,b.Y+b.ey),math.max(z1,b.Z+b.ez)
    end
    x0,y0,z0 = math.max(x0,model.X-model.ex),math.max(y0,model.Y-model.ey),math.max(z0,model.Z-model.ez)
    x1,y1,z1 = math.min(x1,model.X+model.ex),math.min(y1,model.Y+model.ey),math.min(z1,model.Z+model.ez)
    -- 粗筛的球与区域相交时盒子仍可能分离，保守沿用模型盒。
    if x0>x1 or y0>y1 or z0>z1 then return model end
    return {X=(x0+x1)*.5,Y=(y0+y1)*.5,Z=(z0+z1)*.5,
        ex=(x1-x0)*.5+padding,ey=(y1-y0)*.5+padding,ez=(z1-z0)*.5+padding}
end

-- 首次生成分组后，只用实际保留下来的多边形求紧包围盒。
function Geometry.PanelBounds(panels)
    local p = panels[1][1]
    local x0,y0,z0 = p.X,p.Y,p.Z
    local x1,y1,z1 = x0,y0,z0
    for _,poly in ipairs(panels) do
        for _,q in ipairs(poly) do
            if q.X<x0 then x0=q.X elseif q.X>x1 then x1=q.X end
            if q.Y<y0 then y0=q.Y elseif q.Y>y1 then y1=q.Y end
            if q.Z<z0 then z0=q.Z elseif q.Z>z1 then z1=q.Z end
        end
    end
    return {X=(x0+x1)*.5,Y=(y0+y1)*.5,Z=(z0+z1)*.5,
        ex=(x1-x0)*.5,ey=(y1-y0)*.5,ez=(z1-z0)*.5}
end

-- 返回 nil 表示整盒在外，空列表表示全部通过。相交的平面按原顺序传给下一级。
-- scratch 在同一层循环复用，调用方只在本次同步遍历中读取。相切时保留原裁剪。
function Geometry.ReducePlanes(b, view, sides, scratch)
    local x,y,z = b.X-view.X,b.Y-view.Y,b.Z-view.Z
    local ex,ey,ez = b.ex,b.ey,b.ez
    local count = 0
    for i=1,#sides do
        local plane = sides[i]
        local nx,ny,nz = plane[1],plane[2],plane[3]
        local d = x*nx+y*ny+z*nz-plane[4]
        local rx,ry,rz = ex*nx,ey*ny,ez*nz
        if rx<0 then rx=-rx end
        if ry<0 then ry=-ry end
        if rz<0 then rz=-rz end
        local radius = rx+ry+rz+.0001
        if d < -radius then return nil end
        if d <= radius then
            count = count+1
            scratch[count] = plane
        end
    end
    for i=count+1,#scratch do scratch[i]=nil end
    return scratch
end

-- 轴为单位向量，sx、sy、sz 为半长。先用包围球做粗筛，再按六个面裁剪。
function Geometry.Box(origin, axes, sx, sy, sz)
    local box = {X=origin.X, Y=origin.Y, Z=origin.Z, rad=math.sqrt(sx*sx+sy*sy+sz*sz)}
    for i, extent in ipairs({sx, sy, sz}) do
        local a = axes[i]
        box[i] = {X=a.X, Y=a.Y, Z=a.Z, extent=extent}
    end
    box.bounds = Geometry.WorldBounds(origin,axes,sx,sy,sz)
    return box
end

function Geometry.Intersects(box, p, radius)
    local x, y, z = p.X-box.X, p.Y-box.Y, p.Z-box.Z
    for i=1,3 do
        local a = box[i]
        if math.abs(x*a.X+y*a.Y+z*a.Z) > a.extent+radius then return false end
    end
    return true
end

-- 不依赖顶点落在盒内。跨过整个盒子的墙面也能裁出中间一段。
function Geometry.Split(poly, box, axis, sign)
    local a = poly[#poly]
    local da = axis.extent - sign*((a.X-box.X)*axis.X+(a.Y-box.Y)*axis.Y+(a.Z-box.Z)*axis.Z)
    local inside, outside = {}, {}
    local bHasOutside = false
    for _, b in ipairs(poly) do
        local db = axis.extent - sign*((b.X-box.X)*axis.X+(b.Y-box.Y)*axis.Y+(b.Z-box.Z)*axis.Z)
        if da*db < 0 then
            local t = da/(da-db)
            local mid = {X=a.X+(b.X-a.X)*t, Y=a.Y+(b.Y-a.Y)*t, Z=a.Z+(b.Z-a.Z)*t, n=a.n}
            inside[#inside+1], outside[#outside+1] = mid, mid
        end
        if db>=0 then inside[#inside+1] = b end
        if db<=0 then outside[#outside+1] = b end
        if db<0 then bHasOutside = true end
        a, da = b, db
    end
    -- 完全共面归盒内，避免在重叠区域中重复提交。
    if not bHasOutside then return poly, {} end
    return inside, outside
end

-- 一个凸面减去多个区域。取并集时每次只继续裁框外余片，重叠部分只保留一次。
function Geometry.Partition(poly, boxes, taken)
    local pending = {poly}
    for _, box in ipairs(boxes) do
        local rest = {}
        for _, part in ipairs(pending) do
            local pieces = {}
            local inner = part
            for i=1,6 do
                local other
                inner, other = Geometry.Split(inner, box, box[math.ceil(i/2)], i%2==1 and 1 or -1)
                if #other>=3 then pieces[#pieces+1] = other end
                if #inner<3 then break end
            end
            if #inner>=3 then
                if taken then taken[#taken+1] = inner end
                for _, piece in ipairs(pieces) do rest[#rest+1] = piece end
            else
                rest[#rest+1] = part
            end
        end
        pending = rest
        if #pending==0 then break end
    end
    return pending
end

-- 从整个多边形找法线，合并的共面三角形可能有三个连续共线点。
function Geometry.Panel(poly, sign)
    local a = poly[1]
    local x,y,z = 0,0,0
    local nx,ny,nz = 0,0,0
    for i,p in ipairs(poly) do
        local q = poly[i%#poly+1]
        x,y,z = x+p.X,y+p.Y,z+p.Z
        nx = nx+(p.Y-a.Y)*(q.Z-a.Z)-(p.Z-a.Z)*(q.Y-a.Y)
        ny = ny+(p.Z-a.Z)*(q.X-a.X)-(p.X-a.X)*(q.Z-a.Z)
        nz = nz+(p.X-a.X)*(q.Y-a.Y)-(p.Y-a.Y)*(q.X-a.X)
    end
    local len = math.sqrt(nx*nx+ny*ny+nz*nz)
    if len<.001 then return end
    local n = {X=sign*nx/len, Y=sign*ny/len, Z=sign*nz/len}
    x,y,z = x/#poly,y/#poly,z/#poly
    local r2 = 0
    for i,p in ipairs(poly) do
        r2 = math.max(r2,(p.X-x)^2+(p.Y-y)^2+(p.Z-z)^2)
        -- 同一个原始顶点可以同时属于窗台、窗框和正面。
        poly[i] = {X=p.X,Y=p.Y,Z=p.Z,n=n}
    end
    poly.X,poly.Y,poly.Z,poly.rad,poly.n = x,y,z,math.sqrt(r2),n
    return poly
end

return Geometry
