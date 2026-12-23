---@class UGCGameState_C:BP_UGCGameState_C
--Edit Below--
UGCGameSystem.UGCRequire('Script.Common.ue_enum_custom')
local DeskOutcomeConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local InventoryPickup = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryPickup')
local GymStage = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymStage')
local Class2Gym = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.Class2Gym')
local GymChase = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')
local DefenseCatalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local UGCGameState = {
    ClassAirWallsRemoved = false,
    DefenseGateClosed = false,
    ClassroomSearchProgress = {Active=false,Count=0},
    GymExplorationState = GymStage.State.Idle,
    Class2GymProgress = {Phase='Idle'},
    GymChaseProgress = {Phase='Idle'},
}

function UGCGameState:GetReplicatedProperties()
    return 'ClassAirWallsRemoved', 'ClassroomSearchProgress', 'GymExplorationState', 'Class2GymProgress', 'GymChaseProgress', 'DefenseGateClosed'
end

-- 状态复制时同步本地玩家的体育馆阶段和已加载的世界终点标记。
function UGCGameState:OnRep_GymExplorationState()
    GymStage.Refresh(self)
    self:OnRep_Class2GymProgress()
end

-- 将全队过场时间轴与追逐提示交给本地控制器，专用服务器无需创建 HUD。
function UGCGameState:OnRep_Class2GymProgress()
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        Class2Gym.RefreshLocal(UGCGameSystem.GetLocalPlayerController(),self)
    end
end

-- 在本地同步体育馆追逐的过场和阶段提示，专用服务器只维护复制状态。
function UGCGameState:OnRep_GymChaseProgress()
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        GymChase.RefreshLocal(UGCGameSystem.GetLocalPlayerController(),self)
    end
end

-- 合并服务器与客户端的门状态。空气墙自身也会在 BeginPlay 读取状态，处理复制先到的情况。
function UGCGameState:OnRep_DefenseGateClosed()
    local walls = GameplayStatics.GetAllActorsWithTag(self, DefenseCatalog.DefenseGate.Tag, {})
    for _, wall in pairs(walls or {}) do
        if KismetSystemLibrary.IsValid(wall) and wall.ApplyDefenseGateState then
            wall:ApplyDefenseGateState(self.DefenseGateClosed)
        end
    end
end

-- 由服务端防守启动和显式重置调用，胜败均不改动锁门状态。
function UGCGameState:SetDefenseGateClosed(closed)
    if not self:HasAuthority() or self.DefenseGateClosed == closed then return end
    self.DefenseGateClosed = closed
    self:OnRep_DefenseGateClosed()
    self:ForceNetUpdate()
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
	self.SuperClass.ReceiveBeginPlay(self)
    InventoryPickup.Bind(self)
end
-- function UGCGameState:ReceiveTick(DeltaTime)

-- end
function UGCGameState:ReceiveEndPlay(reason)
    GymChase.Shutdown(self)
    self.SuperClass.ReceiveEndPlay(self,reason)
end
return UGCGameState;
