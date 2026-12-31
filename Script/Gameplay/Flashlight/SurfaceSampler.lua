-- D+ 的世界空间采样和精确面投影。每份扫描归属于本地手电组件。
local Sampler = {}
local Perf = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Performance')
local Regions = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceRegions')
local Projection = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceProjection')
local Geometry = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceGeometry')
local Parts = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceParts')
local vec = Vector.New
local valid = Regions.IsValid
local maxRange, cone = 1500, math.tan(math.rad(22))
function Sampler.Dot(a, b)
    return a.X*b.X+a.Y*b.Y+a.Z*b.Z
end

function Sampler.Distance(a, b)
    return math.sqrt((a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2)
end

function Sampler.Enabled(c, bOn)
    if valid(c) and c.bVisible ~= bOn then c:SetVisibility(bOn, false) end
end

function Sampler.Locate(c, pos, rot)
    c:K2_SetWorldLocationAndRotation(pos, rot, false, nil, true)
end

-- 分段 0/1/2 对应近中远档。关闭衰减时只提交原始网格到 0。
-- 某档在新视角消失时必须清空旧几何，避免上一帧的光斑残留。
function Sampler.UploadSection(c, active, i, vs, ix, uv, ns)
    if ix and #ix>0 then
        c:CreateMeshSection_LinearColor(i-1, vs, ix, ns, uv, {}, {}, false)
        active[i] = true
        return #ix
    end
    if active[i] then
        c:ClearMeshSection(i-1)
        active[i] = false
    end
    return 0
end

function Sampler.Trace(s, eye, target, hit, ignore, boxes, decisions)
    local rules = s.scene and s.scene.rayRules
    local perf = s.perf and s.perf.bSampling and s.perf or nil
    if not rules and not boxes and not perf then
        return UGCSceneQueryUtility.QueryByLineWithChannel(hit, s.pawn, eye, target, ignore or s.ignore, ECollisionChannel.ECC_Visibility)
    end
    local bHit, extra = Regions.Trace(s.surfaceCache,boxes,s.pawn,eye,target,hit,ignore or s.ignore,rules,Parts.SkipRay,perf,decisions)
    if extra>0 then s.regionExtra = (s.regionExtra or 0)+extra end
    return bHit
end

-- D+ 在相机前方铺一张稀疏采样网。坐标固定在发起采样的视角，
-- 转动时只更新投影 UV。没有按时间淘汰的点，也不从单个命中推导整面墙。
local span = 1.10
function Sampler.View(pos, rot, f)
    local yaw = math.rad(rot.Yaw)
    local x, y = math.cos(yaw), math.sin(yaw)
    return {X = pos.X, Y = pos.Y, Z = pos.Z, fx = f.X, fy = f.Y, fz = f.Z,
        rx = -y, ry = x, tx = f.Z*x, ty = f.Z*y, tz = -math.cos(math.rad(rot.Pitch))}
end

function Sampler.Moved(a, b, cm, angle)
    return not b or (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2>cm*cm
        or (a.fx-b.fx)^2+(a.fy-b.fy)^2+(a.fz-b.fz)^2>angle*angle
end

-- 整张地图共用限额，项目在组件入口提供可选的表面布局。
local maxBoxes, maxNewBoxes, maxRooms = 8, 2, 2

function Sampler.Transform(c)
    local pos, r, t = c:K2_GetComponentLocation(), c:K2_GetComponentRotation(), c:K2_GetComponentScale()
    if math.abs(r.Pitch)+math.abs(r.Roll)>.1 or math.min(t.X, t.Y, t.Z) <= 0 then return end
    local ax, ay = math.cos(math.rad(r.Yaw)), math.sin(math.rad(r.Yaw))
    return function(x, y, z)
        return {X = pos.X+x*t.X*ax-y*t.Y*ay, Y = pos.Y+x*t.X*ay+y*t.Y*ax, Z = pos.Z+z*t.Z}
    end, t, pos, ax, ay
end

function Sampler.Bounds(world, t, lo, hi)
    local a, b, c = hi.X-lo.X, hi.Y-lo.Y, hi.Z-lo.Z
    local p = world(lo.X+a*.5, lo.Y+b*.5, lo.Z+c*.5)
    p.rad = .5*math.sqrt((a*t.X)^2+(b*t.Y)^2+(c*t.Z)^2)
    return p
end

Sampler.ConeTest = Projection.ConeTest

function Sampler.Normal(a, b, c)
    local x, y, z = b.X-a.X, b.Y-a.Y, b.Z-a.Z
    local u, v, w = c.X-a.X, c.Y-a.Y, c.Z-a.Z
    local i, j, k = y*w-z*v, z*u-x*w, x*v-y*u
    local len = math.sqrt(i*i+j*j+k*k)
    if len<.01 then return end
    return {X = i/len, Y = j/len, Z = k/len}
end

function Sampler.Quad(list, a, b, c, d, n)
    local p = {X = (a.X+c.X)*.5, Y = (a.Y+c.Y)*.5, Z = (a.Z+c.Z)*.5, n = n}
    p.rad = math.max(Sampler.Distance(p, a), Sampler.Distance(p, b))
    for i, q in ipairs({a, b, c, d}) do p[i] = {X = q.X, Y = q.Y, Z = q.Z, n = n} end
    list[#list+1] = p
end

-- 仅读碰撞包围盒，不枚举渲染网格。薄托盘和不规则形体留给射线。
function Sampler.BoxIndex(s, g)
    local baked = g.baked
    local key = baked or g.name
    local meta = s.boundCache[key]
    if not meta and baked then
        meta = {}
        for i, b in ipairs(baked.BoxBounds) do
            meta[i] = {i, {X=b[1],Y=b[2],Z=b[3]}, {X=b[4],Y=b[5],Z=b[6]}}
        end
        s.boundCache[key] = meta
    elseif not meta then
        meta = {}
        local cv = g.root.StaticMesh.BodySetup.AggGeom.ConvexElems
        for i = 1, math.min(#cv, 48) do
            local b = cv[i].ElemBox
            local a, z = b.Min, b.Max
            if z.Z-a.Z>18 and z.X-a.X>15 and z.Y-a.Y>15 then
                meta[#meta+1] = {i, {X = a.X, Y = a.Y, Z = a.Z}, {X = z.X, Y = z.Y, Z = z.Z}}
            end
        end
        s.boundCache[key] = meta
    end
    local list = {}
    for _, m in ipairs(meta) do
        local p = Sampler.Bounds(g.world, g.scale, m[2], m[3])
        p.group, p.index, p.lo, p.hi = g, m[1], m[2], m[3]
        list[#list+1] = p
    end
    return list
end

-- 只在被选中的凸包首次入光时取八点。按局部正交轴还原六面，再应用实例的非等比缩放。
function Sampler.ReadCorners(b)
    local vv = b.group.root.StaticMesh.BodySetup.AggGeom.ConvexElems[b.index].VertexData
    if #vv ~= 8 then return false end
    local p, edges = {}, {}
    for i = 1, 8 do
        local q = vv[i]
        p[i] = {X = q.X, Y = q.Y, Z = q.Z}
        if i>1 then
            local a = p[1]
            local len = Sampler.Distance(q, a)
            if len<.01 then return false end
            edges[#edges+1] = {X = (q.X-a.X)/len, Y = (q.Y-a.Y)/len, Z = (q.Z-a.Z)/len, len = len}
        end
    end
    table.sort(edges, function(a, c) return a.len<c.len end)
    local axes = {}
    for _, d in ipairs(edges) do
        if (not axes[1] or math.abs(Sampler.Dot(axes[1], d))<.15) and
           (not axes[2] or math.abs(Sampler.Dot(axes[2], d))<.15) then
            axes[#axes+1] = d
            if #axes == 3 then break end
        end
    end
    if #axes ~= 3 then return false end
    local corners = {}
    for _, q in ipairs(p) do
        local key = 1
        for j, d in ipairs(axes) do
            local t = (Sampler.Dot(q, d)-Sampler.Dot(p[1], d))/d.len
            if t>.5 then key = key+2^(j-1) t = t-1 end
            if math.abs(t)>.2 then return false end
        end
        if corners[key] then return false end
        corners[key] = q
    end
    return corners
end

local faces = {{1, 2, 4, 3}, {5, 6, 8, 7}, {1, 2, 6, 5}, {3, 4, 8, 7}, {1, 3, 7, 5}, {2, 4, 8, 6}}
function Sampler.BoxPanels(b, corners)
    local p, list = {}, {}
    for i, q in ipairs(corners) do p[i] = b.group.world(q.X, q.Y, q.Z) end
    for _, f in ipairs(faces) do
        local a, c, d, e = p[f[1]], p[f[2]], p[f[3]], p[f[4]]
        local n = Sampler.Normal(a, c, e)
        if not n then return false end
        if Sampler.Dot(n, a)<Sampler.Dot(n, b) then n.X, n.Y, n.Z = -n.X, -n.Y, -n.Z end
        Sampler.Quad(list, a, c, d, e, n)
    end
    return list
end

-- 规则实心模型使用局部盒的六个面，不占用房间或箱堆的候选名额。
-- 按实例变换八角，保留旋转、镜像及各轴缩放。只在第一次进入光锥时构建面。
function Sampler.AddSolid(job, root, actor)
    local frame = Regions.Frame(root)
    if not frame then return end
    local bb = root.StaticMesh:GetBoundingBox()
    local a, b = bb.Min, bb.Max
    local cx, cy, cz = (a.X+b.X)*.5, (a.Y+b.Y)*.5, (a.Z+b.Z)*.5
    local g = Geometry.ToWorld(frame, cx, cy, cz)
    local corner = Geometry.ToWorld(frame, b.X, b.Y, b.Z)
    g.rad = Sampler.Distance(g, corner)
    g.root, g.actor, g.solidFrame = root, actor, frame
    g.lo = {X = a.X, Y = a.Y, Z = a.Z}
    g.hi = {X = b.X, Y = b.Y, Z = b.Z}
    job.groups[#job.groups+1] = g
end

function Sampler.SolidPanels(g)
    local corners = {}
    for _, z in ipairs({g.lo.Z, g.hi.Z}) do
        for _, y in ipairs({g.lo.Y, g.hi.Y}) do
            corners[#corners+1] = {X = g.lo.X, Y = y, Z = z}
            corners[#corners+1] = {X = g.hi.X, Y = y, Z = z}
        end
    end
    local function world(x, y, z) return Geometry.ToWorld(g.solidFrame, x, y, z) end
    return Sampler.BoxPanels({group = {world = world}, X = g.X, Y = g.Y, Z = g.Z}, corners)
end

function Sampler.AddSurfaces(s, e)
    local world, t, pos, ax, ay = Sampler.Transform(e.root)
    if not world then return end
    local bb = e.root.StaticMesh:GetBoundingBox()
    local g = Sampler.Bounds(world, t, bb.Min, bb.Max)
    g.root, g.world, g.scale, g.name = e.root, world, t, e.name
    g.origin, g.ax, g.ay = pos, ax, ay
    g.layout, g.baked = e.layout, e.baked
    if e.baked then g.path = UGCObjectUtility.GetObjectPathName(e.root.StaticMesh) end
    g.order = #s.groups+1
    s.groups[g.order] = g
end

Sampler.ClipPanel = Projection.ClipPanel
Sampler.AppendPanel = Projection.AppendPanel
Sampler.EmitPanel = Projection.EmitPanel

function Sampler.Nearer(a, b)
    if a.score ~= b.score then return a.score<b.score end
    return a.order<b.order
end

function Sampler.EmitBoxes(s, scan)
    local n = 0
    local q = scan.queue
    if not scan.bPending then return end
    scan.bPending = false
    for _, b in ipairs(q) do
        if b.panels == nil then
            local model = b.group.baked
            local key = (model and b.group.path or b.group.name).."/"..b.index
            local corners = s.cornerCache[key]
            if not corners and model then
                corners = {}
                for i=1,8 do
                    local p = model.Vertices[(b.index-1)*8+i]
                    corners[i] = {X=p[1],Y=p[2],Z=p[3]}
                end
                s.cornerCache[key] = corners
            elseif corners == nil and n<maxNewBoxes then
                n = n+1
                local bOK, r = pcall(Sampler.ReadCorners, b)
                corners = bOK and r or false
                s.cornerCache[key] = corners
            end
            if corners == nil then
                scan.bPending = true
            else
                b.panels = corners and Sampler.BoxPanels(b, corners) or false
            end
        end
        if b.panels and not scan.emitted[b] then
            scan.emitted[b] = true
            for _, p in ipairs(b.panels) do Sampler.EmitPanel(scan, p, false, nil, b.group.root) end
        end
    end
    if n>0 then
        s.boxReads = (s.boxReads or 0)+n
        s.peakBoxReads = math.max(s.peakBoxReads or 0, n)
    end
end

-- 文件内使用。精确面按实例和分组继承待裁剪平面，普通面仍用完整的六个平面。
function Sampler.PanelGeometry(s, scan)
    local v = scan.view
    scan.ignore = s.ignore
    scan.panelPoints, scan.panelIds, scan.rooms, scan.boxes = {}, {}, {}, {}
    local k = span*(v.cone or cone)
    local fx, fy, fz = v.fx*k, v.fy*k, v.fz*k
    scan.sides = {{v.fx, v.fy, v.fz, 8}, {-v.fx, -v.fy, -v.fz, -(v.range or maxRange)},
        {fx+v.rx, fy+v.ry, fz, 0}, {fx-v.rx, fy-v.ry, fz, 0},
        {fx+v.tx, fy+v.ty, fz+v.tz, 0}, {fx-v.tx, fy-v.ty, fz-v.tz, 0}}
    local perf = s.perf
    if perf then
        -- 只在监控时拆成两遍，每个阶段读一次时钟。复用候选数组，分组的临时平面须在回调内复制。
        local panels, planes = s.candidates, s.planes
        if not panels then
            panels, planes = {}, {}
            s.candidates, s.planes = panels, planes
        end
        local last, snapshot
        local detail = perf.bSampling and perf or nil
        local emitted = 0
        local count = 0
        local start = perf.clock()
        scan.regions, scan.waiting = Regions.Select(s.surfaceCache, v, Sampler.ConeTest, function(panel, pending, group)
            if not Projection.Visible(v, panel) then return end
            if group ~= last then
                snapshot = group.profilePlanes or {}
                group.profilePlanes = snapshot
                for i = 1, #pending do snapshot[i] = pending[i] end
                for i = #snapshot, #pending+1, -1 do snapshot[i] = nil end
                last = group
            end
            count = count+1
            panels[count], planes[count] = panel, snapshot
        end, scan.sides, k, detail)
        local selected = perf.clock()
        for i = 1, count do
            local before = #scan.panelIds
            Projection.EmitVisible(scan, panels[i], true, planes[i])
            if #scan.panelIds>before then
                emitted = emitted+1
            end
        end
        if detail then
            perf.candidates = perf.candidates+count
            perf.emitted = perf.emitted+emitted
        end
        perf.selectDt = selected-start
        perf.clipDt = perf.clock()-selected
    else
        scan.regions, scan.waiting = Regions.Select(s.surfaceCache, v, Sampler.ConeTest, function(panel, pending)
            Sampler.EmitPanel(scan, panel, true, pending)
        end, scan.sides, k)
    end
    s.regionTriangles = math.floor(#scan.panelIds/3)
    scan.bakedTriangles = s.regionTriangles
    local rooms, boxes = {}, {}
    local previous = s.chosen
    for _, g in ipairs(s.groups or {}) do
        local score = Sampler.ConeTest(v, g, g.layout ~= nil)
        -- 烘焙凸包已由区域树处理，框内不再选取或提交第二份箱面。
        if score and valid(g.root) and not (g.baked and scan.receivers and scan.receivers[g.root] and scan.regions
            and Regions.ContainsBounds(scan.regions, g)) then
            if g.solidFrame then
                if valid(g.actor) and g.actor.bHidden ~= true and g.actor.bHidden ~= 1
                    and g.root.bVisible and g.root.bVisible ~= 0 and g.root.bHiddenInGame ~= true and g.root.bHiddenInGame ~= 1 then
                    if g.panels == nil then g.panels = Sampler.SolidPanels(g) end
                    if g.panels then
                        scan.solids = scan.solids or {}
                        scan.solids[g.root] = true
                        for _, p in ipairs(g.panels) do Sampler.EmitPanel(scan, p, false, nil, g.root) end
                    end
                end
            elseif g.layout ~= nil then
                g.score = score
                rooms[#rooms+1] = g
            else
                if not g.boxes then
                    local bOK, list = pcall(Sampler.BoxIndex, s, g)
                    g.boxes = bOK and list or {}
                end
                for _, b in ipairs(g.boxes) do
                    local rank = Sampler.ConeTest(v, b, true)
                    if rank and b.panels ~= false then
                        -- 同等条件保留上轮的近景，减少预算边界处箱子来回切换。
                        b.score, b.order = rank-(previous and previous[b] and 12 or 0), g.order*64+b.index
                        boxes[#boxes+1] = b
                    end
                end
            end
        end
    end
    table.sort(rooms, Sampler.Nearer)
    for i = 1, math.min(#rooms, maxRooms) do
        local g = rooms[i]
        g.panels = g.panels or g.layout.BuildPanels(g, Sampler)
        scan.rooms[g.root] = g
        for _, p in ipairs(g.panels) do Sampler.EmitPanel(scan, p, false, nil, g.root) end
    end
    table.sort(boxes, Sampler.Nearer)
    scan.queue, scan.bPending, scan.emitted = {}, true, {}
    s.chosen = {}
    for i = 1, math.min(#boxes, maxBoxes) do
        local b = boxes[i]
        local c = b.group.root
        local list = scan.boxes[c] or {}
        list[#list+1] = b
        scan.boxes[c] = list
        scan.queue[i] = b
        s.chosen[b] = true
    end
    s.boxCandidates, s.boxCount = #boxes, #scan.queue
    Sampler.EmitBoxes(s, scan)
end

-- 只跳过已有覆盖面的命中点。同一栋教室的门洞、走廊等仍由普通射线判断。
function Sampler.Covered(scan, c, hit, normal)
    if scan.solids and scan.solids[c] then return true end
    if scan.parts and scan.parts[c] and scan.parts[c].bCovered then return true end
    if scan.coveredBoxes and scan.coveredBoxes[c] then return true end
    local inst = scan.receivers and scan.receivers[c]
    if inst and inst.model and inst.model.IgnoreOuter and Regions.IgnoreOuter(inst, hit, normal)
        and Regions.Contains(scan.regions, hit) then return true end
    if scan.sampled then
        local bHit,bRelaxed,bEdge = Regions.SampledHit(scan,c,hit,normal)
        if bHit then return true,bRelaxed,bEdge end
    end
    local regions = Regions.ForComponent(scan, c, true)
    if regions and Regions.Contains(regions, hit) then return true end
    local g = scan.rooms[c]
    if g and g.layout.Contains(g, hit) then return true end
    local boxes = scan.boxes[c]
    if boxes then
        local group = boxes[1].group
        if group.baked and scan.receivers and scan.receivers[c] and Regions.Contains(scan.regions, hit) then return false end
        local dx, dy = hit.X-group.origin.X, hit.Y-group.origin.Y
        local x = (dx*group.ax+dy*group.ay)/group.scale.X
        local y = (dy*group.ax-dx*group.ay)/group.scale.Y
        local z = (hit.Z-group.origin.Z)/group.scale.Z
        for _, b in ipairs(boxes) do
            local a, d = b.lo, b.hi
            if b.panels ~= false and x >= a.X-.3 and x <= d.X+.3 and y >= a.Y-.3 and y <= d.Y+.3
                and z >= a.Z-.3 and z <= d.Z+.3 then return true end
        end
    end
    return false
end

-- 移动格保持均匀，静止只向已有间隔插点。两张网使用同一串坐标和索引。
-- 3 → 6 时保留九个移动样本，最多再补 27 个点。
function Sampler.NewScan(v, n, bAdaptive, still)
    n = math.min(6, math.max(2, n or 3))
    local count = bAdaptive and math.min(6, math.max(n, still or 6)) or n
    local axis, base, coarse, spacing = {}, {}, {}, 2*span/(n-1)
    for i = 1, n do axis[i] = -span+(i-1)*spacing end
    while #axis<count do
        local best, score = 1, -1
        for i = 1, #axis-1 do
            local gap = axis[i+1]-axis[i]-.001*math.abs(axis[i+1]+axis[i])
            if gap>score then best, score = i, gap end
        end
        table.insert(axis, best+1, (axis[best]+axis[best+1])*.5)
    end
    for i, x in ipairs(axis) do
        local q = (x+span)/spacing
        if math.abs(q-math.floor(q+.5))<.00001 then
            base[#base+1] = i
            coarse[i] = #base
        end
    end
    return {view = v, grid = {}, faces = {}, todo = {}, next = 1, near = v.range or maxRange,
        size = n, stride = count, axis = axis, base = base, coarse = coarse, spacing = spacing,
        bAdaptive = bAdaptive, kept = 0, detail = 0, checks = 0, extensions = 0, poses = {}}
end

-- 文件内使用。索引和命中缓存只在同一轮采样中有效。
function Sampler.GridKey(scan, i, j) return i+(j-1)*scan.stride end

-- 可移动组件只有变换不变时才可沿用。每次扫描对每个组件只读一次。
function Sampler.ReadPose(scan, c)
    local old = scan.poses[c]
    if old then return old end
    if c.Mobility == 0 then scan.poses[c] = true return true end
    if not c.K2_GetComponentLocation then return false end
    local p, r, t = c:K2_GetComponentLocation(), c:K2_GetComponentRotation(), c:K2_GetComponentScale()
    local v = {p.X, p.Y, p.Z, r.Pitch, r.Yaw, r.Roll, t.X, t.Y, t.Z}
    scan.poses[c] = v
    return v
end

function Sampler.IsPoseUnchanged(scan, h)
    local c = h.component
    if not h.pose or not valid(c) then return false end
    local now = Sampler.ReadPose(scan, c)
    if now == h.pose then return true end
    if now == true or h.pose == true then return false end
    for i = 1, 9 do if now[i] ~= h.pose[i] then return false end end
    return true
end

-- 平面系数与起点和光锥有关。即使复用了原始命中也在本次扫描中重新归组。
function Sampler.AddSample(scan, a, h)
    local v = scan.view
    local x, y, z = h.X-v.X, h.Y-v.Y, h.Z-v.Z
    local n = h.normal
    local nx, ny, nz = n.X, n.Y, n.Z
    local k = nx*x+ny*y+nz*z
    if k >= -.1 then return false end
    local list = scan.faces[h.component]
    if not list then list = {} scan.faces[h.component] = list end
    local p
    for _, other in ipairs(list) do
        local m = other.normal
        if nx*m.X+ny*m.Y+nz*m.Z>.9995 and math.abs(m.X*x+m.Y*y+m.Z*z-other.k)<1 then
            p = other
            break
        end
    end
    if not p then
        p = {normal = n, k = k, component = h.component,
            q = (nx*v.fx+ny*v.fy+nz*v.fz)/k,
            x = v.cone*(nx*v.rx+ny*v.ry)/k,
            y = v.cone*(nx*v.tx+ny*v.ty+nz*v.tz)/k}
        list[#list+1] = p
    end
    local inv = p.q+p.x*a.u+p.y*a.v
    if inv<1/(v.range+.1) or inv >= .125 then return false end
    a.face, a.h, a.d = p, h, 1/inv
    if not p.maxDepth or a.d>p.maxDepth then p.maxDepth = a.d end
    scan.near = math.min(scan.near, a.d)
    return true
end

-- 仅烘焙的组件仍然遮挡射线。独立判断是否补面，保留 Covered 对实际几何覆盖的判断。
function Sampler.SkipRayPatch(scan, c, hit, normal)
    local inst = scan.receivers and scan.receivers[c]
    if inst and inst.model and inst.model.bBakedOnly then return true end
    return Sampler.Covered(scan, c, hit, normal)
end

function Sampler.QueryRay(s, scan, u, w)
    local v = scan.view
    local dx = v.fx+v.cone*(u*v.rx+w*v.tx)
    local dy = v.fy+v.cone*(u*v.ry+w*v.ty)
    local dz = v.fz+v.cone*w*v.tz
    local target = vec(v.X+dx*v.range, v.Y+dy*v.range, v.Z+dz*v.range)
    local boxes = scan.bFilterUnmarked and scan.regions or nil
    return Sampler.Trace(s, scan.origin, target, s.patchHit, scan.ignore, boxes, scan.decisions)
end

function Sampler.Shoot(s, scan, i, j)
    local v = scan.view
    local a = {u = scan.axis[i], v = scan.axis[j], d = v.range}
    scan.grid[Sampler.GridKey(scan, i, j)] = a
    if not Sampler.QueryRay(s, scan, a.u, a.v) then
        a.bMiss = true
        return
    end
    local pt, n = s.patchHit.ImpactPoint, s.patchHit.ImpactNormal
    local x, y, z = pt.X-v.X, pt.Y-v.Y, pt.Z-v.Z
    local nx, ny, nz = n.X, n.Y, n.Z
    local d = v.fx*x+v.fy*y+v.fz*z
    if d <= 8 or nx*x+ny*y+nz*z >= -.1 then return end
    local comp = UGCObjectUtility.GetObjectFromWeakObjectPtr(s.patchHit.Component)
    if not valid(comp) then return end
    a.d = d
    scan.near = math.min(scan.near, d)
    local perf = s.perf
    local start = perf and perf.clock()
    local bCovered,bRelaxed,bEdge = Sampler.SkipRayPatch(scan, comp, pt, n)
    if not bCovered then bCovered = Parts.Cover(s, scan, comp, Sampler) end
    if perf then
        perf.matchMs = perf.matchMs+perf.clock()-start
        if bRelaxed then perf.slackHits = perf.slackHits+1 end
        if bEdge then perf.edgeHits = perf.edgeHits+1 end
        if bCovered then perf.covered = perf.covered+1 else perf.fallback = perf.fallback+1 end
    end
    if bCovered then
        a.bKnown = true
        return
    end
    Sampler.AddSample(scan, a, {X = pt.X, Y = pt.Y, Z = pt.Z, component = comp, normal = {X = nx, Y = ny, Z = nz},
        ox = v.X, oy = v.Y, oz = v.Z, depth = d, pose = Sampler.ReadPose(scan, comp)})
end

-- 用真正发射时的世界命中点作锚，禁止把上轮的近似投影继续当作真实命中。
function Sampler.NearestIndex(scan, u)
    local axis = scan.axis
    local lo, hi = 1, #axis
    while lo<hi do
        local mid = math.floor((lo+hi)*.5)
        if u>(axis[mid]+axis[mid+1])*.5 then lo = mid+1 else hi = mid end
    end
    return lo
end

function Sampler.ConsiderHistory(scan, old, a, choices)
    local h, v = a.h, scan.view
    if not h or a.bEdge then return end
    local dist2 = (h.ox-v.X)^2+(h.oy-v.Y)^2+(h.oz-v.Z)^2
    local tolerance = math.min(36, h.depth*.05, old.near*.06)
    if dist2>tolerance*tolerance then return end
    local x, y, z = h.X-v.X, h.Y-v.Y, h.Z-v.Z
    local depth = v.fx*x+v.fy*y+v.fz*z
    if depth <= 8 or depth>v.range then return end
    local u = (x*v.rx+y*v.ry)/(depth*v.cone)
    local w = (x*v.tx+y*v.ty+z*v.tz)/(depth*v.cone)
    if math.abs(u)>span+.00001 or math.abs(w)>span+.00001 then return end
    local gap = scan.spacing
    local i = scan.base[1+math.floor((u+span)/gap+.5)]
    local j = scan.base[1+math.floor((w+span)/gap+.5)]
    local error2 = (u-scan.axis[i])^2+(w-scan.axis[j])^2
    if error2>(gap*.35)^2 then
        if scan.size == scan.stride then return end
        i, j = Sampler.NearestIndex(scan, u), Sampler.NearestIndex(scan, w)
        error2 = (u-scan.axis[i])^2+(w-scan.axis[j])^2
        -- 细节允许半格偏移；随后还需四个移动格点支持同一平面。
        if (scan.coarse[i] and scan.coarse[j]) or error2>(span/(scan.stride-1))^2 then return end
    end
    local k = Sampler.GridKey(scan, i, j)
    if choices[k] and choices[k].score <= error2 then return end
    if not Sampler.IsPoseUnchanged(scan, h) then return end
    choices[k] = {u = scan.axis[i], v = scan.axis[j], hit = h, score = error2}
end

function Sampler.Reproject(scan, old)
    if not old or old.view.range ~= scan.view.range or old.view.cone ~= scan.view.cone then return end
    if Sampler.Moved(scan.view, old.view, 36, .7) then return end
    local choices = {}
    for _, a in pairs(old.grid) do Sampler.ConsiderHistory(scan, old, a, choices) end
    for k, a in pairs(choices) do
        local h = a.hit
        local bSkip = scan.decisions and scan.decisions[h.component]
        if bSkip == nil and scan.rayRules then
            bSkip = Parts.SkipRay(h.component,scan.rayRules)
            scan.decisions[h.component] = bSkip
        end
        if not bSkip
            and not Sampler.SkipRayPatch(scan, h.component, h, h.normal)
            and Sampler.AddSample(scan, a, h) then
            scan.grid[k] = a
        end
    end
end

function Sampler.CellCorners(scan, i, j, r, b)
    local g = scan.grid
    return g[Sampler.GridKey(scan, i, j)], g[Sampler.GridKey(scan, r, j)], g[Sampler.GridKey(scan, r, b)], g[Sampler.GridKey(scan, i, b)]
end

function Sampler.IsMixedCell(a, b, c, d)
    return a.face ~= b.face or a.face ~= c.face or a.face ~= d.face
end

-- 先排交界、再排普通区域。受精确面覆盖的格子仍跳过，邻居共享的边只入队一次。
function Sampler.Schedule(scan)
    local seen, base, grid = {}, {}, scan.grid
    scan.bAllKnown = true
    for _, j in ipairs(scan.base) do
        for _, i in ipairs(scan.base) do
            local k = Sampler.GridKey(scan, i, j)
            base[k] = true
            if not grid[k].bKnown then scan.bAllKnown = false end
        end
    end
    if scan.bAllKnown then
        -- 旧的普通细点可能来自镜头转动前的邻面，不再参与下轮重投影。
        for k in pairs(grid) do if not base[k] then grid[k] = nil end end
        scan.saved = scan.stride^2-scan.size^2
        scan.bDone = true
        return
    end
    for pass = 1, 2 do
        for y = 1, scan.size-1 do for x = 1, scan.size-1 do
            local i, r = scan.base[x], scan.base[x+1]
            local j, b = scan.base[y], scan.base[y+1]
            local p, q, t, u = Sampler.CellCorners(scan, i, j, r, b)
            local bCovered = p.bKnown and q.bKnown and t.bKnown and u.bKnown
            local bEdge = Sampler.IsMixedCell(p, q, t, u) or p.bKnown or q.bKnown or t.bKnown or u.bKnown
            if not bCovered and ((pass == 1 and bEdge) or (pass == 2 and not bEdge)) then
                for row = j, b do for col = i, r do
                    local k = Sampler.GridKey(scan, col, row)
                    if not base[k] then
                        local a = grid[k]
                        -- 新的轮廓优先于历史细节。旧细点只在四个粗点仍支持同一平面时保留。
                        if a and (bEdge or a.face ~= p.face) then grid[k] = nil end
                        if not seen[k] and not grid[k] then
                            seen[k] = true
                            scan.todo[#scan.todo+1] = k
                        end
                    end
                end end
            end
        end end
    end
    for k in pairs(grid) do if not base[k] then scan.detail = scan.detail+1 end end
    scan.saved = scan.stride^2-scan.size^2-#scan.todo-scan.detail
    scan.bDone = #scan.todo == 0
end

-- 只处理地面到未命中的边。逆深度在光锥截面上是线性的，可直接求远端交点。
function Sampler.LimitPoint(p, a, b, inv)
    local da = p.q+p.x*a.u+p.y*a.v
    local db = p.q+p.x*b.u+p.y*b.v
    if da<inv or db >= inv then return end
    local t = (da-inv)/(da-db)
    return a.u+t*(b.u-a.u), a.v+t*(b.v-a.v)
end

function Sampler.Boundary(a, b)
    if not b.bMiss or not a.face then return end
    local p = a.face
    if not p.limit then return end
    local u, w = Sampler.LimitPoint(p, a, b, p.limit)
    if u and u >= p.minU-.00001 and u <= p.maxU+.00001 then return {u = u, v = w} end
end

-- 在同一采样行找到相邻的地面命中，沿其上方未命中的区间验证最宽一段。
-- 至多三根验证射线。遇到台阶、墙、其他组件、悬崖或遮挡就保留普通边界。
function Sampler.ValidateFloor(s, scan)
    local v = scan.view
    local far = v.range-2
    if far <= 8 then return end
    local inv = 1/far
    local first, last, left, right, best, face
    for row = 2, scan.size do
        local p, lo, vl
        for col = 1, scan.size do
            local i = scan.base[col]
            local a = scan.grid[Sampler.GridKey(scan, i, scan.base[row])]
            local b = scan.grid[Sampler.GridKey(scan, i, scan.base[row-1])]
            local u, w
            if a.face and a.face.normal.Z >= .8 and b.bMiss then
                u, w = Sampler.LimitPoint(a.face, a, b, inv)
            end
            if not u then p = nil
            elseif p ~= a.face then p, lo, vl = a.face, u, w
            elseif not best or u-lo>best then
                best, first, last, left, right, face = u-lo, lo, u, vl, w, p
            end
        end
    end
    if not face then return end
    for i = 0, 2 do
        local t = i*.5
        local u, w = first+(last-first)*t, left+(right-left)*t
        scan.checks = scan.checks+1
        if not Sampler.QueryRay(s, scan, u, w) then return end
        local h = s.patchHit
        if UGCObjectUtility.GetObjectFromWeakObjectPtr(h.Component) ~= face.component then return end
        local pt, n = h.ImpactPoint, h.ImpactNormal
        local d = (pt.X-v.X)*v.fx+(pt.Y-v.Y)*v.fy+(pt.Z-v.Z)*v.fz
        if math.abs(d-far)>1.5 or Sampler.Dot(n, face.normal)<.9995
            or Sampler.SkipRayPatch(scan, face.component, pt, n) then return end
    end
    face.limit, face.minU, face.maxU = inv, first, last
    scan.extensions = 1
end

-- 只在两个相邻样本确实跨过两平面交线时使用解析交点。
-- 断层处让前后面各自贴到边缘，孤立前景最多外延到相邻采样间距的 1/4。
function Sampler.Border(a, b)
    local far = Sampler.Boundary(a, b) or Sampler.Boundary(b, a)
    if far then return far end
    local p, q = a.face, b.face
    local t = .5
    if p and q then
        local x, y, k = p.x-q.x, p.y-q.y, p.q-q.q
        local da, db = x*a.u+y*a.v+k, x*b.u+y*b.v+k
        if da >= 0 and db <= 0 and da-db>1e-8 then
            t = da/(da-db)
        elseif a.d<b.d*.95 and not a.bLinked then t = .25
        elseif b.d<a.d*.95 and not b.bLinked then t = .75 end
    elseif p and not a.bLinked then t = .25
    elseif q and not b.bLinked then t = .75 end
    return {u = a.u+t*(b.u-a.u), v = a.v+t*(b.v-a.v)}
end

-- 普通面在斜视角可能只有一个外推角越过照射距离。逆深度在采样平面上是线性的，
-- 求交后只切掉越界部分，不因一个角无效丢弃整片。正常格子不进入这条路径。
function Sampler.ClipDepth(poly, face, limit, sign)
    local out = {}
    local a = poly[#poly]
    local da = sign*(face.q+face.x*a.u+face.y*a.v-limit)
    for _, b in ipairs(poly) do
        local db = sign*(face.q+face.x*b.u+face.y*b.v-limit)
        if da*db<0 then
            local t = da/(da-db)
            out[#out+1] = {u = a.u+t*(b.u-a.u), v = a.v+t*(b.v-a.v)}
        end
        if db>=0 then out[#out+1] = b end
        a, da = b, db
    end
    return out
end

-- 孤立点没有邻点证明平面能延伸到分割线。约束每个拐点（含三面交界的中心点），
-- 最远只到小格间距的 1/8，沿真实平面最多延伸 5 cm。已连成片的地面沿用原交线。
function Sampler.TrimIsolated(v, a, b, gap)
    local du,dw = b.u-a.u,b.v-a.v
    local r2 = du*du+dw*dw
    if r2<1e-12 then return b end
    local t = r2>gap*gap and gap/math.sqrt(r2) or 1
    -- 相机空间的点为 (1, cone*u, cone*v)/逆深度，沿参数 t 求与半径球的交点。
    local face,depth = a.face,a.d
    local delta = face.x*du+face.y*dw
    local z = depth*delta
    local x,y = v.cone*(du-z*a.u),v.cone*(dw-z*a.v)
    local limit = math.sqrt(x*x+y*y+z*z)-5*delta
    if t*limit*depth>5 then t = 5/(limit*depth) end
    if t==1 then return b end
    return {u=a.u+du*t,v=a.v+dw*t}
end

-- 生成世界空间的小片。分界线两侧用不同深度，避免跨越空隙拉出长三角。
function Sampler.BeginBuild(scan)
    local g, v = scan.grid, scan.view
    if scan.bAllKnown then
        -- 奇数网格取中心射线，偶数网格取最靠近中心的四点中最近的命中。
        local lo, hi = math.floor((scan.size+1)*.5), math.floor(scan.size*.5)+1
        local depth = v.range or maxRange
        for y = lo, hi do for x = lo, hi do
            local d = g[Sampler.GridKey(scan, scan.base[x], scan.base[y])].d
            if d<depth then depth = d end
        end end
        -- 尚在分批读取箱子时，后续会追加精确面，已发布的数组必须保持不变。
        local points, indices = scan.panelPoints, scan.panelIds
        if scan.bPending then
            points, indices = {}, {}
            for i, p in ipairs(scan.panelPoints) do points[i] = p end
            for i, id in ipairs(scan.panelIds) do indices[i] = id end
        end
        return function()
            return {view = v, points = points, indices = indices, near = scan.near, depth = depth}
        end
    end
    local maxRange, cone = v.range or maxRange, v.cone or cone
    local points, indices = {}, {}
    for i, p in ipairs(scan.panelPoints) do points[i] = p end
    for i, id in ipairs(scan.panelIds) do indices[i] = id end
    local function put(a, p)
        if a.cached == p and a.id then return a.id end
        local inv = p.q+p.x*a.u+p.y*a.v
        if inv<1/(maxRange+.1) or inv>.1250001 then return end
        local d = 1/inv
        local i = #points+1
        points[i] = {X = v.X+(v.fx+cone*(v.rx*a.u+v.tx*a.v))*d,
                   Y = v.Y+(v.fy+cone*(v.ry*a.u+v.ty*a.v))*d,
                   Z = v.Z+(v.fz+cone*v.tz*a.v)*d, n = p.normal}
        a.cached, a.id = p, i
        return i
    end
    local gap = scan.spacing
    local function piece(a, b, c, d)
        local p = a.face
        if not p then return end
        if not a.bLinked and a.h then
            b = Sampler.TrimIsolated(v,a,b,gap)
            c = Sampler.TrimIsolated(v,a,c,gap)
            if d then d = Sampler.TrimIsolated(v,a,d,gap) end
        end
        local ia, ib, ic = put(a, p), put(b, p), put(c, p)
        local id = d and put(d, p)
        local regions = Regions.ForComponent(scan, p.component, true)
        if not ia or not ib or not ic or (d and not id) then
            -- 没有证据表明斜面延伸到远平面时，最多保留到本面实际命中过的最深处。
            -- 地面延伸仍由 ValidateFloor 单独决定，不能跨过悬崖或台阶。
            local far = math.min(maxRange, p.maxDepth or a.d)
            local part = Sampler.ClipDepth({a, b, c, d}, p, 1/far, 1)
            if #part<3 then return end
            part = Sampler.ClipDepth(part, p, .125, -1)
            if #part<3 then return end
            local poly = {}
            for i, sample in ipairs(part) do
                local index = put(sample, p)
                if not index then return end
                poly[i] = points[index]
            end
            local pieces = regions and Regions.Outside(poly, regions)
            if pieces then
                for _, clipped in ipairs(pieces) do Sampler.AppendPanel(points, indices, clipped) end
            else
                Sampler.AppendPanel(points, indices, poly)
            end
            return
        end
        if regions then
            local parts = Regions.Outside({points[ia], points[ib], points[ic], points[id]}, regions)
            if parts then
                for _, part in ipairs(parts) do Sampler.AppendPanel(points, indices, part) end
                return
            end
        end
        local size = #indices
        indices[size+1], indices[size+2], indices[size+3] = ia, ib, ic
        if id then indices[size+4], indices[size+5], indices[size+6] = ia, ic, id end
    end
    local function split(a, b, c)
        local ab, ac = Sampler.Border(a, b), Sampler.Border(a, c)
        if b.face == c.face then
            piece(a, ab, ac)
            piece(b, c, ac, ab)
        else
            local bc = Sampler.Border(b, c)
            local mid = {u = (ab.u+ac.u+bc.u)/3, v = (ab.v+ac.v+bc.v)/3}
            piece(b, bc, mid, ab)
            piece(c, ac, mid, bc)
            piece(a, ab, mid, ac)
        end
    end
    local function tri(a, b, c)
        if a.face == b.face then
            if b.face == c.face then piece(a, b, c) else split(c, a, b) end
        elseif a.face == c.face then split(b, c, a)
        else split(a, b, c) end
    end
    local function cell(i, j, r, bottom)
        local a, b, c, d = Sampler.CellCorners(scan, i, j, r, bottom)
        gap = math.min(b.u-a.u,d.v-a.v)*.125
        if not Sampler.IsMixedCell(a, b, c, d) then piece(a, b, c, d)
        elseif b.face == d.face and a.face ~= c.face then tri(a, b, d) tri(b, c, d)
        else tri(a, b, c) tri(a, c, d) end
    end
    -- 缓存只在构建这一版网格时有效。上一版正在显示，补采不会改写它。
    for _, a in pairs(g) do a.id, a.cached, a.bLinked, a.bEdge = nil, nil, nil, nil end
    local function link(a, b)
        if a.face and a.face == b.face then
            a.bLinked, b.bLinked = true, true
        elseif a.face ~= b.face then
            a.bEdge, b.bEdge = true, true
        end
    end
    local base = scan.base
    local nearestDepth, dist = scan.near, math.huge
    for j = 1, scan.stride do
        local previous
        for i = 1, scan.stride do
            local a = g[Sampler.GridKey(scan, i, j)]
            if a then
                local r = a.u*a.u+a.v*a.v
                if r<dist-.00001 then dist, nearestDepth = r, a.d
                elseif r <= dist+.00001 and a.d<nearestDepth then nearestDepth = a.d end
                if previous then link(previous, a) end
                previous = a
                for b = j-1, 1, -1 do
                    local other = g[Sampler.GridKey(scan, i, b)]
                    if other then link(other, a) break end
                end
            end
        end
    end
    -- 仅四角齐备的细格才参与构建。部分补采结果保留在缓存，不产生半张网格。
    local function block(i, j, r, b)
        local a, t, c, d = Sampler.CellCorners(scan, i, j, r, b)
        if a.bKnown and t.bKnown and c.bKnown and d.bKnown then return end
        if r-i == 1 and b-j == 1 then cell(i, j, r, b) return end
        for y = j, b do for x = i, r do
            if not g[Sampler.GridKey(scan, x, y)] then cell(i, j, r, b) return end
        end end
        for y = j, b-1 do for x = i, r-1 do cell(x, y, x+1, y+1) end end
    end
    local row = 1
    return function()
        local last = scan.bSettled and row or scan.size-1
        for y = row, last do for x = 1, scan.size-1 do
            block(base[x], base[y], base[x+1], base[y+1])
        end end
        row = last+1
        if row<scan.size then return end
        return {view = v, points = points, indices = indices, near = scan.near, depth = nearestDepth}
    end
end

-- 文件内使用。每次只重投影世界空间几何；深度下限、UV 范围与防穿插偏移不变。
Sampler.ProjectMesh = Projection.ProjectMesh

function Sampler.NeedsScan(v, field, bStill)
    if not field then return true end
    -- 移动中继续复用。停稳后若已越过裁剪余量，即使补采已完成也重新对齐一次。
    local angle = bStill and math.min(.056, v.cone*.08) or .056
    local shift = math.min(14, field.near*math.min(.036, angle))
    return Sampler.Moved(v, field.view, math.max(bStill and .6 or 1, shift), angle)
end

function Sampler.Seed(s, v, eye)
    local c = s.control
    local scan = Sampler.NewScan(v, c.gridSize, c.bAdaptive, c.stillGridSize)
    scan.origin = vec(eye.X, eye.Y, eye.Z)
    scan.bFilterUnmarked = c.bFilterUnmarked == true
    scan.bSurfaceSlack = c.bSurfaceSlack == true
    scan.rayRules = s.scene and s.scene.rayRules
    if scan.rayRules then scan.decisions = {} end
    scan.receivers = s.surfaceCache and s.surfaceCache.receivers
    Sampler.PanelGeometry(s, scan)
    Parts.EmitTemplates(s, scan, Sampler)
    local perf = s.perf
    local start = perf and perf.clock()
    Sampler.Reproject(scan, s.history)
    if perf then perf.reuseDt = perf.clock()-start start = perf.clock() end
    for _, j in ipairs(scan.base) do for _, i in ipairs(scan.base) do
        if scan.grid[Sampler.GridKey(scan, i, j)] then scan.kept = scan.kept+1
        else Sampler.Shoot(s, scan, i, j) end
    end end
    if perf then perf.rayDt = perf.clock()-start start = perf.clock() end
    Sampler.Schedule(scan)
    if perf then start = perf.clock() end
    if not scan.bAllKnown then Sampler.ValidateFloor(s, scan) end
    if perf then perf.limitDt = perf.clock()-start end
    return scan
end

function Sampler.Refine(s, scan)
    local count = 0
    local limit = s.control.refineLimit
    local clock = s.clock
    if scan.bDone then return 0 end
    if scan.rayRules then scan.decisions = {} end
    local start = s.perf and s.perf.clock() or (clock and clock())
    while count<limit and scan.next <= #scan.todo do
        local k = scan.todo[scan.next]-1
        Sampler.Shoot(s, scan, k%scan.stride+1, math.floor(k/scan.stride)+1)
        count = count+1
        scan.next = scan.next+1
        if clock and clock()-start >= s.control.refineMs then break end
    end
    if s.perf then s.perf.rayDt = s.perf.clock()-start end
    scan.bDone = scan.next>#scan.todo
    if scan.bDone then scan.bSettled = true end
    return count
end

-- 小幅移动先沿用世界空间网格。视差超过阈值才重新采样，停稳后再填充空位。
function Sampler.Project(s, eye, rot, forward, dt)
    local c = s.control
    s.elapsed = s.elapsed+dt
    -- 范围变化时即使镜头静止也重建采样。先按旧参数结算，防止两次调参的计时混在一起。
    if s.gridSize ~= c.gridSize or s.stillGridSize ~= c.stillGridSize or s.bAdaptive ~= c.bAdaptive
        or s.bSampleSlack ~= c.bSurfaceSlack or s.sampleRange ~= c.range or s.sampleCone ~= c.cone then
        Perf.Flush(s)
        s.gridSize, s.stillGridSize, s.bAdaptive = c.gridSize, c.stillGridSize, c.bAdaptive
        s.bSampleSlack = c.bSurfaceSlack
        s.sampleRange, s.sampleCone, s.depth = c.range, c.cone, nil
        s.lastView, s.refinement, s.field, s.history, s.motionView = nil, nil, nil, nil, nil
    end
    if s.lastView and s.elapsed<c.rate then return end
    local v = Sampler.View(eye, rot, forward)
    v.cone, v.range = c.cone, c.range
    if Sampler.Moved(v, s.motionView, .6, .003) then
        s.motionView, s.stillTime = v, 0
    else
        s.stillTime = s.stillTime+s.elapsed
    end
    local bStill = s.stillTime >= .15
    local bChange = s.bReproject or Sampler.Moved(v, s.lastView, .25, .0008)
    local scan = s.refinement
    local bSeed = Sampler.NeedsScan(v, s.history, bStill)
    if bStill and scan and not scan.bSettled and not scan.bDone
        and Sampler.Moved(v, scan.view, 1, .009) then bSeed = true end
    if s.bTemplatesChanged or (s.history and s.history.parts and Parts.HasChanged(s.history, Sampler)) then
        s.bTemplatesChanged = false
        s.history = nil
        bSeed = true
    end
    local warm = s.surfaceCache and s.surfaceCache.warm
    local bWarm = warm and warm.index<=#warm.front+#warm.near
    if not bWarm and not bSeed and not bChange and not (scan and (scan.bPending or bStill or scan.build)) then
        s.elapsed = 0
        return
    end
    s.elapsed = 0
    local perf = s.perf
    if perf then Perf.Begin(perf) end
    s.scanStats = nil
    s.regionExtra = 0
    -- 沿用上一轮显示的网格。光锥内所有缺失分组到齐才主动重扫一次，近邻预热不刷屏。
    if bWarm and Regions.StepWarmup(s.surfaceCache,s.clock,perf) then bSeed = true end
    local bPublish = false
    if bSeed then
        scan = Sampler.Seed(s, v, eye)
        s.refinement, s.history = scan, scan
        bPublish = true
        if perf then
            s.scanStats = {bSeed = true, cast = scan.size^2-scan.kept, extra = 0, saved = scan.saved,
                bAllKnown = scan.bAllKnown, kept = scan.kept, detail = scan.detail, checks = scan.checks, extensions = scan.extensions}
        end
    elseif scan and not scan.build then
        if scan.bPending then
            Sampler.EmitBoxes(s, scan)
            bPublish = true
        end
        if bStill and not scan.bDone then
            local count = Sampler.Refine(s, scan)
            if perf then s.scanStats = {cast = 0, extra = count} end
            bPublish = bPublish or scan.bDone
        end
    end
    if perf then
        if s.scanStats then perf.scanDt = perf.clock()-perf.start
        else perf.scanDt = perf.warmDt end
    end
    local assembly = perf and (bPublish or (scan and scan.build)) and perf.clock()
    if bPublish then scan.build = Sampler.BeginBuild(scan) end
    bPublish = false
    if scan and scan.build then
        local field = scan.build()
        if perf then perf.assembleMs = perf.assembleMs+perf.clock()-assembly end
        if field then
            scan.build = nil
            if scan.bDone and not scan.bPending then s.refinement = nil end
            local before = #field.indices/3
            local edge = perf and perf.clock()
            Projection.PrepareEdge(field)
            if perf then
                perf.edgeMs = perf.edgeMs+perf.clock()-edge
                perf.rebuilt = perf.rebuilt+1
                perf.bakedTri = perf.bakedTri+scan.bakedTriangles
                perf.otherTri = perf.otherTri+#scan.panelIds/3-scan.bakedTriangles
                perf.rayTri = perf.rayTri+before-#scan.panelIds/3
                perf.edgeDelta = perf.edgeDelta+#field.indices/3-before
            end
            s.field = field
            s.depth = field.depth
            bPublish = true
        end
    end
    if not bPublish and not bChange then
        if perf then
            if bWarm and not s.scanStats and not assembly then perf.warmOnly = perf.warmOnly+1 end
            Perf.Finish(s, nil, false)
        end
        return
    end
    local projection = perf and perf.clock()
    local vs, ix, uv, ns, sections, single = Sampler.ProjectMesh(s, v, s.field, perf)
    local built = perf and perf.clock()
    if perf then
        if not bPublish then perf.reproject = perf.reproject+1 end
        perf.vertexMs = perf.vertexMs+perf.verticesDone-projection
        perf.indexMs = perf.indexMs+built-perf.verticesDone
    end
    local c = s.rig.LabDisk
    s.lastView, s.bReproject = v, false
    if sections or #ix>0 then Sampler.Locate(c, eye, Rotator.New(0, 0, 0)) end
    local active = s.activeBands or {}
    s.activeBands = active
    local total = 0
    for i = 1, 3 do
        if sections then
            local part = sections[i]
            total = total+Sampler.UploadSection(c, active, i, part.vs, part.ix, part.uv, part.ns)
        elseif i == (single or 1) then
            total = total+Sampler.UploadSection(c, active, i, vs, ix, uv, ns)
        elseif active[i] then
            Sampler.UploadSection(c, active, i, nil, nil, nil, nil)
        end
    end
    s.patchTriangles = math.floor(total/6)
    Sampler.Enabled(c, total>0)
    if perf then Perf.Finish(s, built, true) end
end

return Sampler
