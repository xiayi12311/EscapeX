---@class UGCGameState_C:BP_UGCGameState_C
--Edit Below--
UGCGameSystem.UGCRequire('Script.Common.ue_enum_custom')
local DeskOutcomeConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local InventoryPickup = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryPickup')
local UGCGameState = {
    ClassAirWallsRemoved = false,
    ClassroomSearchProgress = {Active=false,Count=0},
}

function UGCGameState:GetReplicatedProperties()
    return 'ClassAirWallsRemoved', 'ClassroomSearchProgress'
end

function UGCGameState:OnRep_ClassAirWallsRemoved()
    if not self.ClassAirWallsRemoved or self:HasAuthority() then return end
    local tag = DeskOutcomeConfig.TaggedActorRemovals.RemoveClassAirWalls.Tag
    local walls = UGCActorComponentUtility.GetAllActorsWithTag(self, tag) or {}
    local disabled = 0
    for _,wall in pairs(walls) do
        if KismetSystemLibrary.IsValid(wall) and wall.ApplyClassAirWallRemoval then
            wall:ApplyClassAirWallRemoval()
            disabled = disabled + 1
        end
    end
    ugcprint('[DeskSearch] Applied classroom wall removal on client count='..disabled)
end
function UGCGameState:ReceiveBeginPlay()
	self.IsOpenShovelAbility = true
	self.SuperClass.ReceiveBeginPlay(self)
    InventoryPickup.Bind(self)
end
-- function UGCGameState:ReceiveTick(DeltaTime)

-- end
function UGCGameState:ReceiveEndPlay(reason)
    InventoryPickup.Clear(self)
    self.SuperClass.ReceiveEndPlay(self,reason)
end
return UGCGameState;
