-- 本文件遵循 EscapeX 项目的授权约定。
-- 校门毕业合影舞台（BP_SchoolGroupPhotoStage），承载定机位相机、抓帧 SceneCaptureComponent2D 与 1~4 号玩家站位点。

---@class BP_SchoolGroupPhotoStage_C:ACameraActor
---@field CameraComponent UCameraComponent
---@field PhotoCapture USceneCaptureComponent2D
---@field Player1 UArrowComponent
---@field Player2 UArrowComponent
---@field Player3 UArrowComponent
---@field Player4 UArrowComponent
---@field PhotoAreaBounds UBoxComponent
--Edit Below--
local BP_SchoolGroupPhotoStage = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 在关卡启动时确保合照边界盒不阻挡角色移动，并关闭每帧自动抓帧以节省渲染开销。
function BP_SchoolGroupPhotoStage:ReceiveBeginPlay()
    BP_SchoolGroupPhotoStage.SuperClass.ReceiveBeginPlay(self)
    if valid(self.PhotoAreaBounds) then
        self.PhotoAreaBounds:SetCollisionEnabled(ECollisionEnabled.NoCollision)
    end
    if valid(self.PhotoCapture) then
        self.PhotoCapture.bCaptureEveryFrame = false
        self.PhotoCapture.bCaptureOnMovement = false
    end
end

-- 按 1~4 号顺序返回舞台预设的玩家世界坐标数组；若某个箭头组件缺失则显式报错并返回 nil。
function BP_SchoolGroupPhotoStage:GetPlayerSlotLocations()
    local slots = {self.Player1, self.Player2, self.Player3, self.Player4}
    local points = {}
    for index, arrow in ipairs(slots) do
        if not valid(arrow) then
            ugcprint('[EndingPhotoStage] ERROR: missing ArrowComponent Player' .. tostring(index))
            return nil
        end
        points[index] = arrow:K2_GetComponentLocation()
    end
    return points
end

return BP_SchoolGroupPhotoStage
