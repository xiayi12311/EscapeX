---@class BP_PushPullCrate_C:AActor
---@field STCustomMesh USTCustomMeshComponent
---@field CrateRailPath USplineComponent
---@field CrateVisualMesh1 UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field CrateCollision UBoxComponent
---@field CrateId FString
---@field CrateEnabled bool
---@field CrateHalfWidth float
---@field CrateHalfDepth float
---@field CrateHalfHeight float
---@field CrateVisualScale float
---@field CrateVisualFitToCollision bool
---@field CrateVisualScaleX float
---@field CrateVisualScaleY float
---@field CrateVisualScaleZ float
---@field CookAnim_OnPosition UAnimSequence
---@field CookAnim_Idle UAnimSequence
---@field CookAnim_PushStart UAnimSequence
---@field CookAnim_Push UAnimSequence
---@field CookAnim_PushStop UAnimSequence
---@field CookAnim_PullStart UAnimSequence
---@field CookAnim_Pull UAnimSequence
---@field CookAnim_PullStop UAnimSequence
---@field CrateVisualMesh UStaticMesh
---@field CrateFaceFrontEnabled bool
---@field CrateFaceRightEnabled bool
---@field CrateFaceBackEnabled bool
---@field CrateFaceLeftEnabled bool
---@field CrateRailEnabled bool
---@field CrateRailLength float
---@field CrateRailStartDistance float
---@field CrateHandleGroundHeight float
---@field CrateHandleRadius float
---@field CrateHandleEdgeMargin float
---@field CrateHandleOutwardOffset float
---@field CrateHandleFront UStaticMeshComponent
---@field CrateHandleRight UStaticMeshComponent
---@field CrateHandleBack UStaticMeshComponent
---@field CrateHandleLeft UStaticMeshComponent
--Edit Below--
local Service = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullService')
local Presentation = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullPresentation')
local Focus = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullFocusPresentation')
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullConfig')
local Crate = {CrateState = {
    CrateId = '',
    SessionId = 0,
    Revision = 0,
    -- 任意玩家首次进入推拉后由服务端置为 true，客户端据此关闭高亮引导。
    Interacted = false,
    Enabled = false,
    MotionSpeed = 0,
    MotionDirX = 0,
    MotionDirY = 1,
    Blocked = false,
    Participants = {},
}}

local function valid(o) return o ~= nil and KismetSystemLibrary.IsValid(o) end

local function fitVisual(self)
    if not (valid(self.CrateVisualMesh1) and valid(self.CrateVisualMesh1.StaticMesh)) then
        ugcprint('[PushPull] BP_PushPullCrate CrateVisualMesh1 or StaticMesh is missing')
        return
    end
    local sx = self.CrateVisualScaleX
    local sy = self.CrateVisualScaleY
    local sz = self.CrateVisualScaleZ
    local originX, originY, originZ = 0, 0, 0
    if self.CrateVisualFitToCollision then
        local bounds = self.CrateVisualMesh1.StaticMesh:GetBounds()
        sx = self.CrateHalfWidth / bounds.BoxExtent.X
        sy = self.CrateHalfDepth / bounds.BoxExtent.Y
        sz = self.CrateHalfHeight / bounds.BoxExtent.Z
        originX, originY, originZ = bounds.Origin.X, bounds.Origin.Y, bounds.Origin.Z
    end
    local multiplier = self.CrateVisualScale or 1
    sx, sy, sz = sx * multiplier, sy * multiplier, sz * multiplier
    local location = {X = -originX * sx, Y = -originY * sy, Z = -originZ * sz}
    pcall(function() self.CrateVisualMesh1:SetRelativeLocation(location, false, {}, true) end)
    self.CrateVisualMesh1:SetWorldScale3D({X = sx, Y = sy, Z = sz})
end

-- 四个面的横向扶手都使用同一根基础圆柱网格。按箱面方向和固定离地高度
-- 摆放到四个面，禁用的面隐藏。位置与粗细全部由蓝图变量控制。
local HANDLE_FACES = {
    {key = 'CrateHandleFront', enabledField = 'CrateFaceFrontEnabled', axis = 'Y',
        xSign = 1, ySign = 0, rot = {Pitch = 0, Yaw = 0, Roll = 90}},
    {key = 'CrateHandleRight', enabledField = 'CrateFaceRightEnabled', axis = 'X',
        xSign = 0, ySign = 1, rot = {Pitch = 90, Yaw = 0, Roll = 0}},
    {key = 'CrateHandleBack', enabledField = 'CrateFaceBackEnabled', axis = 'Y',
        xSign = -1, ySign = 0, rot = {Pitch = 0, Yaw = 0, Roll = 90}},
    {key = 'CrateHandleLeft', enabledField = 'CrateFaceLeftEnabled', axis = 'X',
        xSign = 0, ySign = -1, rot = {Pitch = 90, Yaw = 0, Roll = 0}},
}
local handleAssets = nil

local function loadHandleAssets()
    if handleAssets then return handleAssets end
    local mesh = UGCObjectUtility.LoadObject(Config.Handles.MeshPath)
    local material = UGCObjectUtility.LoadObject(Config.Handles.MaterialPath)
    if not valid(mesh) or not valid(material) then
        ugcprint('[PushPull] BP_PushPullCrate handle asset unavailable mesh=' .. tostring(valid(mesh))
            .. ' material=' .. tostring(valid(material)))
        return nil
    end
    handleAssets = {mesh = mesh, material = material, extent = mesh:GetBounds().BoxExtent}
    return handleAssets

end

local function layoutHandles(self)
    local radius = self.CrateHandleRadius
    local margin = self.CrateHandleEdgeMargin
    local outward = self.CrateHandleOutwardOffset
    local groundHeight = self.CrateHandleGroundHeight
    local halfW, halfD, halfH = self.CrateHalfWidth, self.CrateHalfDepth, self.CrateHalfHeight
    if type(radius) ~= 'number' or radius <= 0 or type(margin) ~= 'number' or margin < 0
        or type(outward) ~= 'number' or type(groundHeight) ~= 'number'
        or type(halfW) ~= 'number' or type(halfD) ~= 'number' or type(halfH) ~= 'number' then
        ugcprint('[PushPull] BP_PushPullCrate handle config invalid; handles hidden')
        for _, face in ipairs(HANDLE_FACES) do
            local handle = self[face.key]
            if valid(handle) then handle:SetVisibility(false, false) end
        end
        return
    end
    local crateEnabled = self.CrateEnabled ~= false
    local assets = loadHandleAssets()
    local z = groundHeight - halfH
    for _, face in ipairs(HANDLE_FACES) do
        local handle = self[face.key]
        if not valid(handle) then
            ugcprint('[PushPull] BP_PushPullCrate missing handle component ' .. face.key)
        else
            local halfFace = face.axis == 'Y' and (halfD - margin) or (halfW - margin)
            local show = crateEnabled and assets ~= nil and self[face.enabledField] ~= false and halfFace > 0
            if halfFace <= 0 then
                ugcprint('[PushPull] BP_PushPullCrate handle margin exceeds face: ' .. face.key)
            end
            if show then
                handle:SetStaticMesh(assets.mesh)
                handle:SetMaterial(0, assets.material)
                handle:SetCollisionEnabled(0)
                local extent = assets.extent
                local sx = radius / extent.X
                local sy = radius / extent.Y
                local sz = halfFace / extent.Z
                local location = {
                    X = face.xSign * (halfW + outward),
                    Y = face.ySign * (halfD + outward),
                    Z = z,
                }
                handle:K2_SetRelativeLocation(location, false, {}, false)
                handle:K2_SetRelativeRotation(face.rot, false, {}, false)
                handle:SetRelativeScale3D({X = sx, Y = sy, Z = sz})
            end
            handle:SetVisibility(show, false)
        end
    end
end

function Crate:GetReplicatedProperties()
    return 'CrateState'
end

function Crate:ReceiveBeginPlay()
    Crate.SuperClass.ReceiveBeginPlay(self)
    self.NetUpdateFrequency = Config.Network.ActorUpdateFrequency
    self.MinNetUpdateFrequency = Config.Network.MinActorUpdateFrequency
    self.NetConsiderFrequency = Config.Network.ActorConsiderFrequency
    if valid(self.CrateCollision) then
        self.CrateCollision:SetBoxExtent({
            X = self.CrateHalfWidth,
            Y = self.CrateHalfDepth,
            Z = self.CrateHalfHeight,
        }, true)
        pcall(function() self.CrateCollision:SetCollisionProfileName('BlockAll') end)
    end
    fitVisual(self)
    layoutHandles(self)
    self.CrateState.CrateId = self.CrateId or ''
    self.CrateState.Enabled = self.CrateEnabled ~= false
    if self:HasAuthority() then
        local crateId = self.CrateId
        if type(crateId) ~= 'string' or crateId == '' then
            ugcprint('[PushPull] BP_PushPullCrate CrateId is required; registration skipped')
            return
        end
        self.CrateRegisterTimer = UGCTimerUtility.CreateLuaTimer(0.1, function()
            if not KismetSystemLibrary.IsValid(self) then return end
            local gm = UGCGameSystem.GetGameMode()
            local ok, reason = Service.RegisterCrate(gm, self, crateId)
            if ok then
                UGCTimerUtility.RemoveLuaTimer(self.CrateRegisterTimer)
                self.CrateRegisterTimer = nil
            elseif reason ~= 'SERVICE_NOT_READY' and reason ~= 'ANIMATION_RESOURCE_UNAVAILABLE' then
                ugcprint('[PushPull] crate registration rejected ' .. tostring(reason))
                UGCTimerUtility.RemoveLuaTimer(self.CrateRegisterTimer)
                self.CrateRegisterTimer = nil
            end
        end, true, 'EscapeX.PushPull.CrateRegister.' .. tostring(crateId))
    end
end

function Crate:OnRep_CrateState()
    if not self:HasAuthority() then
        Presentation.Apply(self, self.CrateState)
        Focus.CrateChanged(self, self.CrateState)
    end
end

function Crate:ReceiveEndPlay(Reason)
    if self.CrateRegisterTimer then
        UGCTimerUtility.RemoveLuaTimer(self.CrateRegisterTimer)
        self.CrateRegisterTimer = nil
    end
    if self:HasAuthority() then
        Service.UnregisterCrate(UGCGameSystem.GetGameMode(), self)
    else
        Presentation.End(self)
        Focus.CrateRemoved(self)
    end
    Crate.SuperClass.ReceiveEndPlay(self, Reason)
end

return Crate
