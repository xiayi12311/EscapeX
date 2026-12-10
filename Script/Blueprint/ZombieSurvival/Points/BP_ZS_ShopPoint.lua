---@class BP_ZS_ShopPoint_C:AActor
---@field StaticMesh16 UStaticMeshComponent
---@field StaticMesh15 UStaticMeshComponent
---@field StaticMesh14 UStaticMeshComponent
---@field StaticMesh13 UStaticMeshComponent
---@field StaticMesh12 UStaticMeshComponent
---@field StaticMesh11 UStaticMeshComponent
---@field StaticMesh10 UStaticMeshComponent
---@field StaticMesh9 UStaticMeshComponent
---@field StaticMesh8 UStaticMeshComponent
---@field StaticMesh7 UStaticMeshComponent
---@field StaticMesh6 UStaticMeshComponent
---@field StaticMesh5 UStaticMeshComponent
---@field StaticMesh4 UStaticMeshComponent
---@field StaticMesh3 UStaticMeshComponent
---@field StaticMesh2 UStaticMeshComponent
---@field StaticMesh1 UStaticMeshComponent
---@field STCustomMesh UStaticMeshComponent
---@field InteractionPoint USceneComponent
---@field ShopDirection UArrowComponent
---@field DefaultSceneRoot USceneComponent
---@field EncounterId FString
---@field PointId FString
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