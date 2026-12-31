-- 按射线发现局部模型。一个 Actor 的多个可动部件共享命中入口，几何与变换各自缓存。
-- 只投影已描述的有限板面，包围盒负责裁边，不把镂空的模型包成实心体。
local Parts = {}
local G = UGCGameSystem
local Objects = UGCObjectUtility
local Regions = G.UGCRequire('Script.Common.Flashlight.SurfaceRegions')
local Geometry = G.UGCRequire('Script.Common.Flashlight.SurfaceGeometry')
local valid = Regions.IsValid

-- 供物体筛选和移动盒体共用。只接受完整名称或引擎追加的数字后缀。
function Parts.MatchesInstance(names, instance)
    if not names or not instance then return false end
    if names[instance] then return true end
    local base = instance:match("^(.-)_%d+$")
    return base and names[base] or false
end

-- 文件内使用。矩形由有符号法线轴、平面坐标和另外两轴的区间表示。
-- 只在实例首次命中、变换或模型变化时生成世界坐标。每个模型保留自己的局部边界。
function Parts.Build(c, model, sampler)
    local frame = Regions.Frame(c)
    if not frame then return end
    local bounds = c.StaticMesh:GetBoundingBox()
    local a, b = bounds.Min, bounds.Max
    local lo, hi = {a.X,a.Y,a.Z}, {b.X,b.Y,b.Z}
    local list, normals = {}, {}
    for _, rect in ipairs(model.faces) do
        local sign = rect[1]
        local axis = math.abs(sign)
        local u, v = axis == 1 and 2 or 1, axis == 3 and 2 or 3
        local plane = rect[2]
        local left, right = math.max(lo[u], rect[3]), math.min(hi[u], rect[4])
        local bottom, top = math.max(lo[v], rect[5]), math.min(hi[v], rect[6])
        if left < right and bottom < top and plane >= lo[axis]-.01 and plane <= hi[axis]+.01 then
            local n = normals[sign]
            if not n then
                local dir = frame[axis]
                local scale = (sign > 0 and 1 or -1) / math.sqrt(sampler.Dot(dir, dir))
                n = {X=dir.X*scale, Y=dir.Y*scale, Z=dir.Z*scale}
                normals[sign] = n
            end
            local function corner(x, y)
                if axis == 1 then return Geometry.ToWorld(frame, plane, x, y) end
                if axis == 2 then return Geometry.ToWorld(frame, x, plane, y) end
                return Geometry.ToWorld(frame, x, y, plane)
            end
            sampler.Quad(list, corner(left,bottom), corner(right,bottom), corner(right,top), corner(left,top), n)
        end
    end
    if #list > 0 then return list end
end

-- 文件内使用。标签和显隐状态仍由原组件管理。
function Parts.IsShown(c)
    local actor = c:GetOwner()
    return valid(actor) and actor.bHidden ~= true and actor.bHidden ~= 1
        and c.bVisible and c.bVisible ~= 0 and c.bHiddenInGame ~= true and c.bHiddenInGame ~= 1
end

-- 辅助碰撞只影响手电采样。显式登记的可动实体仍由代理盒遮挡。
function Parts.SkipRay(c, rules)
    local name = Objects.GetObjectName(c)
    if rules.ignored and rules.ignored[name] then return true end
    if rules.proxies and rules.proxies[name] then return false end
    if c.bVisible == false or c.bVisible == 0 or c.bHiddenInGame == true or c.bHiddenInGame == 1 then return true end
    local owner = c:GetOwner()
    if not valid(owner) then return true end
    if owner.bHidden == true or owner.bHidden == 1 then return true end
    local list = rules.byInstance and rules.byInstance[name]
    return list and Parts.MatchesInstance(list, Objects.GetObjectName(owner)) or false
end

-- 视角静止时仅检查上一次实际命中的组合，不扫描关卡。模型移动后不能沿用旧的遮挡采样。
function Parts.HasChanged(scan, sampler)
    local current = {poses = {}}
    for c, item in pairs(scan.parts) do
        if not valid(c) or c.StaticMesh ~= item.mesh or Parts.IsShown(c) ~= item.bShown
            or not sampler.IsPoseUnchanged(current, item) then return true end
        if item.half then
            local e = item.component.BoxExtent
            if e.X ~= item.half.X or e.Y ~= item.half.Y or e.Z ~= item.half.Z then return true end
        end
    end
    return false
end

-- 文件内使用。名称只作首轮粗筛，真正接入要匹配完整模型路径。
function Parts.Resolve(actor, models)
    local group = {}
    local cls = Objects.FindClass("StaticMeshComponent")
    if not valid(cls) then return group end
    local components = UGCActorComponentUtility.GetComponentsByClass(actor, cls)
    for _, c in ipairs(components or {}) do
        local model = valid(c) and models[Objects.GetObjectName(c)]
        if model and valid(c.StaticMesh) and Objects.GetObjectPathName(c.StaticMesh) == G.GetUGCResourcesFullPath(model.path)
            and not c:ComponentHasTag("FlashlightIgnore") and not c:ComponentHasTag("FlashlightEmissive") then
            group[c] = model
        end
    end
    return group
end

-- 命中任一部件即可提交整组。共面部件直接用同一光锥投影，取消射线之间的人为分割线；
-- 两个有限面的间隙不补三角，部件分离后也不跨空连接。其余物体沿用原射线逻辑。
function Parts.Cover(s, scan, component, sampler)
    local models = s.scene and s.scene.partModels
    if not models or not component.GetOwner then return false end
    local parts = scan.parts
    if parts and parts[component] then return parts[component].bCovered end
    if not scan.partChecks then scan.partChecks = {} end
    if scan.partChecks[component] then return false end
    scan.partChecks[component] = true
    if not models[Objects.GetObjectName(component)] then return false end
    local actor = component:GetOwner()
    if not valid(actor) then return false end
    local previous = s.history and s.history ~= scan and s.history.parts
    local old = previous and previous[component]
    local group = old and old.group
    if group then
        for c in pairs(group) do
            if not valid(c) or not previous[c] or c.StaticMesh ~= previous[c].mesh then
                group = nil
                break
            end
        end
    end
    group = group or Parts.Resolve(actor, models)
    if not group[component] then return false end
    parts = parts or {}
    scan.parts = parts
    for c, model in pairs(group) do
        if valid(c) and not parts[c] then
            local last = previous and previous[c]
            local item = {component=c, mesh=c.StaticMesh, group=group, bShown=Parts.IsShown(c), pose=sampler.ReadPose(scan,c)}
            parts[c] = item
            if item.bShown then
                if last and last.mesh == item.mesh and last.panels and sampler.IsPoseUnchanged(scan, last) then
                    item.panels = last.panels
                else
                    item.panels = Parts.Build(c, model, sampler)
                end
                if item.panels then
                    for _, panel in ipairs(item.panels) do sampler.EmitPanel(scan, panel, true) end
                    item.bCovered = true
                end
            end
        end
    end
    return parts[component] and parts[component].bCovered
end

-- 额外模板按蓝图类、组件名与完整模型路径绑定，不能用通用立方体的资源名直接接管。
function Parts.TemplateClasses(models, boardClass, movingBoxes)
    local classes = {}
    for path, model in pairs(models or {}) do
        for _, spec in ipairs(model.Templates or {}) do
            local desc = classes[spec.actor]
            if not desc then
                desc = {class=UE.LoadClass(G.GetUGCResourcesFullPath(spec.actor)), entries={}, bWindow=spec.actor==boardClass}
                classes[spec.actor] = desc
            end
            local entries = desc.entries[spec.component] or {}
            local radius = 0
            for _, face in ipairs(spec.faces) do
                local u = math.max(math.abs(face[3]), math.abs(face[4]))
                local v = math.max(math.abs(face[5]), math.abs(face[6]))
                radius = math.max(radius, face[2]^2+u*u+v*v)
            end
            entries[path] = {path=path, faces=spec.faces, radius=math.sqrt(radius)}
            desc.entries[spec.component] = entries
        end
    end
    for _, spec in ipairs(movingBoxes or {}) do
        local desc = classes[spec.actor]
        if not desc then
            desc = {class=UE.LoadClass(G.GetUGCResourcesFullPath(spec.actor)), entries={}}
            classes[spec.actor] = desc
        end
        local entries = desc.entries[spec.component] or {}
        entries[spec.path] = spec
        desc.entries[spec.component] = entries
    end
    if next(classes) then return classes end
end

-- 文件内使用。木板沿用业务提供的实例清单，其他类只枚举表里配置的类型。
function Parts.TrackActor(desc, a, pos, range, items)
    if not valid(a) or not Objects.IsA(a,desc.class) then return end
    for name, variants in pairs(desc.entries) do
        local c = a[name]
        if valid(c) and valid(c.StaticMesh) and Parts.IsShown(c)
            and not c:ComponentHasTag("FlashlightIgnore") and not c:ComponentHasTag("FlashlightEmissive") then
            local spec = variants[Objects.GetObjectPathName(c.StaticMesh)]
            if spec and spec.instances then
                -- 关卡实例名在 PIE 可能多一段数字后缀。仍须同时匹配蓝图、可见组件及模型。
                local instance = Objects.GetObjectName(a)
                if not Parts.MatchesInstance(spec.instances, instance) then spec = nil end
            end
            local proxy = spec and spec.collision and a[spec.collision]
            if spec and spec.collision and (not valid(proxy) or proxy:ComponentHasTag("FlashlightIgnore")
                or proxy:ComponentHasTag("FlashlightEmissive")) then spec = nil end
            if spec then
                local shape = proxy or c
                local location = shape:K2_GetComponentLocation()
                local dx,dy,dz = location.X-pos.X,location.Y-pos.Y,location.Z-pos.Z
                local scale = shape:K2_GetComponentScale()
                local radius = spec.radius
                if proxy then
                    local extent = proxy.BoxExtent
                    radius = math.sqrt(extent.X^2+extent.Y^2+extent.Z^2)
                end
                local extent = radius*math.max(math.abs(scale.X),math.abs(scale.Y),math.abs(scale.Z))
                if dx*dx+dy*dy+dz*dz <= (range+extent)^2 then items[c] = spec end
            end
        end
    end
end

-- 文件内使用。沿用低频对象同步，在静止镜头下增删模板也需要更新显示。
function Parts.SyncTemplates(s, pos)
    if not s.templateClasses then return end
    local items, previous = {}, s.templateItems or {}
    for _, desc in pairs(s.templateClasses) do
        if valid(desc.class) then
            if desc.bWindow then
                for a, entry in pairs(s.boards) do
                    if entry.bPresent then Parts.TrackActor(desc, a, pos, s.control.range, items) end
                end
            else
                for _, a in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(s.pawn, desc.class) or {}) do
                    Parts.TrackActor(desc, a, pos, s.control.range, items)
                end
            end
        end
    end
    for c, spec in pairs(items) do
        if previous[c] ~= spec then s.bTemplatesChanged = true end
    end
    for c in pairs(previous) do
        if not items[c] then s.bTemplatesChanged = true end
    end
    s.templateItems = items
end

-- 动态面只保留局部模板。按实际组件变换还原，沿用主光斑的裁剪、衰减和材质。
function Parts.EmitTemplates(s, scan, sampler)
    if not s.templateItems or not next(s.templateItems) then return end
    local last = s.history and s.history.parts
    local parts = scan.parts or {}
    scan.parts = parts
    for c, spec in pairs(s.templateItems) do
        local owner = spec.collision and valid(c) and c:GetOwner()
        local shape = spec.collision and valid(owner) and owner[spec.collision] or nil
        if not spec.collision then shape = c end
        if valid(shape) and valid(c) and valid(c.StaticMesh) and Parts.IsShown(c)
            and Objects.GetObjectPathName(c.StaticMesh)==spec.path then
            local item = {component=shape, mesh=c.StaticMesh, pose=sampler.ReadPose(scan,shape), bShown=true}
            parts[c] = item
            local prev = last and last[c]
            local bReuse = prev and prev.component==shape and prev.mesh==item.mesh and prev.panels
                and sampler.IsPoseUnchanged(scan,prev)
            if spec.collision then
                local e = shape.BoxExtent
                local old = bReuse and prev.half
                if old and old.X==e.X and old.Y==e.Y and old.Z==e.Z then
                    item.half, item.panels = old, prev.panels
                elseif e.X>0 and e.Y>0 and e.Z>0 then
                    local frame = Regions.Frame(shape)
                    if frame then
                        item.half = {X=e.X,Y=e.Y,Z=e.Z}
                        item.panels = sampler.SolidPanels({X=frame.X,Y=frame.Y,Z=frame.Z,solidFrame=frame,
                            lo={X=-e.X,Y=-e.Y,Z=-e.Z},hi=item.half})
                    end
                end
            elseif bReuse then
                item.panels = prev.panels
            else
                item.panels = Parts.Build(c,spec,sampler)
            end
            if item.panels then
                local bVisible
                for _, p in ipairs(item.panels) do
                    if sampler.ConeTest(scan.view,p) then bVisible=true break end
                end
                if bVisible then
                    local pos = shape:K2_GetComponentLocation()
                    local h = s.patchHit
                    local bBlocked = sampler.Trace(s,scan.origin,pos,h)
                    local hit = bBlocked and Objects.GetObjectFromWeakObjectPtr(h.Component)
                    if not bBlocked or hit==shape or hit==c or sampler.Distance(h.ImpactPoint,pos)<1 then
                        for _, p in ipairs(item.panels) do sampler.EmitPanel(scan,p,true) end
                        item.bCovered = true
                        if spec.collision then
                            scan.coveredBoxes = scan.coveredBoxes or {}
                            scan.coveredBoxes[shape] = true
                        end
                    end
                end
            end
        end
    end
end

return Parts
