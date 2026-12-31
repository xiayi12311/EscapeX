---@class UGCGameState_C:BP_UGCGameState_C
--Edit Below--
UGCGameSystem.UGCRequire('Script.Common.ue_enum_custom')
local DeskOutcomeConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local InventoryPickup = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryPickup')
local GymStage = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymStage')
local Class2Gym = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.Class2Gym')
local GymChase = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')
local DefenseCatalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local EndingClient = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingClient')
local UGCGameState = {
    ClassAirWallsRemoved = false,
    DefenseGateClosed = false,
    DefenseExitGateClosed = false,
    PlaygroundBossGateClosed = false,
    ClassroomSearchProgress = {Active=false,Count=0},
    GymExplorationState = GymStage.State.Idle,
    Class2GymProgress = {Phase='Idle'},
    GymChaseProgress = {Phase='Idle'},
    EndingState = {Phase='Idle'},
}

function UGCGameState:GetReplicatedProperties()
    return 'ClassAirWallsRemoved', 'ClassroomSearchProgress', 'GymExplorationState', 'Class2GymProgress', 'GymChaseProgress', 'DefenseGateClosed', 'DefenseExitGateClosed', 'PlaygroundBossGateClosed', 'EndingState'
end

-- 将服务端同步的校门结局状态转发至本地客户端控制器，专用服务器仅保存权威字段。
function UGCGameState:OnRep_EndingState()
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        EndingClient.RefreshFromGameState(UGCGameSystem.GetLocalPlayerController(), self)
    end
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

-- 同步守点北侧出口窗空气墙状态；迟加入客户端在空气墙 BeginPlay 时读取同一字段。
function UGCGameState:OnRep_DefenseExitGateClosed()
    local gate = DefenseCatalog.DefenseExitGate
    if not gate then return end
    local walls = GameplayStatics.GetAllActorsWithTag(self, gate.Tag, {})
    for _, wall in pairs(walls or {}) do
        if KismetSystemLibrary.IsValid(wall) and wall.ApplyDefenseExitGateState then
            wall:ApplyDefenseExitGateState(self.DefenseExitGateClosed)
        end
    end
end

-- 控制守点出口窗空气墙：守点启动时封锁，守点成功或 GM 重置时解除，失败保持封锁。
function UGCGameState:SetDefenseExitGateClosed(closed)
    if not self:HasAuthority() or self.DefenseExitGateClosed == closed then return end
    self.DefenseExitGateClosed = closed
    self:OnRep_DefenseExitGateClosed()
    self:ForceNetUpdate()
end

-- 同步操场 Boss 入口空气墙状态；迟加入客户端在空气墙 BeginPlay 时读取同一字段。
function UGCGameState:OnRep_PlaygroundBossGateClosed()
    local gate = DefenseCatalog.PlaygroundBossGate
    if not gate then return end
    local walls = GameplayStatics.GetAllActorsWithTag(self, gate.Tag, {})
    local firstWall = nil
    for _, wall in pairs(walls or {}) do
        if KismetSystemLibrary.IsValid(wall) and wall.ApplyPlaygroundBossGateState then
            wall:ApplyPlaygroundBossGateState(self.PlaygroundBossGateClosed)
            if not firstWall then firstWall = wall end
        end
    end
    -- 全员进入操场封锁铁门瞬间，在铁门位置定位播放金属铰链长响（S_Gate）。
    if self.PlaygroundBossGateClosed and not self.PlaygroundGateSfxPlayed
        and not KismetSystemLibrary.IsDedicatedServer(self) then
        self.PlaygroundGateSfxPlayed = true
        if firstWall then
            Sfx.PlayAtLocation(self, 'S_Gate', firstWall:K2_GetActorLocation())
        else
            Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), 'S_Gate')
        end
    elseif not self.PlaygroundBossGateClosed then
        self.PlaygroundGateSfxPlayed = false
    end
end

-- 由服务端在全员进入操场刷 Boss 时封锁入口，击败 Boss 后保持封锁，仅 GM 重置时恢复。
function UGCGameState:SetPlaygroundBossGateClosed(closed)
    if not self:HasAuthority() or self.PlaygroundBossGateClosed == closed then return end
    self.PlaygroundBossGateClosed = closed
    self:OnRep_PlaygroundBossGateClosed()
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
