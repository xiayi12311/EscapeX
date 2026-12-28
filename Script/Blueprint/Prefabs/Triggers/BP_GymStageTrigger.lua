---@class BP_GymStageTrigger_C:AActor
---@field GoalMarker UWidgetComponent
---@field TriggerArea UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field bIsEndTrigger bool
---@field CutsceneSequence ULevelSequence
--Edit Below--
-- 本文件遵循 EscapeX 项目的授权约定。
-- 同一个盒体预制体可作体育馆阶段的开始或结束。每局一次的阶段推进由 GameState 持有，
-- 可选绑定的 CutsceneSequence 仅在进入该盒体的本地玩家客户端播放一次。
local GymStage = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymStage')
local Trigger = {}

-- 判断 UE 对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出带模块前缀的诊断日志，便于排查本地过场配置或创建失败问题。
local function log(message)
    ugcprint('[GymStageTrigger] ' .. tostring(message))
end

-- 校验服务端重叠对象是否为仍存活且未退局的有效玩家 Pawn（仅服务端可调用 UGCPlayerStateSystem）。
local function isValidServerPlayerPawn(pawn)
    if not valid(pawn) then return false end
    local ok, playerKey = pcall(UGCGameSystem.GetPlayerKeyByPlayerPawn, pawn)
    if not ok or type(playerKey) ~= 'number' or playerKey < 0 then return false end
    return UGCGameSystem.GetPlayerPawnByPlayerKey(playerKey) == pawn
        and UGCPlayerStateSystem.IsAlive(playerKey)
        and not UGCPlayerStateSystem.IsExit(playerKey)
end

-- 校验客户端重叠对象是否为当前本机存活玩家 Pawn。
-- 避免在客户端调用仅服务端可用的 UGCPlayerStateSystem 接口。
local function isLocalAlivePlayerPawn(pawn)
    local localPawn = UGCGameSystem.GetLocalPlayerPawn()
    if not valid(pawn) or not valid(localPawn) or pawn ~= localPawn then return false end
    local health = UGCAttributeSystem.GetGameAttributeValue(localPawn, 'Health')
    return type(health) == 'number' and health > 0
end

-- 停止并销毁本实例创建的本地序列播放器与临时 Actor，恢复玩家输入状态。
local function clearLocalSequence(self)
    if valid(self.LocalSequencePlayer) and self.LocalSequencePlayer:IsPlaying() then
        self.LocalSequencePlayer:Stop()
    end
    if valid(self.LocalSequenceActor) then
        self.LocalSequenceActor:K2_DestroyActor()
    end
    self.LocalSequencePlayer = nil
    self.LocalSequenceActor = nil
end

-- 序列自然播放结束时回收本地播放器资源。
function Trigger:OnLocalSequenceFinished()
    clearLocalSequence(self)
end

-- 尝试在进入盒体的本机玩家客户端播放一次绑定的 LevelSequence。
-- 未配置 CutsceneSequence 时静默跳过；终点盒要求体育馆阶段已启动（非 Idle）才允许播放。
local function tryPlayLocalSequence(self, pawn)
    if KismetSystemLibrary.IsDedicatedServer(self) or self.bLocalSequencePlayed then return end
    local sequence = self.CutsceneSequence
    if not valid(sequence) then return end

    local pc = UGCGameSystem.GetLocalPlayerController()
    if not valid(pc) or not isLocalAlivePlayerPawn(pawn) then return end

    -- 终点盒防止玩家绕路在体育馆阶段未开启时误触发；已开启或队友先到达后仍允许本机播放一次。
    if self.bIsEndTrigger then
        local gameState = UGCGameSystem.GetGameState()
        if not valid(gameState) or gameState.GymExplorationState == GymStage.State.Idle then
            return
        end
    end

    local playerClass = UE.LoadClass('/Script/LevelSequence.LevelSequencePlayer')
    local factory = valid(playerClass) and UGCObjectUtility.GetClassDefaultObject(playerClass)
    if not valid(factory) then
        log('ERROR: failed to load LevelSequencePlayer factory')
        return
    end

    clearLocalSequence(self)
    local player, actor = factory.CreateLevelSequencePlayer(pc, sequence, {
        LoopCount = 0,
        PlayRate = 1,
        StartTime = 0,
        bRestoreState = true,
        bDisableMovementInput = true,
        bDisableLookAtInput = true,
    }, nil)
    if not (valid(player) and valid(actor)) then
        if valid(actor) then actor:K2_DestroyActor() end
        log('ERROR: failed to create local LevelSequence player for ' .. tostring(KismetSystemLibrary.GetPathName(sequence)))
        return
    end

    -- 仅在播放器创建成功后锁定本实例单次播放标记，避免重复进出或同帧多组件重叠重播。
    self.bLocalSequencePlayed = true
    self.LocalSequencePlayer = player
    self.LocalSequenceActor = actor
    player.OnFinished:Add(self.OnLocalSequenceFinished, self)
    player:Play()
end

-- 服务端与客户端均监听盒体重叠：服务端推进全队阶段，客户端负责本机过场播放。
function Trigger:ReceiveBeginPlay()
    Trigger.SuperClass.ReceiveBeginPlay(self)
    self.bLocalSequencePlayed = false
    if valid(self.TriggerArea) then
        self.TriggerArea.OnComponentBeginOverlap:Add(self.OnPlayerEnter, self)
    else
        log('ERROR: TriggerArea component missing on ' .. tostring(KismetSystemLibrary.GetObjectName(self)))
    end
    GymStage.RefreshMarker(self, UGCGameSystem.GetGameState())
end

-- 处理玩家进入触发盒：先尝试触发本机过场，再由服务端推进共享体育馆阶段。
function Trigger:OnPlayerEnter(_, pawn)
    if not valid(pawn) then return end
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        tryPlayLocalSequence(self, pawn)
    end
    if UGCGameSystem.IsServer() and isValidServerPlayerPawn(pawn) then
        GymStage.Enter(self.bIsEndTrigger)
    end
end

-- 移除重叠监听并清理尚未结束的本地序列播放器，避免关卡卸载后残留输入锁。
function Trigger:ReceiveEndPlay(reason)
    if valid(self.TriggerArea) then
        self.TriggerArea.OnComponentBeginOverlap:Remove(self.OnPlayerEnter, self)
    end
    clearLocalSequence(self)
    Trigger.SuperClass.ReceiveEndPlay(self, reason)
end

return Trigger
