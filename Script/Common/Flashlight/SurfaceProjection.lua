-- 客户端纯几何。视图包含当前灯的角度、距离，分组掩码仅用于精确面。
local Projection={}
local Geometry=UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceGeometry')
local Bands=UGCGameSystem.UGCRequire('Script.Common.Flashlight.DistanceBands')
local Regions=UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceRegions')
local maxRange,cone,span=1500,math.tan(math.rad(22)),1.10
-- 文件内使用。精确面与分组只判断相交，只有需要排序的候选才算分数。
function Projection.ConeTest(v,p,bRank)
    local x,y,z=p.X-v.X,p.Y-v.Y,p.Z-v.Z
    local d=x*v.fx+y*v.fy+z*v.fz
    local r=p.rad
    if d+r<8 or d-r>(v.range or maxRange) then return end
    local side2=x*x+y*y+z*z-d*d
    local limit=d*(v.cone or cone)*span+1.1*r
    if side2>limit*limit then return end
    if not bRank then return true end
    local side=math.sqrt(side2>0 and side2 or 0)-r
    local ahead=d-r
    return (side>0 and side or 0)+(ahead>0 and ahead or 0)*.18
end

-- 文件内使用。直到第一条跨平面的边才分配数组，此前的点必定都在同一侧。
-- 全在内侧直接复用只读多边形，全在外侧返回 nil。恰好落在平面上的点保留。
function Projection.ClipPanel(poly,v,nx,ny,nz,offset)
    local a=poly[#poly]
    local da=(a.X-v.X)*nx+(a.Y-v.Y)*ny+(a.Z-v.Z)*nz-offset
    local out
    for i=1,#poly do
        local b=poly[i]
        local db=(b.X-v.X)*nx+(b.Y-v.Y)*ny+(b.Z-v.Z)*nz-offset
        if (da<0)~=(db<0) then
            if not out then
                out={}
                if da>=0 then
                    for j=1,i-1 do out[j]=poly[j] end
                end
            end
            local t=da/(da-db)
            out[#out+1]={X=a.X+(b.X-a.X)*t,Y=a.Y+(b.Y-a.Y)*t,Z=a.Z+(b.Z-a.Z)*t,n=a.n}
        end
        if out and db>=0 then out[#out+1]=b end
        a,da=b,db
    end
    if out then return out end
    if da>=0 then return poly end
end

-- 缓存精确面和原有面共用投影管线。
function Projection.AppendPanel(points,ids,poly)
    local first=#points+1
    for i=1,#poly do points[first+i-1]=poly[i] end
    for i=first+1,#points-1 do ids[#ids+1],ids[#ids+2],ids[#ids+3]=first,i,i+1 end
end

-- 文件内使用。精确面和普通面共用光锥裁剪，普通面还要扣除精确区域。
function Projection.Visible(v,p)
    local n=p.n
    return n.X*(v.X-p.X)+n.Y*(v.Y-p.Y)+n.Z*(v.Z-p.Z)>.2 and Projection.ConeTest(v,p)
end

function Projection.EmitPanel(scan, p, bExact, pending, component)
    if Projection.Visible(scan.view, p) then Projection.EmitVisible(scan, p, bExact, pending, component) end
end

-- 已完成背面和光锥粗筛，仅裁剪仍可能相交的平面。
function Projection.EmitVisible(scan, p, bExact, pending, component)
    local v=scan.view
    local poly=p
    local sides=pending or scan.sides
    for i=1,#sides do
        local b=sides[i]
        poly=Projection.ClipPanel(poly,v,b[1],b[2],b[3],b[4])
        if not poly or #poly<3 then return end
    end
    if bExact and p.sampled then
        local owner = p.sampled.component
        scan.sampled = scan.sampled or {}
        local list = scan.sampled[owner] or {}
        scan.sampled[owner] = list
        list[#list+1] = p
    end
    local points,ids=scan.panelPoints,scan.panelIds
    local regions = not bExact and Regions.ForComponent(scan, component)
    if regions then
        local parts = Regions.Outside(poly, regions)
        if parts then
            for _,part in ipairs(parts) do Projection.AppendPanel(points,ids,part) end
            return
        end
    end
    Projection.AppendPanel(points,ids,poly)
end

-- 远平面软边和三档距离亮度相互独立。每次发布新网格只处理一次，
-- 平移、旋转时沿用这条边，避免沿着旧裁剪线重新露出亮边。
function Projection.PrepareEdge(field)
    local v,points,ids=field.view,field.points,field.indices
    local range=v.range or maxRange
    local start=range*.8
    local far
    for i=1,#points do
        local p=points[i]
        local depth=(p.X-v.X)*v.fx+(p.Y-v.Y)*v.fy+(p.Z-v.Z)*v.fz
        if depth>start then
            far=far or {}
            far[i]=true
        end
    end
    if not far then return end

    local forward={X=v.fx,Y=v.fy,Z=v.fz,extent=start}
    local center={X=v.tx,Y=v.ty,Z=v.tz,extent=0}
    local result,indices,fade={},{},{}
    local nearMap,edgeMap={},{}
    local function vertex(p,bEdge)
        local map=bEdge and edgeMap or nearMap
        local index=map[p]
        if index then return index end
        index=#result+1
        map[p],result[index]=index,p
        if bEdge then
            local d=(p.X-v.X)*v.fx+(p.Y-v.Y)*v.fy+(p.Z-v.Z)*v.fz
            local t=(d-start)/(range-start)
            if t<0 then t=0 elseif t>1 then t=1 end
            fade[index]=t*t*(3-2*t)
        end
        return index
    end
    local function append(poly,bEdge)
        if #poly<3 then return end
        local a,b=vertex(poly[1],bEdge),vertex(poly[2],bEdge)
        for i=3,#poly do
            local c=vertex(poly[i],bEdge)
            local j=#indices
            indices[j+1],indices[j+2],indices[j+3]=a,b,c
            b=c
        end
    end
    local function band(poly)
        if #poly<3 then return end
        -- 沿光斑中线拆开，分别使用圆形纹理对称的半边。
        -- 跨中心的大面在截止处也只采透明边缘，避免从上下边插值回亮心。
        local upper,lower=Geometry.Split(poly,v,center,1)
        append(upper,true)
        append(lower,true)
    end
    for i=1,#ids,3 do
        local a,b,c=ids[i],ids[i+1],ids[i+2]
        if far[a] or far[b] or far[c] then
            forward.extent=start
            local near,edge=Geometry.Split({points[a],points[b],points[c]},v,forward,1)
            append(near,false)
            if #edge>=3 then
                forward.extent=range*.9
                local inner,outer=Geometry.Split(edge,v,forward,1)
                band(inner)
                band(outer)
            end
        else
            local j=#indices
            indices[j+1],indices[j+2],indices[j+3]=vertex(points[a]),vertex(points[b]),vertex(points[c])
        end
    end
    field.points,field.indices,field.edgeFade=result,indices,fade
end

function Projection.ProjectMesh(s,v,field,perf)
    local vs,ix,uv,ns={},{},{},{}
    local points=field.points
    for i=1,#points do
        local p=points[i]
        local x,y,z=p.X-v.X,p.Y-v.Y,p.Z-v.Z
        local depth=v.fx*x+v.fy*y+v.fz*z
        if depth<1 then depth=1 end
        local scale=.5/((v.cone or cone)*depth)
        local u=.5+scale*(v.rx*x+v.ry*y)
        local w=.5+scale*(v.tx*x+v.ty*y+v.tz*z)
        if u<0 then u=0 elseif u>1 then u=1 end
        if w<0 then w=0 elseif w>1 then w=1 end
        local fade=field.edgeFade and field.edgeFade[i]
        if fade then
            if w<.5 then w=1-w end
            w=w+(1-w)*fade
        end
        uv[i]={X=u,Y=w}
        local offset=1/depth
        local bias=1-(offset<.005 and offset or .005)
        vs[i]={X=x*bias,Y=y*bias,Z=z*bias}
        ns[i]=p.n
    end
    if perf then perf.verticesDone=perf.clock() end
    local ids=field.indices
    local single
    if s.control and s.control.bDistanceFade and #ids>0 then
        local sections
        sections,single=Bands.Partition(s.bandConfig,field,v,vs,uv,ns)
        if sections then return nil,nil,nil,nil,sections end
    end
    for i=1,#ids,3 do
        local a,b,c=ids[i]-1,ids[i+1]-1,ids[i+2]-1
        local j=#ix
        ix[j+1],ix[j+2],ix[j+3]=a,b,c
        ix[j+4],ix[j+5],ix[j+6]=a,c,b
    end
    return vs,ix,uv,ns,nil,single
end

return Projection
