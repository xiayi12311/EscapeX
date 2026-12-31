-- 本地手电会话。脱离实验面板也能独立运行 D+、光束、遮罩和窗口木板表现。
local Runtime = {}
local Parts = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceParts')
local Sampler = UGCGameSystem.UGCRequire('Script.Gameplay.Flashlight.SurfaceSampler')
local Perf = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Performance')
local Regions = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceRegions')
local Controller = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Controller')
local Aim = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Aim')
local Beam = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Beam')
local Mask = UGCGameSystem.UGCRequire('Script.Common.Flashlight.ScreenMask')
local Bands = UGCGameSystem.UGCRequire('Script.Common.Flashlight.DistanceBands')
local Fog = UGCGameSystem.UGCRequire('Script.Common.Flashlight.TestFog')
local G = UGCGameSystem
local vec = Vector.New
local valid = Regions.IsValid
local translucent = "/Game/UGC/Materials/MasterMaterialInst/UGCBaseMaterials/MC_UGC_Simple_Translucent"
local wallGlow = "/Game/UGC/Materials/MasterMaterialInst/UGCBaseMaterials/MC_UGC_Emissive"
function Runtime.LoadAsset(path)
    local objectPath = path .. "." .. path:match("[^/]+$")
    if path:sub(1, 1) ~= "/" then objectPath = G.GetUGCResourcesFullPath(objectPath) end
    return UGCObjectUtility.LoadObject(objectPath)
end

function Runtime.Difference(a, b)
    return vec(a.X-b.X, a.Y-b.Y, a.Z-b.Z)
end

function Runtime.Log(event, info)
    if not G.IsDebug() and event ~= "failed" then return end
    ugcprint("[OLA] type=event module=EscapeLight side=client event="..event.." "..info)
end

function Runtime.Mid(pawn, path)
    local m = Runtime.LoadAsset(path)
    if valid(m) then return KismetMaterialLibrary.CreateDynamicMaterialInstance(pawn, m) end
end

function Runtime.SoftMaterial(pawn, texName)
    local m = Runtime.Mid(pawn, translucent)
    local tex = Runtime.LoadAsset("Asset/Flashlight/T_Lab"..texName)
    if not valid(tex) or not valid(m) then return end
    m:SetTextureParameterValue("Albedo", tex)
    m:SetTextureParameterValue("EmissiveMap", tex)
    m:SetScalarParameterValue("EmMapAlphaAsEmIntensity", 1)
    return m
end

function Runtime.Tint(m, gain, opacity)
    if not valid(m) then return end
    m:SetVectorParameterValue("EmissiveTint", {R = gain, G = gain*.93, B = gain*.76, A = 1})
    m:SetScalarParameterValue("Opacity", math.min(1, opacity))
end

function Runtime.ObjectName(o)
    return valid(o) and UGCObjectUtility.GetObjectName(o) or "-"
end

-- 接收物按本地会话分批准备。中途切到聚光灯或关灯时暂停，切回继续。
local receiverBudgetMs = 1.25
local receiverBatchSize = 32

function Runtime.RegisterReceiver(job, actor)
    if not valid(actor) or actor.bHidden == true or actor.bHidden == 1 then return end
    local excluded = job.ignoredClasses and job.ignoredClasses["/Script/Engine.StaticMeshActor"]
    if excluded == true or (excluded and Parts.MatchesInstance(excluded, UGCObjectUtility.GetObjectName(actor))) then
        job.ignoredStaticActors[#job.ignoredStaticActors+1] = actor
        return
    end
    local root = UGCActorComponentUtility.GetRootComponent(actor)
    if not valid(root) or not root.bVisible or root.bVisible == 0
        or root.bHiddenInGame == true or root.bHiddenInGame == 1 then return end
    if not valid(job.meshClass) or not UGCObjectUtility.IsA(root, job.meshClass) then return end
    local mesh = root.StaticMesh
    if not valid(mesh) then return end
    -- 此入口只枚举 StaticMeshActor。已排除的实例也要从普通射线中移除，避免回退补光。
    if root.Mobility == 0 and root:ComponentHasTag("FlashlightIgnore") then
        local ignored = job.ignoredStaticActors
        ignored[#ignored+1] = actor
        return
    end
    local name = job.names[mesh]
    if not name then
        name = UGCObjectUtility.GetObjectName(mesh)
        if not name then return end
        job.names[mesh] = name
    end
    local model = job.modelNames[name] and job.models[UGCObjectUtility.GetObjectPathName(mesh)]
    if model and model.bIgnoreMesh then
        job.ignoredStaticActors[#job.ignoredStaticActors+1] = actor
        return
    end
    if job.solidNames[name] and job.scene.solidModels[UGCObjectUtility.GetObjectPathName(mesh)]
        and root.Mobility == 0 and not root:ComponentHasTag("FlashlightEmissive") then
        Sampler.AddSolid(job, root, actor)
    end
    -- 规则木板在区域外仍使用原有六面体，框内交由同一份烘焙数据处理。
    if job.modelNames[name] and root.Mobility == 0 then
        Regions.Register(job.cache, root, job.models)
    end
    local scene = job.scene
    local layout = scene.layouts and scene.layouts[name]
    local boxes = model and model.BoxBounds and root.Mobility == 0 and model
    if layout or boxes or (scene.boxModels and scene.boxModels[name]) then
        Sampler.AddSurfaces(job, {name = name, root = root, layout = layout, baked = boxes})
    end
end

-- 仅遍历烘焙清单中的蓝图类。可动组件仍由命中时的部件逻辑处理。
function Runtime.RegisterStaticParts(job, actor)
    if not valid(actor) or actor.bHidden == true or actor.bHidden == 1 then return end
    local components = UGCActorComponentUtility.GetComponentsByClass(actor,job.meshClass)
    for _,c in ipairs(components or {}) do
        if valid(c) and c.Mobility == 0 and c.bVisible and c.bVisible ~= 0
            and c.bHiddenInGame ~= true and c.bHiddenInGame ~= 1 and valid(c.StaticMesh)
            and job.modelNames[UGCObjectUtility.GetObjectName(c.StaticMesh)]
            and not (job.scene.rayRules and Parts.SkipRay(c, job.scene.rayRules)) then
            Regions.Register(job.cache,c,job.models)
        end
    end
end

function Runtime.ReadReceiverActors(s, job)
    local cls
    if job.classIndex == 0 then
        cls = UGCObjectUtility.FindClass("StaticMeshActor")
    else
        local path = job.classes[job.classIndex]
        if path:sub(1,1) ~= "/" then path = G.GetUGCResourcesFullPath(path) end
        cls = UE.LoadClass(path)
    end
    job.meshClass = job.meshClass or UGCObjectUtility.FindClass("StaticMeshComponent")
    job.actors = valid(cls) and UGCActorComponentUtility.GetAllActorsOfClass(s.pawn,cls) or {}
    job.count = #job.actors
    job.total = job.total+job.count
    job.index = 1
end

-- 枚举是引擎的一次调用，单独占一轮。后续每轮限制物体数，有高精度时钟时同时限制耗时。
function Runtime.StepReceivers(s)
    if s.surfaceGroups then return end
    local job = s.receiverJob
    if not job then
        s.receiverJob = {scene = s.scene, groups = {}, names = {}, modelNames = {},
            ignoredStaticActors = {}, classes = {}, classIndex = 0, total = 0, index = 1, steps = 0}
        return
    end
    job.steps = job.steps+1
    if not job.bRegionsReady then
        local cls = UE.LoadClass(G.GetUGCResourcesFullPath('Asset/Blueprint/Flashlight/BP_FlashlightRegion.BP_FlashlightRegion_C'))
        job.cache = Regions.New(s.pawn, cls)
        job.models = s.scene.Models and s.scene.Models()
        job.solidNames = {}
        for path in pairs(s.scene.solidModels or {}) do job.solidNames[path:match('[^.]+$')] = true end
        if job.models then
            local seen = {}
            job.ignoredClasses = {}
            for path,model in pairs(job.models) do
                if model.bIgnoreClass or model.IgnoreInstances then
                    job.ignoredClasses[path] = model.bIgnoreClass or model.IgnoreInstances
                    if path ~= "/Script/Engine.StaticMeshActor" and not seen[path] then
                        seen[path] = true
                        job.classes[#job.classes+1] = path
                    end
                end
                job.modelNames[path:match('[^.]+$')] = true
                for _,classPath in ipairs(job.cache and model.StaticClasses or {}) do
                    if not seen[classPath] then
                        seen[classPath] = true
                        job.classes[#job.classes+1] = classPath
                    end
                end
            end
            table.sort(job.classes)
        end
        job.bRegionsReady = true
        return
    end
    if not job.actors then
        Runtime.ReadReceiverActors(s,job)
        return
    end
    local clock = s.clock
    local deadline = clock and clock()+receiverBudgetMs
    local last = math.min(job.index+receiverBatchSize-1, job.count)
    while job.index <= last do
        local actor = job.actors[job.index]
        if job.classIndex == 0 then
            Runtime.RegisterReceiver(job,actor)
        elseif job.ignoredClasses and job.ignoredClasses[job.classes[job.classIndex]] then
            -- 整个交互 Actor 都不参与手电射线，仍保留原有玩法碰撞。
            local rule = job.ignoredClasses[job.classes[job.classIndex]]
            if valid(actor) and (rule == true or Parts.MatchesInstance(rule, UGCObjectUtility.GetObjectName(actor))) then
                job.ignoredStaticActors[#job.ignoredStaticActors+1] = actor
            elseif valid(job.meshClass) then
                Runtime.RegisterStaticParts(job, actor)
            end
        elseif valid(job.meshClass) then
            Runtime.RegisterStaticParts(job,actor)
        end
        job.index = job.index+1
        if deadline and clock() >= deadline then break end
    end
    if job.index <= job.count then return end
    if job.classIndex < #job.classes then
        job.classIndex = job.classIndex+1
        job.actors = nil
        return
    end
    -- 发布完整缓存后让当前视角重扫一次，避免旧的普通面和新精确面叠加。
    s.receiverJob = nil
    s.surfaceCache, s.surfaceGroups = job.cache, job.groups
    if job.cache then Regions.EnableWarmup(job.cache) end
    s.ignoredStaticActors = job.ignoredStaticActors
    s.templateClasses = Parts.TemplateClasses(job.models, s.scene.boardClass, s.scene.movingBoxes)
    s.syncTime = 1
    if s.kind == "patch" then
        Runtime.AttachSurfaces(s)
        if #job.ignoredStaticActors>0 or #job.groups>0 or (job.cache and #job.cache.groups>0) then
            s.history, s.refinement, s.lastView = nil, nil, nil
        end
    end
    if G.IsDebug() then
        Runtime.Log("region_ready", string.format("boxes=%d groups=%d actors=%d steps=%d",
            job.cache and #job.cache.boxes or 0, job.cache and #job.cache.groups or 0, job.total, job.steps))
    end
end

function Runtime.Prepare(s, e)
    if e.bPrepared then return end
    local read = KismetMaterialLibrary.CreateDynamicMaterialInstance(s.pawn, e.source)
    if not valid(read) then return end
    local tex, key
    for _, k in ipairs({"BaseColor", "Albedo", "Diffuse", "DiffuseMap", "BaseMap", "Texture", "ColorTexture", "BaseColorTexture"}) do
        local t = read:K2_GetTextureParameterValue(k)
        if valid(t) then tex, key = t, k break end
    end
    if valid(tex) then
        local light = Runtime.Mid(s.pawn, wallGlow)
        if valid(light) then
            light:SetTextureParameterValue("EmissiveMap", tex)
            light:SetScalarParameterValue("EmMapAlphaAsEmIntensity", 0)
            light:SetVectorParameterValue("EmissiveTint", {R = 1, G = .965, B = .90, A = 1})
            if light:K2_GetTextureParameterValue("EmissiveMap") == tex then e.corridor = light end
        end
    end
    e.bPrepared = true
    Runtime.Log("material", "mesh="..e.name.." slot="..e.slot.." source="..Runtime.ObjectName(e.source).." tex="..Runtime.ObjectName(tex).." key="..(key or "-"))
end

-- 只给没有可用投影模板的动态木板补光，移除时还原材质。
function Runtime.SetBoard(e, bOn, gain)
    if not valid(e.root) then return end
    if bOn and not e.bPrepared then Runtime.Prepare(e.lab, e) end
    if not valid(e.corridor) then return end
    if bOn then
        if not e.bLit then
            if e.root:GetMaterial(0) ~= e.source then return end
            e.root:SetMaterial(0, e.corridor)
            e.bLit = true
        end
        if e.gain ~= gain then
            e.corridor:SetScalarParameterValue("EmissiveIntensity", gain)
            e.gain = gain
        end
    elseif e.bLit then
        if e.root:GetMaterial(0) == e.corridor then e.root:SetMaterial(0, e.source) end
        e.bLit = false
    end
end

function Runtime.BeginBoards(s)
    s.boards = {}
    s.groups = {}
    s.boundCache = s.boundCache or {}
    s.cornerCache = s.cornerCache or {}
    if s.surfaceGroups then Runtime.AttachSurfaces(s) end
    if s.scene.BeginBoards then s.scene.BeginBoards(s) end
end

function Runtime.AttachSurfaces(s)
    s.groups = s.surfaceGroups
    for _, actor in ipairs(s.ignoredStaticActors) do
        if valid(actor) then s.ignore[#s.ignore+1] = actor end
    end
end

function Runtime.LightBoards(s, v, bSync)
    local cone, maxRange = v.cone, v.range
    for a, e in pairs(s.boards) do
        if not valid(a) or not valid(e.root) then
            s.boards[a] = nil
        elseif e.bPresent == false then
            Runtime.SetBoard(e, false)
            s.boards[a] = nil
        elseif s.templateItems and s.templateItems[e.root] then
            -- 已由局部面投影接管，不能再叠加整板自发光。
            if e.bLit then Runtime.SetBoard(e, false) end
            e.checked = nil
        elseif e.checked ~= v or bSync then
            local pos = e.root:K2_GetComponentLocation()
            if e.checked ~= v or not e.pos or Sampler.Distance(pos, e.pos)>.5 then
                local x, y, z = pos.X-v.X, pos.Y-v.Y, pos.Z-v.Z
                local d = x*v.fx+y*v.fy+z*v.fz
                local value = 0
                if d>8 and d<maxRange then
                    local distanceSq = x*x+y*y+z*z
                    local r2 = math.max(0, distanceSq-d*d)
                    local falloff = 1-r2/(cone*d)^2
                    if falloff>0 then
                        local h = s.patchHit
                        local bBlocked = Sampler.Trace(s, vec(v.X, v.Y, v.Z), pos, h)
                        if not bBlocked or Sampler.Distance(h.ImpactPoint, pos)<6 then
                            value = s.control.intensity*(.4+.65*falloff)
                            if s.control.bDistanceFade then
                                local band = Bands.IndexSquared(s.bandConfig, distanceSq)
                                value = value*s.bandConfig.gains[band]
                            end
                        end
                    end
                end
                Runtime.SetBoard(e, value>0, value)
                e.checked, e.pos = v, pos
            end
        end
    end
end

function Runtime.EndBoards(s)
    for _, e in pairs(s.boards or {}) do Runtime.SetBoard(e, false) end
    s.boards, s.windows, s.templateItems = nil, nil, nil
    s.groups, s.chosen = nil, nil
    s.ignore = {s.pawn, s.rig}
end

function Runtime.Clear(s)
    Runtime.EndBoards(s)
    if valid(s.rig) then
        Sampler.Enabled(s.rig.DemoFlashlight, false)
        Sampler.Enabled(s.rig.LabDisk, false)
        Sampler.Enabled(s.rig.LabBeam, false)
    end
    Perf.Flush(s)
    s.lastView, s.field, s.refinement, s.depth = nil, nil, nil, nil
    s.history, s.motionView, s.stillTime = nil, nil, 0
    s.patchTriangles = 0
    s.bAppliedPower = nil
    s.elapsed = 0
end
-- 只有照明模式或电源切换才销毁本次扫描。亮度、光束、滤镜都不能清空 D+ 网格。
function Runtime.UpdateMaterials(s)
    local intensity = s.control.intensity
    if not valid(s.soft) then s.soft = Runtime.SoftMaterial(s.pawn, "Falloff") end
    if not valid(s.soft) then error("missing falloff material") end
    local mats = s.distanceMats or {}
    s.distanceMats = mats
    mats[1] = s.soft
    local count = s.control.bDistanceFade and 3 or 1
    for i = 1, count do
        if not valid(mats[i]) then mats[i] = Runtime.SoftMaterial(s.pawn, "Falloff") end
        assert(valid(mats[i]), "missing distance material")
        local gain = intensity*(count>1 and s.bandConfig.gains[i] or 1)
        Runtime.Tint(mats[i], gain*1.35, .5*math.sqrt(gain))
        -- 预先绑定所有档位，空分段也由组件持有材质引用。
        s.rig.LabDisk:SetMaterial(i-1, mats[i])
    end
end

function Runtime.Apply(s)
    local c, p = s.control, s.rig
    local kind = s.mode
    local bReset = s.kind ~= kind or s.bAppliedPower ~= c.bEnabled
    local bDistance = s.appliedDistance ~= c.bDistanceFade or (c.bDistanceFade and s.appliedBandConfig ~= s.bandConfig)
    local bBrightness = bReset or bDistance or s.appliedGain ~= c.intensity
    if bReset then
        Runtime.Clear(s)
        s.kind, s.bAppliedPower = kind, c.bEnabled
        if c.bEnabled and kind == "patch" then Runtime.BeginBoards(s) end
    end
    if c.bEnabled and (bBrightness or kind == "spot") then
        if kind == "patch" then
            Runtime.UpdateMaterials(s)
            if bDistance then s.bReproject = true end
            for _, e in pairs(s.boards) do e.checked = nil end
        elseif kind == "spot" then
            local light, spot = p.DemoFlashlight, s.spot
            light:SetIntensity(spot.powerLevel)
            light:SetAttenuationRadius(spot.radius)
            light:SetOuterConeAngle(spot.outer)
            light:SetInnerConeAngle(spot.inner)
            spot.cone = math.tan(math.rad(spot.outer))
        end
    end
    if c.bEnabled and c.bBeam then
        if not valid(s.haze) then
            s.haze = Runtime.SoftMaterial(s.pawn, "Shaft")
            if not valid(s.haze) then error("missing beam material") end
            s.beamShape = nil
        end
        Runtime.Tint(s.haze, .82, c.beamOpacity*c.intensity)
    else
        Sampler.Enabled(p.LabBeam, false)
    end
    s.appliedBandConfig = s.bandConfig
    s.appliedGain, s.appliedDistance = c.intensity, c.bDistanceFade
    c.bChanged = false
    s.syncTime = 1
    if s.debug and valid(s.w) then s.debug.Refresh(s, bReset) end
end

function Runtime.Problem(s, msg)
    s.lastError = tostring(msg)
    s.beamShape = nil
    Fog.Restore(s)
    Runtime.Clear(s)
    if s.screen then Mask.Hide(s.screen) end
    if s.debug and valid(s.w) then s.debug.ShowError(s) end
    Runtime.Log("failed", "mode="..tostring(s.kind).." reason="..tostring(msg):gsub("%s", "_"))
end

function Runtime.SpawnRig(s)
    if G.IsServer() then return end
    local rigClass = UE.LoadClass(G.GetUGCResourcesFullPath("Asset/Blueprint/Flashlight/BP_EscapeFlashlightLab.BP_EscapeFlashlightLab_C"))
    assert(valid(rigClass), "missing light rig class")
    s.rig = UGCActorComponentUtility.SpawnActor(s.pawn, rigClass, s.pawn:K2_GetActorLocation(), Rotator.New(0, 0, 0), vec(1, 1, 1), nil)
    assert(valid(s.rig) and valid(s.rig.LabDisk) and valid(s.rig.DemoFlashlight), "missing light rig components")
    Sampler.Enabled(s.rig.DemoFlashlight, false)
    Sampler.Enabled(s.rig.LabDisk, false)
    Sampler.Enabled(s.rig.LabBeam, false)
    s.ignore = {s.pawn, s.rig}
end

-- 他人只创建光束。位置和方向直接使用角色的移动与瞄准同步，单条中心射线限制长度。
-- 不创建遮罩、面板、烘焙缓存或补面任务。
function Runtime.PeerBeam(component, pawn, viewer, dt)
    if G.IsServer() then return end
    local peer = component.RemoteBeam
    if not viewer or viewer.lastError or viewer.bCameraAway or viewer.bClosed or not viewer.bStarted
        or not pawn.bFlashlightBeamOn or pawn.bHidden or not UGCGenericCharacterSystem.IsAlive(pawn) then
        if peer and valid(peer.rig) then
            Sampler.Enabled(peer.rig.LabBeam, false)
            peer.time = 0
        end
        return
    end
    if not peer or not valid(peer.rig) then
        local options = Controller.BeamConfig(component, {})
        -- 远端没有相机，纯相机起点回退至角色偏移。
        if options.beamOrigin == 0 then options.beamOrigin = 1 end
        options.bLimit = component.bLampClampPitch
        options.up, options.down = component.LampUpLimit, component.LampDownLimit
        peer = {pawn=pawn, scene=viewer.scene, config=options, hit=UGCObjectUtility.NewStruct("HitResult"), time=0}
        component.RemoteBeam = peer
        Runtime.SpawnRig(peer)
        peer.haze = Runtime.SoftMaterial(pawn, "Shaft")
        Runtime.Tint(peer.haze, .82, options.beamOpacity*options.intensity)
    end
    local c = peer.config
    local aim, f = Aim.Resolve(c, pawn:GetBaseAimRotation())
    local start = Aim.BeamStart(c, pawn, nil, aim.Yaw)
    peer.time = peer.time-dt
    if peer.time<=0 or not peer.direction or Sampler.Dot(f,peer.direction)<.985 or Sampler.Distance(start,peer.origin)>30 then
        if peer.ignored ~= viewer.ignoredStaticActors then
            peer.ignored = viewer.ignoredStaticActors
            peer.ignore = {pawn, peer.rig}
            for _,actor in ipairs(peer.ignored or {}) do
                if valid(actor) then peer.ignore[#peer.ignore+1] = actor end
            end
        end
        local finish = Aim.Target(start, f, c.range)
        local bHit = Sampler.Trace(peer, start, finish, peer.hit)
        peer.depth = bHit and Sampler.Distance(start,peer.hit.ImpactPoint) or c.range
        peer.time, peer.origin, peer.direction = .05, start, f
    end
    Beam.Place(peer, start, f, Aim.Target(start,f,peer.depth), c.cone, c.range)
end

function Runtime.Open(s, pc)
    if G.IsServer() then return end
    Runtime.SpawnRig(s)
    s.screen = Mask.Create(pc)
    s.hit = UGCObjectUtility.NewStruct("HitResult")
    s.patchHit = UGCObjectUtility.NewStruct("HitResult")
    if s.control.refineMs>0 then s.clock = Perf.Timer(s.pawn) end
    if s.component.bLampProfile then Perf.Enable(s, true) end
    if s.debug then
        local bReady, msg = pcall(s.debug.Open, s, pc)
        if not bReady then
            s.debug.Close(s)
            s.debug = nil
            Runtime.Log("ui_failed", "reason="..tostring(msg):gsub("%s", "_"))
        end
    end
    s.bCameraAway, s.returnTime = true, 0
    if G.IsDebug() then
        Runtime.Log("component_ready", "mode="..s.mode.." panel="..tostring(s.debug ~= nil).." perf="..tostring(s.perf ~= nil))
    end
end

-- 切到其他视角立即熄灭，镜头回到角色身边并稳定后重建。只动世界表现，保留玩家开关和暗角。
function Runtime.UpdateCamera(s, pc, pos, dt)
    local bAway = s.scene.IsCameraBusy and s.scene.IsCameraBusy(pc)
    if not bAway then
        local target = pc:GetViewTarget()
        local loc = s.pawn:K2_GetActorLocation()
        local dx,dy,dz = pos.X-loc.X,pos.Y-loc.Y,pos.Z-loc.Z
        bAway = (target~=s.pawn and target~=pc) or dx*dx+dy*dy+dz*dz>400*400
    end
    if bAway then
        s.returnTime = 0
        if not s.bCameraAway then
            s.bCameraAway = true
            Runtime.Clear(s)
        end
    elseif s.bCameraAway then
        s.returnTime = s.returnTime+dt
        if s.returnTime>=.12 then s.bCameraAway = false end
    end
end

function Runtime.Frame(s, cam, dt, pc)
    local c = s.control
    if c.bTestFog or s.savedFog or s.fogRetry then Fog.Update(s, dt) end
    local pos, rot = cam:GetCameraLocation(), cam:GetCameraRotation()
    if pc then Runtime.UpdateCamera(s, pc, pos, dt) end
    local aim, f, bLimited = Aim.Resolve(c, rot)
    Controller.UpdateFade(c, dt)
    Mask.UpdateSky(s.screen, c, s.pawn, s.rig, pos, rot, dt)
    Mask.Update(s.screen, c, pos, f, bLimited, dt, 1, nil)
    if s.bCameraAway then return end
    if c.bChanged or s.bAppliedPower==nil then Runtime.Apply(s) end
    local p, kind = s.rig, s.kind
    if c.bEnabled and kind ~= "spot" and not s.surfaceGroups then Runtime.StepReceivers(s) end
    local d, pt = s.depth or c.range, nil
    if c.bEnabled and (kind == "spot" or (c.bBeam and kind ~= "patch")) then
        local finish = Aim.Target(pos, f, kind == "spot" and s.spot.radius or c.range)
        pt = Sampler.Trace(s, pos, finish, s.hit) and s.hit.ImpactPoint or finish
        d = Sampler.Distance(pos, pt)
    end
    if c.bEnabled then
        if kind == "spot" then
            local start = Aim.BeamStart(c, s.pawn, pos, aim.Yaw)
            local delta = Runtime.Difference(pt, start)
            local bAhead = Sampler.Dot(delta, f)>5
            if bAhead then Sampler.Locate(p.DemoFlashlight, start, UGCMathUtility.MakeRotFromX(delta)) end
            Sampler.Enabled(p.DemoFlashlight, bAhead)
        elseif kind == "patch" then
            local prev = s.lastView
            local bSync = s.syncTime+dt >= .2
            if bSync then
                if s.scene.SyncBoards then s.scene.SyncBoards(s) end
                Parts.SyncTemplates(s, pos)
            end
            Sampler.Project(s, pos, aim, f, dt)
            d = s.depth or c.range
            if s.lastView and (prev ~= s.lastView or bSync) then Runtime.LightBoards(s, s.lastView, bSync) end
        end
        if c.bBeam then
            Beam.Update(s, pos, aim, f, pt or Aim.Target(pos, f, d), kind == "spot" and s.spot.cone or nil,
                kind == "spot" and s.spot.radius or nil)
        end
    end
    s.syncTime = s.syncTime+dt
    if s.syncTime >= .2 then s.syncTime = 0 end
    if s.debug and valid(s.w) then s.debug.Frame(s, dt, d) end
    if s.perf and s.perf.n>0 then
        s.quiet = (s.previousCount == s.perf.updates) and s.quiet+dt or 0
        s.previousCount = s.perf.updates
        if s.quiet>.4 then Perf.Flush(s) end
    end
end

function Runtime.Stop(s)
    if not s or s.bClosed then return end
    s.bClosed = true
    s.receiverJob, s.surfaceGroups, s.surfaceCache, s.ignoredStaticActors = nil, nil, nil, nil
    Fog.Restore(s)
    if s.debug then s.debug.Close(s) end
    Mask.Destroy(s.screen)
    s.screen = nil
    Controller.Detach(s.pawn, s.control)
    Runtime.Clear(s)
    if valid(s.rig) then s.rig:K2_DestroyActor() end
    s.rig, s.beamShape = nil, nil
end

function Runtime.Create(pawn, component, debugPanel, scene)
    if G.IsServer() then return end
    local control = Controller.Attach(pawn, component)
    if not control then return end
    return {pawn = pawn, component = component, scene = scene or {}, control = control, bandConfig = Bands.Config(component), debug = debugPanel, mode = "patch",
        syncTime = 0, elapsed = 0, ignore = {pawn}, quiet = 0,
        spot = {powerLevel = 90000, radius = 1500, inner = 11, outer = 25}}
end

function Runtime.Tick(s, pc, dt)
    if G.IsServer() or s.bClosed then return end
    if s.lastError then
        if not s.retryDelay then return end
        s.retryDelay = s.retryDelay-dt
        if s.retryDelay > 0 then return end
        s.retryDelay, s.lastError = nil, nil
        s.control.bChanged = true
    end
    if not s.bStarted then
        if not valid(G.GetLocalPlayerState()) then return end
        s.bStarted = true
        local bOK, err = pcall(Runtime.Open, s, pc)
        if not bOK then
            Runtime.Problem(s, err)
            Runtime.Stop(s)
            return
        end
    end
    local bOK, err = pcall(Runtime.Frame, s, pc.PlayerCameraManager, dt, pc)
    if not bOK then
        Runtime.Problem(s, err)
        -- 模块热重载可能跨帧。仅对运行中的瞬时错误延时重试一次，持续报错时保持停用。
        if not s.retryCooldown then
            s.retryDelay, s.retryCooldown = .5, 2
        end
    elseif s.retryCooldown and not s.bCameraAway then
        s.retryCooldown = s.retryCooldown-dt
        if s.retryCooldown <= 0 then s.retryCooldown = nil end
    end
end
return Runtime
