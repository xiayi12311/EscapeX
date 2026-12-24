---@class Run_C:AActor
---@field StaticMesh5 UStaticMeshComponent
---@field StaticMesh4 UStaticMeshComponent
---@field StaticMesh3 UStaticMeshComponent
---@field StaticMesh1 UStaticMeshComponent
---@field StaticMesh UStaticMeshComponent
---@field CG026_Racing_Dunzi UStaticMeshComponent
---@field Outside_Container_06 UStaticMeshComponent
---@field BP_ASBoxTrigger06 BP_ASBoxTrigger_C
---@field ActorSequence06 UActorSequenceComponent
---@field BP_ASBoxTrigger05 BP_ASBoxTrigger_C
---@field BP_ASBoxTrigger04 BP_ASBoxTrigger_C
---@field ActorSequence04 UActorSequenceComponent
---@field ActorSequence05 UActorSequenceComponent
---@field Run1Cube3 UStaticMeshComponent
---@field Run1Cube2 UStaticMeshComponent
---@field Run1SkeletalMesh USkeletalMeshComponent
---@field BP_ASBoxTrigger03 BP_ASBoxTrigger_C
---@field ActorSequence03 UActorSequenceComponent
---@field BP_ASBoxTrigger02 BP_ASBoxTrigger_C
---@field BP_ASBoxTrigger01 BP_ASBoxTrigger_C
---@field ActorSequence02 UActorSequenceComponent
---@field Cube1 UStaticMeshComponent
---@field Cube UStaticMeshComponent
---@field ActorSequence01 UActorSequenceComponent
---@field SkeletalMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Run_C
local BoxTrigger = require('Script.Sequences.BP_ASBoxTrigger')
local GymChase = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')
local Run = {}

function Run:MulticastRPC_PlaySequence(sequenceName, stopName)
    BoxTrigger.PlayOwnerSequence(self, sequenceName, stopName)
end
 
-- 补应用本实例加载前到达的追逐快照。
function Run:ReceiveBeginPlay()
    Run.SuperClass.ReceiveBeginPlay(self)
    GymChase.OnRunLoaded(self)
end

--[[
function Run:ReceiveTick(DeltaTime)
    Run.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function Run:ReceiveEndPlay()
    Run.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function Run:GetReplicatedProperties()
    return
end
--]]

--[[
function Run:GetAvailableServerRPCs()
    return
end
--]]

return Run
