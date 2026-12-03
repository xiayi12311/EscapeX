---@class BP_ZS_StartPoint_C:AActor
---@field StartMesh UStaticMeshComponent
--Edit Below--
-- 守点启动点同步运行状态和 HUD 展示快照。
local Point = {DefenseStarted = false, DefenseStatusText = '', DefenseHUDState = {}}
-- 注册客户端需要的守点和展示状态。
function Point:GetReplicatedProperties()
    return 'DefenseStarted', 'DefenseStatusText', 'DefenseHUDState'
end
return Point
