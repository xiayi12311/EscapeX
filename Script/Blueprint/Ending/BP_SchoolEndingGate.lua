-- 本文件遵循 EscapeX 项目的授权约定。
-- 控制校门双开门（BP_SchoolEndingGate）的左右门扇对称旋转与碰撞开关。
-- 门扇默认在关卡中以闭合状态摆放，结局过场切至大门镜头时由 EndingEnvironment 按共享时间轴平滑驱动打开。

---@class BP_SchoolEndingGate_C:AActor
---@field DefaultSceneRoot USceneComponent
---@field LeftHinge USceneComponent
---@field LeftDoorMesh UStaticMeshComponent
---@field RightHinge USceneComponent
---@field RightDoorMesh UStaticMeshComponent
---@field OpenAngle number
---@field OpenDuration number
---@field bOpenOutward boolean
--Edit Below--
local BP_SchoolEndingGate = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 将输入进度规范化为 [0, 1] 区间。
local function clamp01(value)
    local n = tonumber(value) or 0
    if n < 0 then return 0 end
    if n > 1 then return 1 end
    return n
end

-- 初始化门体运行态缓存，并在关卡启动时保证双门处于闭合且阻挡通行的默认状态。
function BP_SchoolEndingGate:ReceiveBeginPlay()
    BP_SchoolEndingGate.SuperClass.ReceiveBeginPlay(self)
    self.CurrentOpenProgress = 0
    self:SetGateOpenProgress(0)
end

-- 按归一化进度（0 为完全闭合，1 为完全敞开）同步设置左右两扇门的枢轴旋转与碰撞状态。
-- 参数 progress 可为任意数值（内部夹紧至 [0, 1]）；useSmoothstep 为 true 时应用缓入缓出曲线。
function BP_SchoolEndingGate:SetGateOpenProgress(progress, useSmoothstep)
    local alpha = clamp01(progress)
    self.CurrentOpenProgress = alpha
    local eased = useSmoothstep and (alpha * alpha * (3 - 2 * alpha)) or alpha
    local openAngle = tonumber(self.OpenAngle)
    if not openAngle or openAngle <= 0 then openAngle = 98.0 end
    -- Actor 朝向 Yaw=90 时局部 -Y 指向校外正东（+X）；左门向左转（负 Yaw）、右门向右转（正 Yaw）即为双门向外平开。
    local direction = (self.bOpenOutward == false) and -1 or 1
    local leftYaw = -direction * openAngle * eased
    local rightYaw = direction * openAngle * eased

    if valid(self.LeftHinge) then
        self.LeftHinge:K2_SetRelativeRotation({Pitch = 0, Yaw = leftYaw, Roll = 0}, false, {}, false)
    end
    if valid(self.RightHinge) then
        self.RightHinge:K2_SetRelativeRotation({Pitch = 0, Yaw = rightYaw, Roll = 0}, false, {}, false)
    end

    -- 门开到 85% 以上关闭门扇碰撞，避免人物或相机在敞开的门洞附近被静态体擦碰。
    local collisionMode = (alpha >= 0.85) and ECollisionEnabled.NoCollision or ECollisionEnabled.QueryAndPhysics
    if valid(self.LeftDoorMesh) then
        self.LeftDoorMesh:SetCollisionEnabled(collisionMode)
    end
    if valid(self.RightDoorMesh) then
        self.RightDoorMesh:SetCollisionEnabled(collisionMode)
    end
end

-- 返回当前双开门的归一化开启进度（0..1）。
function BP_SchoolEndingGate:GetGateOpenProgress()
    return self.CurrentOpenProgress or 0
end

return BP_SchoolEndingGate
