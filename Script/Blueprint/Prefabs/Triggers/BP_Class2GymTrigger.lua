---@class BP_Class2GymTrigger_C:AActor
---@field TeacherSpawnPoint UArrowComponent
---@field TriggerArea UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field bIsPassTrigger bool
---@field CutsceneSequence ULevelSequence
--Edit Below--
-- Class2GYM 的关卡盒体。一个实例开启过场，另一个实例逐人记录通过。
---@class BP_Class2GymTrigger_C:AActor
---@field TriggerArea UBoxComponent
---@field TeacherSpawnPoint UArrowComponent
---@field CutsceneSequence ULevelSequence
---@field bIsPassTrigger bool
local Class2Gym = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.Class2Gym')
local Trigger = {}

-- 仅服务器接收盒体重叠，客户端从 GameState 读取结果。
function Trigger:ReceiveBeginPlay()
    Trigger.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.TriggerArea.OnComponentBeginOverlap:Add(self.OnPlayerEnter,self)
    end
end

-- 只接受仍在局的有效玩家 Pawn。检测盒按 PlayerKey 去重。
function Trigger:OnPlayerEnter(_,pawn)
    if not UGCGameSystem.IsServer() or pawn==nil or not KismetSystemLibrary.IsValid(pawn) then return end
    local ok,key = pcall(UGCGameSystem.GetPlayerKeyByPlayerPawn,pawn)
    if not ok or type(key)~='number' or key<0 or UGCGameSystem.GetPlayerPawnByPlayerKey(key)~=pawn
        or not UGCPlayerStateSystem.IsAlive(key) or UGCPlayerStateSystem.IsExit(key) then return end
    if self.bIsPassTrigger then Class2Gym.Pass(key) else Class2Gym.Start(self) end
end

-- 解除服务器重叠监听，阶段自身的寿命由 GameMode 管理。
function Trigger:ReceiveEndPlay(reason)
    if UGCGameSystem.IsServer() then
        self.TriggerArea.OnComponentBeginOverlap:Remove(self.OnPlayerEnter,self)
    end
    Trigger.SuperClass.ReceiveEndPlay(self,reason)
end

return Trigger
