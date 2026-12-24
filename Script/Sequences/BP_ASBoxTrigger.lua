-- 在服务端识别入场玩家，并通过广播协调各端的 Actor Sequence 切换。
---@class BP_ASBoxTrigger_C:UBoxComponent
---@field SequenceComponentName FString
---@field StopSequenceComponentName FString
---@field Enabled bool
local BP_ASBoxTrigger = {}
local GymChase = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')

-- 拒绝空引用和已销毁的 UObject，避免继续访问其成员。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 初始化每个触发盒的独立一次性状态，仅在有权威的实例注册重叠回调。
function BP_ASBoxTrigger:ReceiveBeginPlay()
    BP_ASBoxTrigger.SuperClass.ReceiveBeginPlay(self)
    self:SetIsReplicated(false)
    self.ASHasTriggered = false
    -- 复制的触发盒可能继承已关闭的重叠标志。先设置碰撞预设，再恢复标志，避免被预设覆盖。
    self:SetCollisionProfileName('Trigger')
    self.bGenerateOverlapEvents = true
    local owner = self:GetOwner()
    if not valid(owner) then return end
    local sequence = owner[self.SequenceComponentName]
    if not valid(sequence) or sequence.StartPlay == nil or sequence.StopPlay == nil then
        ugcprint('[ASBoxTrigger] Invalid Actor Sequence component: '..tostring(self.SequenceComponentName))
        return
    end
    self.ASTarget = sequence
    if owner:HasAuthority() then
        self.OnComponentBeginOverlap:Add(self.OnPlayerEnter, self)
    end
end

-- 验证入场者是玩家 Pawn，每个已启用的触发盒在本局只广播一次。
function BP_ASBoxTrigger:OnPlayerEnter(_, otherActor)
    local owner = self:GetOwner()
    if not valid(owner) or not owner:HasAuthority() then return end
    if not self.Enabled or self.ASHasTriggered or not valid(self.ASTarget) then return end
    if not valid(otherActor) then return end
    local ok, playerKey = pcall(UGCGameSystem.GetPlayerKeyByPlayerPawn, otherActor)
    if not ok or type(playerKey) ~= 'number' or playerKey < 0 then return end
    -- 先锁定重叠，再请求改变播放状态，避免组件变换引起的重入。
    self.ASHasTriggered = true
    local accepted = GymChase.RequestRunSequence(owner,self.SequenceComponentName)
    if accepted ~= nil then
        self.ASHasTriggered = accepted
        return
    end
    UnrealNetwork.CallUnrealRPC_Multicast(owner, 'MulticastRPC_PlaySequence',
        self.SequenceComponentName, self.StopSequenceComponentName or '')
end

-- 在各端先停止同一 Actor 上配置的旧序列，再从头播放本盒的目标序列。空配置只播放目标。
function BP_ASBoxTrigger.PlayOwnerSequence(owner, sequenceName, stopName)
    if not valid(owner) or type(sequenceName) ~= 'string' or sequenceName == '' then return end
    local target = owner[sequenceName]
    if not valid(target) or target.StartPlay == nil or target.StopPlay == nil then
        ugcprint('[ASBoxTrigger] Actor Sequence unavailable: '..sequenceName)
        return
    end

    if type(stopName) == 'string' and stopName ~= '' then
        local previousSequence = owner[stopName]
        if stopName == sequenceName or previousSequence == target then
            ugcprint('[ASBoxTrigger] Stop target is the playback target: '..stopName)
        elseif valid(previousSequence) and previousSequence.StopPlay ~= nil then
            previousSequence:StopPlay()
        else
            ugcprint('[ASBoxTrigger] Invalid stop Actor Sequence component: '..stopName)
        end
    end

    target:StopPlay()
    target:StartPlay(0, true)
end

-- 移除权威端的重叠回调并释放运行时序列引用。
function BP_ASBoxTrigger:ReceiveEndPlay(reason)
    local owner = self:GetOwner()
    if valid(owner) and owner:HasAuthority() then
        self.OnComponentBeginOverlap:Remove(self.OnPlayerEnter, self)
    end
    self.ASTarget = nil
    BP_ASBoxTrigger.SuperClass.ReceiveEndPlay(self, reason)
end

return BP_ASBoxTrigger
