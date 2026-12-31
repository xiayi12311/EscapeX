---@type BP_FlashlightComponent_C
local BP_FlashlightComponent = {}
local G = UGCGameSystem
local Runtime = UGCGameSystem.UGCRequire('Script.Gameplay.Flashlight.FlashlightRuntime')
local Controller = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Controller')
local Perf = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Performance')

local valid = UGCGameSystem.UGCRequire('Script.Common.Flashlight.SurfaceRegions').IsValid
local Models = not G.IsServer() and UGCGameSystem.UGCRequire('Script.Gameplay.Flashlight.FlashlightModels')

-- 项目入口集中提供精确面模型、可选的规则形状和动态木板。
-- 移植时可直接传空场景配置，保留普通射线、光束、雾和遮罩。
local Scene = {}
local Classroom = {}
Scene.layouts = {Scene_classroom_01 = Classroom}
-- 只登记已实测六面与模型局部包围盒一致的静态模型，避免填平窗洞、箱堆间隙。
Scene.solidModels = {
    ["/Game/Arts_Scenes/_Baltic/Baltic_Objects/Baltic_Woodpanel01.Baltic_Woodpanel01"] = true,
}
-- 只过滤命中的辅助组件，不修改场景碰撞。同一蓝图内的其他模型仍然受光。
Scene.rayRules = {
    ignored = {InteractionPoint=true},
    byInstance = {Cube1={Run_50=true}},
    proxies = {CrateCollision=true},
}
-- 蓝图、实例、模型三者都一致才使用随动盒，避免把同类的旗杆当箱体。
Scene.movingBoxes = {
    {
        actor = "Asset/Blueprint/Prefabs/Interactables/BP_PushPullCrate.BP_PushPullCrate_C",
        instances = {BP_PushPullCrate3=true, BP_PushPullCrate4=true},
        component = "CrateVisualMesh1",
        collision = "CrateCollision",
        path = "/Game/Arts_Scenes/Meshs/Objects/Outside_GarbageBin_002.Outside_GarbageBin_002",
    },
    {
        actor = "Asset/Blueprint/Prefabs/Interactables/BP_PushPullCrate.BP_PushPullCrate_C",
        instances = {BP_PushPullCrate_8525=true},
        component = "CrateVisualMesh1",
        collision = "CrateCollision",
        path = "/Game/Arts_Scenes/Meshs/Objects/Mesh_woodencrate_05.Mesh_woodencrate_05",
    },
}
-- 未烘焙的旧箱堆保留按需读取凸包的路径。
Scene.boxModels = {Carboardbox_Group_002 = true}

-- 组合物体的局部板面，单位 cm。数据取自 LOD0，省略倒角；凸包会封住桌下和抽屉开口。
-- 每行是带符号的法线轴 (1=X、2=Y、3=Z)、面坐标、另两轴按 XYZ 顺序的起止值。
-- 模型和组件名只在这里配置。移植时可省略 partModels，继续使用普通射线。
Scene.partModels = {
    DeskBody = {
        path = "Asset/Models/SchoolDesk/school_desk_SM_SchoolDesk.school_desk_SM_SchoolDesk",
        faces = {
            -- 桌面与四边
            {3,75,-30,30,-20,20}, {-3,72,-30,30,-20,20},
            {-1,-30,-20,20,72,75}, {1,30,-20,20,72,75},
            {-2,-20,-30,30,72,75}, {2,20,-30,30,72,75},
            -- 左右挡板、背板。正面保持敞开，内侧也需要接光。
            {-1,-29.9,-19,19.9,0,72}, {1,29.9,-19,19.9,0,72},
            {1,-28,-19,16.8,0,72}, {-1,28,-19,16.8,0,72},
            {-2,-19,-29.9,-28,0,72}, {-2,-19,28,29.9,0,72},
            {2,19.8,-29.9,29.9,0,72}, {-2,16.8,-28,28,0,72},
            -- 抽屉下方的隔板，正面与上沿接齐，底部按倒角内收
            {3,56.2,-28,28,-18.8,16.8}, {-3,55,-28,28,-18.68,16.8},
            {-2,-18.8,-28,28,55.12,56.2},
        },
    },
    Drawer = {
        path = "Asset/Models/SchoolDesk/school_desk_SM_SchoolDesk_Drawer.school_desk_SM_SchoolDesk_Drawer",
        faces = {
            -- 正面、把手和底板，随抽屉组件变换，不与桌身绑定位置。
            {-2,-19,-27.8,27.8,56.4,71.8}, {-2,-19.8,-8,8,63.2,65},
            {3,65,-8,8,-19.8,-19}, {-3,63.2,-8,8,-19.8,-19},
            {-3,56.4,-27.8,27.8,-19,16.6}, {3,57.6,-26.6,26.6,-16.68,15.4},
            -- 拉开时可见的内外侧壁与上沿
            {-1,-27.8,-19,16.6,56.4,71.8}, {1,27.8,-19,16.6,56.4,71.8},
            {2,16.6,-27.8,27.8,56.4,71.8}, {2,-16.68,-26.6,26.6,57.6,71.8},
            {-2,15.4,-26.6,26.6,57.6,71.8}, {1,-26.6,-16.68,15.4,57.6,71.8},
            {-1,26.6,-16.68,15.4,57.6,71.8}, {3,71.8,-27.8,27.8,-19,-16.68},
            {3,71.8,-27.8,27.8,15.4,16.6}, {3,71.8,-27.8,-26.6,-16.68,15.4},
            {3,71.8,26.6,27.8,-16.68,15.4},
        },
    },
}

-- 文件内使用。只查实际在播的过场及其入场混合，不遍历关卡触发器。
function Scene.IsCameraBusy(pc)
    return pc.OpeningGuide~=nil or valid(pc.StartSequencePlayer)
        or pc.Class2GymPlayback~=nil or pc.GymChasePlayback~=nil or pc.EndingCutscenePlayback~=nil
        or Scene.HasActiveCut(pc)
end

function Scene.HasActiveCut(pc)
    if pc.EscapeXCameraCuts then
        for trigger in pairs(pc.EscapeXCameraCuts) do
            if valid(trigger) then return true end
            pc.EscapeXCameraCuts[trigger] = nil
        end
    end
    return false
end

-- 关卡同步后仍按实例排除。只忽略选中的书堆、脚手架、围栏和梯子，不影响相邻的阻挡体。
local ignoredInstances = {
    Gym_MaintenanceScaffold=true, Gym_MaintenanceScaffold2=true, Gym_MaintenanceScaffold3=true,
    SM_BooksHeap_A_25=true, Outside_Fence05_14=true, Cabin_Ladder_mdl2=true, Cabin_Ladder_mdl_61=true,
}
local ignoredRail = "/Game/Arts_Scenes/_Baltic/Baltic_Objects/SM_Baltic_Metalfence_A_01_YHG.SM_Baltic_Metalfence_A_01_YHG"

function Scene.Models()
    local resolved = {}
    for path, model in pairs(Models) do
        local relative = path:match("^(Asset/.+)$") or path:match("^/[^/]+/(Asset/.+)$")
        resolved[relative and G.GetUGCResourcesFullPath(relative) or path] = model
    end
    local staticClass = "/Script/Engine.StaticMeshActor"
    local static = resolved[staticClass]
    if not (static and static.bIgnoreClass) then
        local names = {}
        for name in pairs(ignoredInstances) do names[name] = true end
        for name in pairs(static and static.IgnoreInstances or {}) do names[name] = true end
        resolved[staticClass] = {IgnoreInstances=names}
    end
    resolved[ignoredRail] = {bIgnoreMesh=true}
    return resolved
end

-- 教室仅保留尺寸参数。外墙、内墙分别挖出窗洞，窗框的四个内侧面贯通墙体。
function Classroom.BuildPanels(g, Sampler)
    local list, w = {}, g.world
    local function rect(x, y, z, u, v, h, sign)
        local a = w(x, y, z)
        local b = w(x+u, y+(u == 0 and v or 0), z)
        local d = w(x, y+(u ~= 0 and v or 0), z+h)
        local c = {X = b.X+d.X-a.X, Y = b.Y+d.Y-a.Y, Z = b.Z+d.Z-a.Z}
        local n = Sampler.Normal(a, b, d)
        n.X, n.Y, n.Z = n.X*sign, n.Y*sign, n.Z*sign
        Sampler.Quad(list, a, b, c, d, n)
    end
    local function wall(y, x0, x1, z0, z1, side) rect(x0, y, z0, x1-x0, 0, z1-z0, side) end
    local xs = {-277.5, 0, 277.5}
    local left, right, low, high = -605, 600, 52.71, 370.92
    local y0, y1 = -845.75, -767.33
    local sill, head = 152.23, 295.16
    for _, side in ipairs({1, -1}) do
        local bOuter = side == 1
        local y = bOuter and -841.54 or -771.54
        local face = bOuter and y0 or y1
        local a, b = bOuter and -666 or left, bOuter and 693 or right
        wall(y, a, b, bOuter and 47 or low, 145.2, side)
        wall(y, a, b, 302.2, bOuter and 377 or high, side)
        local prev = a
        for _, x in ipairs(xs) do
            wall(y, prev, x-91, 145.2, 302.2, side)
            prev = x+91
            wall(face, x-91, x+91, 145.2, sill, side)
            wall(face, x-91, x+91, head, 302.2, side)
            wall(face, x-91, x-83.96, sill, head, side)
            wall(face, x+83.96, x+91, sill, head, side)
        end
        wall(y, prev, b, 145.2, 302.2, side)
    end
    for _, x in ipairs(xs) do
        rect(x-83.96, y0, sill, 0, y1-y0, head-sill, 1)
        rect(x+83.96, y0, sill, 0, y1-y0, head-sill, -1)
        rect(x-83.96, y0, sill, 167.92, y1-y0, 0, 1)
        rect(x-83.96, y0, head, 167.92, y1-y0, 0, -1)
    end
    -- 教室主间，走廊和有门的隔墙继续交给实际射线。
    local depth = 428.46+771.54
    rect(left, -771.54, low, 0, depth, high-low, 1)
    rect(right, -771.54, low, 0, depth, high-low, -1)
    rect(left, -771.54, low, right-left, depth, 0, 1)
    rect(left, -771.54, high, right-left, depth, 0, -1)
    return list
end

function Classroom.Contains(g, hit)
    local a = g.origin
    local x, y, z = hit.X-a.X, hit.Y-a.Y, (hit.Z-a.Z)/g.scale.Z
    x, y = (x*g.ax+y*g.ay)/g.scale.X, (y*g.ax-x*g.ay)/g.scale.Y
    if y >= -846 and y <= -767 and z >= 46 and z <= 378 and x >= -667 and x <= 694 then return true end
    if y >= -772 and y <= 429 and x >= -606 and x <= 601 and z >= 52 and z <= 372 then
        return math.abs(x+605)<1 or math.abs(x-600)<1 or math.abs(z-52.71)<1 or math.abs(z-370.92)<1
    end
    return false
end

-- 窗户提供现成的木板清单，其余动态模板由通用逻辑按各自蓝图类查找。
Scene.boardClass = "Asset/Blueprint/ZombieSurvival/Points/BP_ZS_BoardVisual.BP_ZS_BoardVisual_C"
function Scene.BeginBoards(s)
    local cls = UE.LoadClass(G.GetUGCResourcesFullPath("Asset/Blueprint/ZombieSurvival/Points/BP_ZS_WindowPoint.BP_ZS_WindowPoint_C"))
    s.windows = valid(cls) and UGCActorComponentUtility.GetAllActorsOfClass(s.pawn, cls) or {}
end

function Scene.SyncBoards(s)
    for _, e in pairs(s.boards) do
        e.bPresent = false
    end
    for _, w in ipairs(s.windows) do
        local view = valid(w) and w.DefenseBoardView
        if view and view.Render then
            for _, a in pairs(view.Boards) do
                if valid(a) and valid(a.BoardMesh) then
                    local e = s.boards[a]
                    if not e then
                        local m = a.BoardMesh:GetMaterial(0)
                        if valid(m) then
                            e = {lab = s, root = a.BoardMesh, source = m, name = "BoardMesh", slot = 0}
                            s.boards[a] = e
                        end
                    end
                    if e then e.bPresent = true end
                end
            end
        end
    end
end

-- 仅本地玩家持有表现会话。切换控制权时清理旧角色上的遮罩和受光材质。
function BP_FlashlightComponent:RefreshOwner()
    if G.IsServer() then return end
    local pawn = self:GetOwner()
    local s = self.Session
    if not pawn or not UE.IsValid(pawn) or pawn ~= G.GetLocalPlayerPawn() then
        if s then
            Runtime.Stop(s)
            self.Session = nil
        end
        return
    end
    if not s then
        -- 联调期间发布客户端也可打开面板，仍由组件开关控制，专服不加载界面。
        local panel
        if self.bLampDebugUI then
            panel = UGCGameSystem.UGCRequire('Script.UI.Flashlight.EscapeFlashlightLab')
        end
        s = Runtime.Create(pawn, self, panel, Scene)
        self.Session = s
    end
    return s
end

function BP_FlashlightComponent:ReceiveBeginPlay()
    BP_FlashlightComponent.SuperClass.ReceiveBeginPlay(self)
    if G.IsServer() then
        self:SetComponentTickEnabled(false)
        return
    end
    self:SetComponentTickEnabled(true)
end

function BP_FlashlightComponent:ClearRemoteBeam()
    if G.IsServer() then return end
    local peer = self.RemoteBeam
    if peer and valid(peer.rig) then peer.rig:K2_DestroyActor() end
    self.RemoteBeam = nil
end

function BP_FlashlightComponent:ReceiveTick(DeltaTime)
    if G.IsServer() then return end
    local s = self:RefreshOwner()
    if not s then
        self.bSentBeam, self.beamResend = nil, nil
        local pawn = self:GetOwner()
        if not valid(pawn) or not pawn.bFlashlightBeamOn then
            if self.RemoteBeam then self:ClearRemoteBeam() end
            return
        end
        local localPawn = G.GetLocalPlayerPawn()
        local lamp = valid(localPawn) and localPawn.Flashlight or nil
        local viewer = valid(lamp) and lamp.Session or nil
        Runtime.PeerBeam(self, pawn, viewer, DeltaTime)
        return
    end
    if self.RemoteBeam then self:ClearRemoteBeam() end
    local pc = G.GetLocalPlayerController()
    local bHasController = valid(pc)
    if bHasController and valid(pc.PlayerCameraManager) then
        Runtime.Tick(s, pc, DeltaTime)
    elseif s.bStarted and not s.bCameraAway then
        s.bCameraAway, s.returnTime = true, 0
        Runtime.Clear(s)
    end
    if not bHasController then
        self.bSentBeam, self.beamResend = nil, nil
        return
    end
    if not s.bStarted then return end
    local bVisible = not s.bCameraAway and not s.lastError and s.control.bEnabled and s.control.bBeam
        and s.control.intensity>0 and s.control.beamOpacity>0 and UGCGenericCharacterSystem.IsAlive(s.pawn)
    -- 服务端接管角色可能晚于本地。以复制值为准，只有未确认的状态才低频补发。
    if self.bSentBeam == bVisible then
        if s.pawn.bFlashlightBeamOn == bVisible then return end
        self.beamResend = (self.beamResend or 0) - DeltaTime
        if self.beamResend > 0 then return end
    end
    UnrealNetwork.CallUnrealRPC(pc, pc, "RPC_Server_FlashlightBeam", bVisible, s.pawn)
    self.bSentBeam, self.beamResend = bVisible, 1
end

function BP_FlashlightComponent:ReceiveEndPlay(Reason)
    if not G.IsServer() then self:ClearRemoteBeam() end
    if self.Session then
        Runtime.Stop(self.Session)
        self.Session = nil
    end
    BP_FlashlightComponent.SuperClass.ReceiveEndPlay(self, Reason)
end

function BP_FlashlightComponent:SetEnabled(bEnabled)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetEnabled(s.pawn, bEnabled)
end

function BP_FlashlightComponent:IsEnabled()
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.IsEnabled(s.pawn)
end

function BP_FlashlightComponent:SetBeamEnabled(bEnabled)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetBeamEnabled(s.pawn, bEnabled)
end

function BP_FlashlightComponent:SetMaskEnabled(bEnabled)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetMaskEnabled(s.pawn, bEnabled)
end

function BP_FlashlightComponent:IsMaskEnabled()
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.IsMaskEnabled(s.pawn)
end

function BP_FlashlightComponent:SetFollowAim(bFollow)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetFollowAim(s.pawn, bFollow)
end

function BP_FlashlightComponent:SetPitchLimited(bLimited)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetPitchLimited(s.pawn, bLimited)
end

-- 只切换 D+ 表面的距离分档，不重开手电或重置采样缓存。
function BP_FlashlightComponent:SetDistanceFadeEnabled(bEnabled)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetDistanceFadeEnabled(s.pawn, bEnabled)
end

function BP_FlashlightComponent:IsDistanceFadeEnabled()
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    return s and s.control.bDistanceFade or false
end

function BP_FlashlightComponent:SetTestFogEnabled(bEnabled)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetTestFogEnabled(s.pawn, bEnabled)
end

function BP_FlashlightComponent:SetIntensity(value)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetIntensity(s.pawn, value)
end

function BP_FlashlightComponent:SetMaskConfig(options)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.SetMaskConfig(s.pawn, options)
end

function BP_FlashlightComponent:FadeEnvironment(weight, seconds)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Controller.FadeEnvironment(s.pawn, weight, seconds)
end

function BP_FlashlightComponent:SetProfiling(bEnabled)
    if G.IsServer() then return false end
    local s = self:RefreshOwner()
    if not s then return false end
    return Perf.Enable(s, bEnabled)
end

-- 调整基础采样网格；补采只在下一次完整扫描使用新配置。
function BP_FlashlightComponent:SetRayGridSize(value)
    if G.IsServer() or not self:RefreshOwner() then return false end
    return Controller.SetRayGridSize(self:GetOwner(), value)
end

function BP_FlashlightComponent:SetStillGridSize(value)
    if G.IsServer() or not self:RefreshOwner() then return false end
    return Controller.SetStillGridSize(self:GetOwner(), value)
end

function BP_FlashlightComponent:SetAdaptiveSampling(bEnabled)
    if G.IsServer() or not self:RefreshOwner() then return false end
    return Controller.SetAdaptiveSampling(self:GetOwner(), bEnabled)
end

function BP_FlashlightComponent:SetSurfaceSlackEnabled(bEnabled)
    if G.IsServer() or not self:RefreshOwner() then return false end
    return Controller.SetSurfaceSlack(self:GetOwner(), bEnabled)
end

function BP_FlashlightComponent:SetSkyRevealEnabled(bEnabled)
    if G.IsServer() or not self:RefreshOwner() then return false end
    return Controller.SetSkyRevealEnabled(self:GetOwner(), bEnabled)
end

return BP_FlashlightComponent
