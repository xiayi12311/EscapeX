-- 本文件遵循 EscapeX 项目的授权约定。
-- 把关卡中可编辑的起点或终点盒接到 GYMChase 服务端阶段。
---@class BP_GYMChaseTrigger_C:AActor
---@field TriggerArea UBoxComponent
---@field CutsceneSequence ULevelSequence
---@field bIsEndTrigger bool
local GymChase = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')
local Trigger = {}

-- 只有服务端监听重叠，触发结果由 GameState 同步给客户端。
function Trigger:ReceiveBeginPlay()
    Trigger.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.TriggerArea.OnComponentBeginOverlap:Add(self.OnPlayerEnter,self)
    end
end

-- 重叠对象可能是普通 Actor。只允许仍参赛的存活玩家 Pawn 推进共享阶段。
function Trigger:OnPlayerEnter(_, pawn)
    if not UGCGameSystem.IsServer() or pawn==nil or not KismetSystemLibrary.IsValid(pawn) then return end
    local ok,key = pcall(UGCGameSystem.GetPlayerKeyByPlayerPawn,pawn)
    if not ok or type(key)~='number' or key<0 or UGCGameSystem.GetPlayerPawnByPlayerKey(key)~=pawn
        or not UGCPlayerStateSystem.IsAlive(key) or UGCPlayerStateSystem.IsExit(key) then return end
    GymChase.Enter(self)
end

-- 解除盒体的服务端重叠监听。已经开始的过场由 GameState 负责结束。
function Trigger:ReceiveEndPlay(reason)
    if UGCGameSystem.IsServer() then
        self.TriggerArea.OnComponentBeginOverlap:Remove(self.OnPlayerEnter,self)
    end
    Trigger.SuperClass.ReceiveEndPlay(self,reason)
end

return Trigger
