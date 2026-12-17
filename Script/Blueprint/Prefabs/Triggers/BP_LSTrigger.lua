-- 一次性 LS 触发盒：第一个有效玩家经过后，所有玩家本地播放配置的关卡序列。
---@class BP_LSTrigger_C:AActor
---@field TriggerArea UBoxComponent
---@field SequencePath FString
local Trigger = {}

-- 相对资源路径，运行期经 GetUGCResourcesFullPath 解析为完整对象路径。
local DEFAULT_SEQUENCE_PATH = 'Asset/Sequences/LS_Class2GYM.LS_Class2GYM'

-- 拒绝空引用和已销毁的 UObject，避免继续访问其成员。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 解析配置的序列路径；空配置回落到默认 LS，相对路径转完整路径。
local function resolveSequencePath(self)
    local path = self.SequencePath
    if type(path) ~= 'string' or path == '' then
        path = DEFAULT_SEQUENCE_PATH
    end
    if string.sub(path, 1, 1) ~= '/' then
        local ok, full = pcall(UGCGameSystem.GetUGCResourcesFullPath, path)
        if not ok or type(full) ~= 'string' or full == '' then
            ugcprint('[LSTrigger] cannot resolve sequence path: '..tostring(path))
            return nil
        end
        path = full
    end
    return path
end

-- 释放本端播放器与序列 Actor，恢复输入并清理状态。
local function clearLocal(self)
    if valid(self.LocalSequencePlayer) and self.LocalSequencePlayer:IsPlaying() then
        self.LocalSequencePlayer:Stop()
    end
    if valid(self.LocalSequenceActor) then self.LocalSequenceActor:K2_DestroyActor() end
    self.LocalSequencePlayer = nil
    self.LocalSequenceActor = nil
end

-- 序列自然播放结束时回收播放器。
function Trigger:OnSequenceFinished()
    clearLocal(self)
end

-- 仅在拥有本地玩家控制器的端创建播放器并播放。服务器与各客户端各自执行。
local function playLocal(self)
    local pc = UGCGameSystem.GetLocalPlayerController()
    if not valid(pc) then return end
    clearLocal(self)
    local sequencePath = resolveSequencePath(self)
    if not sequencePath then return end
    local sequence = UE.LoadObject(sequencePath)
    if not valid(sequence) then
        ugcprint('[LSTrigger] sequence not found: '..tostring(sequencePath))
        return
    end
    local playerClass = UE.LoadClass('/Script/LevelSequence.LevelSequencePlayer')
    local factory = valid(playerClass) and UGCObjectUtility.GetClassDefaultObject(playerClass)
    if not valid(factory) then
        ugcprint('[LSTrigger] failed to load LevelSequencePlayer factory')
        return
    end
    -- 不循环，结束恢复现场与输入；播放期间限制本地玩家的移动和视角输入。
    local player, actor = factory.CreateLevelSequencePlayer(pc, sequence, {
        LoopCount=0, PlayRate=1, StartTime=0, bRestoreState=true,
        bDisableMovementInput=true, bDisableLookAtInput=true,
    }, nil)
    if not (valid(player) and valid(actor)) then
        if valid(actor) then actor:K2_DestroyActor() end
        ugcprint('[LSTrigger] failed to create LevelSequence player: '..tostring(sequencePath))
        return
    end
    self.LocalSequencePlayer = player
    self.LocalSequenceActor = actor
    player.OnFinished:Add(self.OnSequenceFinished, self)
    player:Play()
end

-- 仅服务器监听盒体重叠；预设 Trigger 使盒子只与 Pawn 重叠。
function Trigger:ReceiveBeginPlay()
    Trigger.SuperClass.ReceiveBeginPlay(self)
    self.bHasTriggered = false
    if UGCGameSystem.IsServer() then
        self.TriggerArea:SetCollisionProfileName('Trigger')
        if not self.TriggerArea.bGenerateOverlapEvents then
            ugcprint('[LSTrigger] TriggerArea must enable Generate Overlap Events')
        end
        self.TriggerArea.OnComponentBeginOverlap:Add(self.OnPlayerEnter, self)
    end
end

-- 首个仍在局的有效玩家 Pawn 经过时锁定并广播一次；之后经过的玩家不再触发。
function Trigger:OnPlayerEnter(_, pawn)
    if not UGCGameSystem.IsServer() or self.bHasTriggered then return end
    if not valid(pawn) then return end
    local ok, key = pcall(UGCGameSystem.GetPlayerKeyByPlayerPawn, pawn)
    if not ok or type(key) ~= 'number' or key < 0
        or UGCGameSystem.GetPlayerPawnByPlayerKey(key) ~= pawn
        or not UGCPlayerStateSystem.IsAlive(key) or UGCPlayerStateSystem.IsExit(key) then
        return
    end
    self.bHasTriggered = true
    self.TriggerArea.OnComponentBeginOverlap:Remove(self.OnPlayerEnter, self)
    UnrealNetwork.CallUnrealRPC_Multicast(self, 'MulticastRPC_PlayLS')
    playLocal(self)
end

-- 广播只在本端无权威时接收；有权威的端在 OnPlayerEnter 后直接播放本地玩家。
function Trigger:MulticastRPC_PlayLS()
    if self:HasAuthority() then return end
    playLocal(self)
end

-- 解除服务器监听并释放本端播放器。
function Trigger:ReceiveEndPlay(reason)
    if UGCGameSystem.IsServer() and valid(self.TriggerArea) then
        self.TriggerArea.OnComponentBeginOverlap:Remove(self.OnPlayerEnter, self)
    end
    clearLocal(self)
    Trigger.SuperClass.ReceiveEndPlay(self, reason)
end

return Trigger
