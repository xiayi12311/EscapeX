---@class BP_ZS_ShopPoint_C:AActor
---@field STCustomMesh16 USTCustomMeshComponent
---@field STCustomMesh15 USTCustomMeshComponent
---@field STCustomMesh14 USTCustomMeshComponent
---@field STCustomMesh13 USTCustomMeshComponent
---@field STCustomMesh7 USTCustomMeshComponent
---@field STCustomMesh11 USTCustomMeshComponent
---@field STCustomMesh10 USTCustomMeshComponent
---@field STCustomMesh9 USTCustomMeshComponent
---@field STCustomMesh8 USTCustomMeshComponent
---@field STCustomMesh12 USTCustomMeshComponent
---@field STCustomMesh6 USTCustomMeshComponent
---@field STCustomMesh5 USTCustomMeshComponent
---@field STCustomMesh4 USTCustomMeshComponent
---@field STCustomMesh3 USTCustomMeshComponent
---@field STCustomMesh2 USTCustomMeshComponent
---@field STCustomMesh1 USTCustomMeshComponent
---@field STCustomMesh USTCustomMeshComponent
---@field InteractionPoint USceneComponent
---@field ShopDirection UArrowComponent
---@field DefaultSceneRoot USceneComponent
---@field ShopConfigId FString
---@field Enabled bool
--Edit Below--
---@type BP_ZS_ShopPoint_C
local BP_ZS_ShopPoint = {}
 
--[[
function BP_ZS_ShopPoint:ReceiveBeginPlay()
    BP_ZS_ShopPoint.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_ZS_ShopPoint:ReceiveTick(DeltaTime)
    BP_ZS_ShopPoint.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_ZS_ShopPoint:ReceiveEndPlay()
    BP_ZS_ShopPoint.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_ZS_ShopPoint:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_ZS_ShopPoint:GetAvailableServerRPCs()
    return
end
--]]

return BP_ZS_ShopPoint