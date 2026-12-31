-- 只在客户端为静态组件创建实例缓存。模型库和区域类由调用方提供。
-- 模型顶点是共享的只读局部坐标，世界坐标、盒体和投影均归本次会话所有。
local Regions = {}
local Geometry = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceGeometry')
local Actors = UGCActorComponentUtility
local Objects = UGCObjectUtility

function Regions.IsValid(object)
    return object ~= nil and UE.IsValid(object)
end

function Regions.ReadBoxes(pawn, regionClass)
    if UGCGameSystem.IsServer() then return {} end
    local boxes = {}
    if not Regions.IsValid(regionClass) then return boxes end
    local boxClass = Objects.FindClass("BoxComponent")
    if not Regions.IsValid(boxClass) then return boxes end
    for _,actor in ipairs(Actors.GetAllActorsOfClass(pawn,regionClass) or {}) do
        if Regions.IsValid(actor) then
            for _,c in ipairs(Actors.GetComponentsByClass(actor,boxClass) or {}) do
                if Regions.IsValid(c) then
                    local size = c:GetScaledBoxExtent()
                    local x,y,z = math.abs(size.X),math.abs(size.Y),math.abs(size.Z)
                    if math.min(x,y,z)>.01 then
                        local axes = {c:GetForwardVector(),c:GetRightVector(),c:GetUpVector()}
                        local box = Geometry.Box(c:K2_GetComponentLocation(),axes,x,y,z)
                        box.buildingGroupId = math.max(1,math.floor(tonumber(actor.BuildingGroupId) or 1))
                        boxes[#boxes+1] = box
                    end
                end
            end
        end
    end
    return boxes
end

function Regions.Intersections(boxes, center, radius)
    local list
    for _,box in ipairs(boxes) do
        if Geometry.Intersects(box, center, radius) then
            list = list or {}
            list[#list+1] = box
        end
    end
    return list
end

function Regions.Frame(c)
    local p = c:K2_GetComponentLocation()
    local scale = c:K2_GetComponentScale()
    local frame = {X=p.X, Y=p.Y, Z=p.Z, scale=math.max(math.abs(scale.X),math.abs(scale.Y),math.abs(scale.Z))}
    if math.abs(scale.X*scale.Y*scale.Z)<1e-8 then return end
    frame.sign = scale.X*scale.Y*scale.Z < 0 and -1 or 1
    local axes = {c:GetForwardVector(),c:GetRightVector(),c:GetUpVector()}
    for i,s in ipairs({scale.X,scale.Y,scale.Z}) do
        local a = axes[i]
        frame[i] = {X=a.X*s, Y=a.Y*s, Z=a.Z*s}
    end
    return frame
end

-- 空间索引按场景、建筑编号、区域盒、模型面组四层组织。叶子按实例记录连续组号，
-- 同一个组跨盒时仍按全部相交盒的并集裁剪，实例和局部顶点都只保存一份。
function Regions.Extend(node, box)
    local x,y,z = box.X,box.Y,box.Z
    if not node.x0 then
        node.x0,node.y0,node.z0 = x,y,z
        node.x1,node.y1,node.z1 = x,y,z
        node.rad = box.rad
        return
    end
    node.x0,node.y0,node.z0 = math.min(node.x0,x),math.min(node.y0,y),math.min(node.z0,z)
    node.x1,node.y1,node.z1 = math.max(node.x1,x),math.max(node.y1,y),math.max(node.z1,z)
    node.rad = math.max(node.rad,box.rad)
end

function Regions.IndexBoxes(boxes)
    local tree = {byBox={}, byBuilding={}}
    for index,box in ipairs(boxes) do
        local id = box.buildingGroupId or 1
        local building = tree.byBuilding[id]
        if not building then
            building = {}
            tree.byBuilding[id] = building
            tree[#tree+1] = building
        end
        local region = {box=box,index=index}
        tree.byBox[box] = region
        building[#building+1] = box
        Regions.Extend(region, box)
        Regions.Extend(building, box)
        Regions.Extend(tree, box)
    end
    return tree
end

function Regions.Link(cache, sphere, group, frame)
    local index = #cache.groups+1
    cache.groups[index] = sphere
    local half = group[6]
    if half then
        sphere.coarse = Geometry.WorldBounds(sphere,frame,half[1],half[2],half[3])
    end
    for _,box in ipairs(sphere.boxes) do
        box.bHasCandidates = true
        local region = cache.tree.byBox[box]
        local first = sphere.instance.first
        if region[#region] ~= first then region[#region+1] = first end
    end
end

-- 按完整路径匹配批量烘焙库。排除标签在烘焙和运行时均生效。
function Regions.Register(cache, c, models)
    if UGCGameSystem.IsServer() then return end
    if not cache or not Regions.IsValid(c) or not Regions.IsValid(c.StaticMesh) then return end
    local model = models[Objects.GetObjectPathName(c.StaticMesh)]
    if not model or not model.Groups or cache.receivers[c] then return end
    if c:ComponentHasTag("FlashlightIgnore") or c:ComponentHasTag("FlashlightEmissive") then return end
    if not model.bAutomatic and not c:ComponentHasTag("FlashlightSurface") then return end
    local frame = Regions.Frame(c)
    if not frame then return end
    local bb = c.StaticMesh:GetBoundingBox()
    local lo,hi = bb.Min,bb.Max
    local center = Geometry.ToWorld(frame,(lo.X+hi.X)/2,(lo.Y+hi.Y)/2,(lo.Z+hi.Z)/2)
    local radius = .5*frame.scale*math.sqrt((hi.X-lo.X)^2+(hi.Y-lo.Y)^2+(hi.Z-lo.Z)^2)
    local near = Regions.Intersections(cache.boxes,center,radius)
    if not near then return end
    cache.tree = cache.tree or Regions.IndexBoxes(cache.boxes)
    local instance = {component=c, frame=frame, model=model, points={}}
    instance.first = #cache.groups+1
    for _,group in ipairs(model.Groups) do
        local sphere = Geometry.ToWorld(frame,group[1],group[2],group[3])
        sphere.rad = group[4]*frame.scale
        local boxes = Regions.Intersections(near,sphere,sphere.rad)
        if boxes then
            sphere.instance,sphere.faces,sphere.boxes = instance,group[5],boxes
            Regions.Link(cache,sphere,group,frame)
        end
    end
    if #cache.groups<instance.first then return end
    instance.last = #cache.groups
    instance.remaining = instance.last-instance.first+1
    -- 保持注册顺序，实例只记连续组号。给烘焙顶点的舍入和引擎浮点误差留出余量。
    local bounds = Geometry.WorldBounds(center,frame,(hi.X-lo.X)*.5,(hi.Y-lo.Y)*.5,(hi.Z-lo.Z)*.5)
    instance.bounds = Geometry.RegionBounds(bounds,near,.1+.01*frame.scale)
    cache.nearby = nil
    cache.receivers[c] = instance
end

function Regions.New(pawn, regionClass)
    if UGCGameSystem.IsServer() then return end
    local boxes = Regions.ReadBoxes(pawn,regionClass)
    if #boxes==0 then return end
    local tree = Regions.IndexBoxes(boxes)
    return {boxes=boxes, tree=tree, buildings=tree.byBuilding, receivers={}, groups={}, builtCount=0}
end

-- 文件内使用。碰撞采样矩形只存六个数，按局部坐标生成顶点，镜像由 Panel 处理。
function Regions.Rectangle(frame, face)
    local axis, d = math.abs(face[1]), face[2]
    local function point(u, v)
        if axis == 1 then return Geometry.ToWorld(frame, d, u, v) end
        if axis == 2 then return Geometry.ToWorld(frame, u, d, v) end
        return Geometry.ToWorld(frame, u, v, d)
    end
    local a, b, c, e = face[3], face[4], face[5], face[6]
    local poly = {point(a,c),point(b,c),point(b,e),point(a,e)}
    if (axis == 2) ~= (face[1] < 0) then poly[2],poly[4] = poly[4],poly[2] end
    return poly
end

-- 只有入光的分组才转换顶点。每个实例的共享顶点只转换一次。
function Regions.BuildGroup(group, first, last, result)
    local inst = group.instance
    local points, source = inst.points, inst.model.Vertices
    local clips = {}
    for index=first or 1,last or #group.faces do
        local face = group.faces[index]
        local poly
        -- 采样面支持紧凑矩形和含斜面的顶点索引。未覆盖的位置仍可由普通射线补足。
        if inst.model.bSampled and not source then
            if #face == 6 then
                poly = Regions.Rectangle(inst.frame,face)
            else
                -- 局部补面直接记录三到四个点。大建筑仍使用原来的紧凑矩形和空间分组。
                poly = {}
                for j,v in ipairs(face) do
                    poly[j] = Geometry.ToWorld(inst.frame,v[1],v[2],v[3])
                end
            end
        else
            poly = {}
            for j,id in ipairs(face) do
                if not points[id] then
                    local v = source[id]
                    points[id] = Geometry.ToWorld(inst.frame,v[1],v[2],v[3])
                end
                poly[j] = points[id]
            end
        end
        Geometry.Partition(poly,group.boxes,clips)
    end
    local panels = result or {}
    for _,clip in ipairs(clips) do
        local panel = Geometry.Panel(clip,inst.frame.sign)
        if panel then
            if inst.model.bSampled or inst.model.BoxBounds then panel.sampled = inst end
            panels[#panels+1] = panel
        end
    end
    if last and last<#group.faces then return end
    if #panels>0 then group.bounds=Geometry.PanelBounds(panels) end
    return panels
end

-- 每轮扫描只保留本次镜头相关的队列。半成品留在原分组，转回来时继续，不向渲染发布。
function Regions.EnableWarmup(cache)
    cache.warm = {front={},near={},index=1}
end

-- 先处理光锥内的分组，再预热同一批候选中的近邻。每次最多四组、24 面，
-- 每四面检查一次时间。无高精度时钟时仍受数量限制。
function Regions.StepWarmup(cache, clock, perf)
    local warm = cache.warm
    local front,near = warm.front,warm.near
    local i,last = warm.index,#front+#near
    local start = perf and perf.clock()
    local deadline = clock and clock()+1.25
    local done,faces = 0,0
    local bRefresh = false
    while i<=last and done<4 and faces<24 do
        local g = front[i] or near[i-#front]
        local nextFace = g.nextFace or 1
        local stop = math.min(nextFace+3,#g.faces,nextFace+23-faces)
        g.staging = g.staging or {}
        local panels = Regions.BuildGroup(g,nextFace,stop,g.staging)
        faces = faces+stop-nextFace+1
        if panels then
            g.panels,g.staging,g.nextFace = panels,nil,nil
            g.instance.remaining = g.instance.remaining-1
            cache.builtCount = cache.builtCount+1
            done = done+1
            if i==#front then bRefresh = true end
            i = i+1
        else
            g.nextFace = stop+1
        end
        if deadline and clock()>=deadline then break end
    end
    warm.index = i
    if perf then
        perf.warmDt = perf.clock()-start
        perf.warmSteps = perf.warmSteps+1
        perf.warmFaces = perf.warmFaces+faces
        perf.warmMax = math.max(perf.warmMax,perf.warmDt)
        perf.newGroups = perf.newGroups+done
    end
    return bRefresh
end

-- 按实际裁剪的四棱台建立查询盒。缓存只存候选组，精确裁剪和遮挡仍用这一帧的视角。
function Regions.QueryBounds(v, scale)
    local d, r = v.range, v.range*scale
    local x, y, z = v.X+d*v.fx, v.Y+d*v.fy, v.Z+d*v.fz
    local w = (math.abs(v.rx)+math.abs(v.tx))*r
    local h = (math.abs(v.ry)+math.abs(v.ty))*r
    local t = math.abs(v.tz)*r
    return {slope=scale, x0 = math.min(v.X, x-w), x1 = math.max(v.X, x+w),
        y0 = math.min(v.Y, y-h), y1 = math.max(v.Y, y+h),
        z0 = math.min(v.Z, z-t), z1 = math.max(v.Z, z+t)}
end

-- 仅缓存候选。转动或平移超出预留框才重新走层次索引，投影、朝向和裁剪始终用本次视角。
function Regions.Overlaps(node, q)
    -- 旧的射线过滤按盒的包围球粗判。保守放大上级边界，叶子再用真实 AABB 筛精确面。
    local pad = node.rad*q.pad
    return node.x1+pad>=q.x0 and node.x0-pad<=q.x1 and node.y1+pad>=q.y0 and node.y0-pad<=q.y1
        and node.z1+pad>=q.z0 and node.z0-pad<=q.z1
end

function Regions.IntersectsQuery(b, q)
    local x,y,z = b.ex or b.rad,b.ey or b.rad,b.ez or b.rad
    return b.X+x>=q.x0 and b.X-x<=q.x1 and b.Y+y>=q.y0 and b.Y-y<=q.y1
        and b.Z+z>=q.z0 and b.Z-z<=q.z1
end

function Regions.Collect(cache, region, q, ids)
    if not region.box.bHasCandidates or (q and not Regions.Overlaps(region,q)) then return end
    ids.boxes[#ids.boxes+1] = region.index
    if q and not Regions.IntersectsQuery(region.box.bounds,q) then return end
    for i=1,#region do
        local id = region[i]
        local instance = cache.groups[id].instance
        if instance.visit ~= ids.serial then
            instance.visit = ids.serial
            if not q or Regions.IntersectsQuery(instance.bounds,q) then
                ids[#ids+1] = id
            end
        end
    end
end

function Regions.QueryTree(cache, query)
    local c = cache.nearby
    if query and c and query.slope<=c.slope and query.x0>=c.x0 and query.x1<=c.x1 and query.y0>=c.y0 and query.y1<=c.y1
        and query.z0>=c.z0 and query.z1<=c.z1 then return c end
    local tree = cache.tree
    cache.serial = (cache.serial or 0)+1
    c = {boxes={},serial=cache.serial}
    if query then
        local m = 160
        c.x0,c.x1,c.y0,c.y1,c.z0,c.z1 = query.x0-m,query.x1+m,query.y0-m,query.y1+m,query.z0-m,query.z1+m
        -- ConeTest 允许轴向多一个半径、横向多 (1.1 + 斜率) 个半径。
        c.slope = query.slope
        c.pad = math.sqrt(1+(1.1+query.slope)^2)
        query = c
        cache.nearby = c
        if not Regions.Overlaps(tree,query) then return c end
    end
    for _,building in ipairs(tree) do
        if not query or Regions.Overlaps(building,query) then
            for _,box in ipairs(building) do
                Regions.Collect(cache,tree.byBox[box],query,c)
            end
        end
    end
    -- 区域可能交叉或分属不同建筑。稳定顺序只在候选变化时重建一次。
    table.sort(c.boxes)
    table.sort(c)
    return c
end

-- 文件内使用。六个方向都没有越出预留范围才复用，转向、横移和调参共用同一规则。
function Regions.Candidates(cache, instance, q)
    local c = instance.nearby
    if c and q.x0>=c.x0 and q.x1<=c.x1 and q.y0>=c.y0 and q.y1<=c.y1 and q.z0>=c.z0 and q.z1<=c.z1 then
        return c
    end
    local margin = 160
    local x0,x1,y0,y1,z0,z1 = q.x0-margin,q.x1+margin,q.y0-margin,q.y1+margin,q.z0-margin,q.z1+margin
    c = c or {}
    c.x0,c.x1,c.y0,c.y1,c.z0,c.z1 = x0,x1,y0,y1,z0,z1
    local count = 0
    for i=instance.first,instance.last do
        local g = cache.groups[i]
        local b = g.bounds or g.coarse or g
        if (g.bounds or not g.panels) and b.X+(b.ex or g.rad)>=x0 and b.X-(b.ex or g.rad)<=x1
            and b.Y+(b.ey or g.rad)>=y0 and b.Y-(b.ey or g.rad)<=y1
            and b.Z+(b.ez or g.rad)>=z0 and b.Z-(b.ez or g.rad)<=z1 then
            count = count+1
            c[count] = g
        end
    end
    for i=#c,count+1,-1 do c[i] = nil end
    instance.nearby = c
    return c
end

-- 文件内使用。实例已通过的平面不再检查，分组完全在内时仍保留逐面朝向和圆锥测试。
function Regions.EmitGroups(cache, instance, view, priority, emit, sides, scratch, query, perf)
    local tick = perf and query and perf.clock()
    local list = query and Regions.Candidates(cache, instance, query)
    if tick then perf.bvhMs = perf.bvhMs+perf.clock()-tick end
    if perf then perf.groups = perf.groups+(list and #list or (instance.last-instance.first+1)) end
    local groups = list or cache.groups
    local firstIndex,lastIndex = list and 1 or instance.first,list and #list or instance.last
    local warm = cache.warm
    if warm and instance.remaining>0 then
        local before = #warm.front
        for i=firstIndex,lastIndex do
            local g = groups[i]
            if not g.panels then
                if priority(view,g) then
                    warm.front[#warm.front+1] = g
                elseif (g.X-view.X)^2+(g.Y-view.Y)^2+(g.Z-view.Z)^2 <= (view.range+g.rad+160)^2 then
                    warm.near[#warm.near+1] = g
                end
            end
        end
        -- 完整模型按组件接管，在当前视角所需分组就绪前先保留射线。采样模型按面接管。
        if #warm.front>before and not instance.model.bSampled and not instance.model.BoxBounds then
            warm.waiting = warm.waiting or {}
            warm.waiting[instance.component] = true
            return
        end
    end
    for i=firstIndex,lastIndex do
        local group = groups[i]
        if (group.panels or not warm) and priority(view,group) then
            if not group.panels then
                local first = perf and perf.clock()
                group.panels = Regions.BuildGroup(group)
                if perf then
                    perf.firstMs = perf.firstMs+perf.clock()-first
                    perf.newGroups = perf.newGroups+1
                end
                cache.builtCount = cache.builtCount+1
            end
            if group.bounds then
                local pending = sides
                if sides and #sides>0 then
                    pending = Geometry.ReducePlanes(group.bounds,view,sides,scratch)
                end
                if not sides or pending then
                    for _,panel in ipairs(group.panels) do emit(panel,pending,group) end
                end
            end
        end
    end
end

-- 同一实例的组号连续。父级已通过的裁剪面不再下传。
function Regions.Select(cache, view, priority, emit, sides, spanCone, perf)
    if UGCGameSystem.IsServer() or not cache or not cache.tree then return end
    if cache.warm then
        local warm = cache.warm
        warm.index,warm.waiting = 1,nil
        for i=#warm.front,1,-1 do warm.front[i] = nil end
        for i=#warm.near,1,-1 do warm.near[i] = nil end
    end
    local tick = perf and perf.clock()
    local query = spanCone and view.range and Regions.QueryBounds(view,spanCone)
    local list = Regions.QueryTree(cache,query)
    if perf then perf.bvhMs = perf.bvhMs+perf.clock()-tick end
    local active
    for _,id in ipairs(list.boxes) do
        local box = cache.boxes[id]
        if priority(view,box) then
            active = active or {}
            active[#active+1] = box
        end
    end
    if not active then return end
    local instancePlanes,groupPlanes = {},{}
    for i=1,#list do
        local instance = cache.groups[list[i]].instance
        local pending = sides and Geometry.ReducePlanes(instance.bounds,view,sides,instancePlanes)
        if (not sides or pending) and Regions.IsValid(instance.component) then
            local bLarge = instance.last-instance.first >= 16
            Regions.EmitGroups(cache,instance,view,priority,emit,pending,groupPlanes,bLarge and query,perf)
        end
    end
    return active,cache.warm and cache.warm.waiting
end

-- 文件内使用。仅在一个区域完整包含包围球时省去框外补光。
function Regions.ContainsBounds(boxes, sphere)
    for _, box in ipairs(boxes) do
        if Geometry.Intersects(box, sphere, -sphere.rad) then return true end
    end
    return false
end

function Regions.Contains(boxes, point)
    if boxes then
        for _,box in ipairs(boxes) do
            if Geometry.Intersects(box,point,0) then return true end
        end
    end
    return false
end

-- 可选的外圈细件过滤。按模型局部坐标和法线区分细护栏和同高度的实体顶盖。
-- 局部轴已包含缩放，投影时除以轴长平方，兼容镜像和非等比实例。
function Regions.IgnoreOuter(inst, point, normal)
    local frame, rule = inst.frame, inst.model.IgnoreOuter
    local x,y,z = point.X-frame.X,point.Y-frame.Y,point.Z-frame.Z
    local up = frame[3]
    local lenSq = up.X*up.X+up.Y*up.Y+up.Z*up.Z
    local height = (x*up.X+y*up.Y+z*up.Z)/lenSq
    if height < rule.MinZ then return false end
    if height < rule.RingZ then
        if not normal then return false end
        local dot = normal.X*up.X+normal.Y*up.Y+normal.Z*up.Z
        if dot*dot > .0025*lenSq then return false end
    end
    local a,b = frame[1],frame[2]
    local dx = (x*a.X+y*a.Y+z*a.Z)/(a.X*a.X+a.Y*a.Y+a.Z*a.Z)-rule.CenterX
    local dy = (x*b.X+y*b.Y+z*b.Z)/(b.X*b.X+b.Y*b.Y+b.Z*b.Z)-rule.CenterY
    return dx*dx+dy*dy >= rule.Radius*rule.Radius
end

-- 碰撞采样只覆盖已确认的局部平面。小斜面、空隙等缺失部分仍可由普通射线补足。
-- 仅检查本次光锥实际投影的面，凸多边形已裁过区域盒。
function Regions.InPanel(p, frame, point)
    -- 边叉积再点乘法线，等价于先将命中点正投影到面上。面边缘不扩张。
    local n, sign = p.n, frame.sign
    local a = p[#p]
    for _,b in ipairs(p) do
        local x,y,z = b.X-a.X,b.Y-a.Y,b.Z-a.Z
        local u,v,w = point.X-a.X,point.Y-a.Y,point.Z-a.Z
        if sign*((y*w-z*v)*n.X+(z*u-x*w)*n.Y+(x*v-y*u)*n.Z) < -.01 then return false end
        a = b
    end
    return true
end

-- 命中点到最近边段的距离扣除法向分量。端点也用圆形容差，避免斜角额外扩张。
local surfaceSlackCm = 5
function Regions.NearEdge(p, point, distance2)
    local limit = surfaceSlackCm*surfaceSlackCm+distance2
    local a = p[#p]
    for _,b in ipairs(p) do
        local x,y,z = b.X-a.X,b.Y-a.Y,b.Z-a.Z
        local u,v,w = point.X-a.X,point.Y-a.Y,point.Z-a.Z
        local len = x*x+y*y+z*z
        local dot = x*u+y*v+z*w
        if dot>0 and len>0 then
            local t = dot>=len and 1 or dot/len
            u,v,w = u-t*x,v-t*y,w-t*z
        end
        if u*u+v*v+w*w <= limit+.00001 then return true end
        a = b
    end
    return false
end

-- 严格命中优先，其次为面内厚度容差，最后才是边缘容差。只查询当前光锥内同组件的面。
function Regions.SampledHit(scan, component, point, normal)
    local list = scan.sampled and scan.sampled[component]
    if not list then return false end
    local bRelaxed,bEdge = false,false
    for _,p in ipairs(list) do
        local n = p.n
        local dx,dy,dz = point.X-p.X,point.Y-p.Y,point.Z-p.Z
        local distance = math.abs(dx*n.X+dy*n.Y+dz*n.Z)
        if distance <= surfaceSlackCm then
            local r2 = dx*dx+dy*dy+dz*dz
            local bStrict = distance<=.25 and r2<=(p.rad+.25)^2
            if bStrict and Regions.InPanel(p,p.sampled.frame,point) then return true,false,false end
            if not bRelaxed and scan.bSurfaceSlack and normal and r2<=(p.rad+surfaceSlackCm)^2+distance*distance
                and n.X*normal.X+n.Y*normal.Y+n.Z*normal.Z>=.99 then
                if not bStrict and Regions.InPanel(p,p.sampled.frame,point) then
                    bRelaxed = true
                elseif not bEdge and Regions.NearEdge(p,point,distance*distance) then
                    bEdge = true
                end
            end
        end
    end
    return bRelaxed or bEdge,bRelaxed or bEdge,bEdge and not bRelaxed
end

-- 精确面只接管已注册组件的框内部分。启用过滤时才排除框内的其他物体。
function Regions.ForComponent(scan, component, bRay)
    if scan.waiting and scan.waiting[component] then return end
    local inst = scan.receivers and scan.receivers[component]
    if bRay and inst and inst.model and (inst.model.bSampled or inst.model.BoxBounds) then return end
    if scan.regions and (scan.bFilterUnmarked or inst) then
        return scan.regions
    end
end

-- 对需要扣除精确面的网格，只保留框外部分。
function Regions.Outside(poly, boxes)
    local todo
    for _,box in ipairs(boxes) do
        local bSeparate, bFullyInside = false, true
        for j=1,3 do
            local a = box[j]
            local lo,hi = math.huge,-math.huge
            for _,p in ipairs(poly) do
                local d = (p.X-box.X)*a.X+(p.Y-box.Y)*a.Y+(p.Z-box.Z)*a.Z
                if d<lo then lo=d end
                if d>hi then hi=d end
            end
            if hi < -a.extent or lo > a.extent then bSeparate=true break end
            if hi>a.extent or lo < -a.extent then bFullyInside=false end
        end
        if not bSeparate then
            if bFullyInside then return {} end
            todo = todo or {}
            todo[#todo+1] = box
        end
    end
    if todo then return Geometry.Partition(poly,todo) end
    -- nil 表示沿用调用方的原始面及索引。
end

-- 只有命中辅助组件时才用组件列表重查，最多穿过两层。严格区域筛选仍按 Actor 忽略。
function Regions.Trace(cache, boxes, pawn, start, target, hit, ignore, rules, skip, perf, decisions)
    if UGCGameSystem.IsServer() then return false,0 end
    local skipped, components
    local channel = ECollisionChannel.ECC_Visibility
    for extra=0,2 do
        local tick = perf and perf.clock()
        local bHit
        if components then
            bHit = STExtraBlueprintFunctionLibrary.LineTraceByChannelEx(hit,pawn,start,target,skipped or ignore,components,channel)
        else
            bHit = UGCSceneQueryUtility.QueryByLineWithChannel(hit,pawn,start,target,skipped or ignore,channel)
        end
        if perf then
            perf.traceMs = perf.traceMs+perf.clock()-tick
            perf.traces = perf.traces+1
        end
        if not bHit then return false,extra end
        local bStrict = boxes and Regions.Contains(boxes,hit.ImpactPoint)
        if not bStrict and not rules then return true,extra end
        local c = Objects.GetObjectFromWeakObjectPtr(hit.Component)
        if not Regions.IsValid(c) then return false,extra end
        local check = perf and perf.clock()
        local bSkip = decisions and decisions[c]
        if bSkip == nil and rules then
            bSkip = skip(c,rules)
            if decisions then decisions[c] = bSkip end
        end
        if perf then perf.filterMs = perf.filterMs+perf.clock()-check end
        if bSkip then
            if perf then perf.skipped = perf.skipped+1 end
            if extra==2 or not STExtraBlueprintFunctionLibrary or not STExtraBlueprintFunctionLibrary.LineTraceByChannelEx then
                return false,extra
            end
            components = components or {}
            components[#components+1] = c
        elseif not bStrict or cache.receivers[c] then
            return true,extra
        else
            if extra==2 then return false,extra end
            local owner = c:GetOwner()
            if not Regions.IsValid(owner) then return false,extra end
            if not skipped then
                skipped = {}
                for i,actor in ipairs(ignore) do skipped[i] = actor end
            end
            skipped[#skipped+1] = owner
        end
    end
    return false,2
end

return Regions
