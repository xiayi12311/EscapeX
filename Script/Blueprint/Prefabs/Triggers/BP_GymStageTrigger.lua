-- 同一个盒体预制体可作体育馆阶段的开始或结束。每局一次的约束由 GameState 持有。
---@class BP_GymStageTrigger_C:AActor
---@field TriggerArea UBoxComponent
---@field GoalMarker UWidgetComponent
---@field bIsEndTrigger bool
local GymStage = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymStage')
local Trigger = {}

-- 只在服务端绑定重叠，同时以当前阶段初始化已进入世界的终点标记。
function Trigger:ReceiveBeginPlay()
    Trigger.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.TriggerArea.OnComponentBeginOverlap:Add(self.OnPlayerEnter, self)
    end
    GymStage.RefreshMarker(self, UGCGameSystem.GetGameState())
end

-- 仅接受仍存活且未退局的实际玩家 Pawn。网格和胶囊重复通知由共享状态去重。
function Trigger:OnPlayerEnter(_, pawn)
    if not UGCGameSystem.IsServer() or pawn == nil or not KismetSystemLibrary.IsValid(pawn) then return end
    local ok, playerKey = pcall(UGCGameSystem.GetPlayerKeyByPlayerPawn, pawn)
    if not ok or type(playerKey) ~= 'number' or playerKey < 0 then return end
    if UGCGameSystem.GetPlayerPawnByPlayerKey(playerKey) ~= pawn
        or not UGCPlayerStateSystem.IsAlive(playerKey) or UGCPlayerStateSystem.IsExit(playerKey) then return end
    GymStage.Enter(self.bIsEndTrigger)
end

-- 移除服务端重叠代理，避免关卡清理后仍收到回调。
function Trigger:ReceiveEndPlay(reason)
    if UGCGameSystem.IsServer() then
        self.TriggerArea.OnComponentBeginOverlap:Remove(self.OnPlayerEnter, self)
    end
    Trigger.SuperClass.ReceiveEndPlay(self, reason)
end

return Trigger
