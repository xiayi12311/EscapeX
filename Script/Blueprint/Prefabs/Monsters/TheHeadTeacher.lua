---@class TheHeadTeacher_C:BP_UGC_GenericMobPawn_Base_C
---@field SpeechBubble UWidgetComponent
---@field Widget UWidgetComponent
---@field BP_PCWidgetCreateMgr BP_PCWidgetCreateMgr_C
---@field Hair UStaticMeshComponent
---@field Face UStaticMeshComponent
---@field Neck UStaticMeshComponent
---@field HTProximityArea USphereComponent
---@field SpotLight USpotLightComponent
---@field RedLightMesh UStaticMeshComponent
---@field HitBox UCapsuleComponent
---@field HTDetectionEnabled bool
---@field HTViewDistance float
---@field HTViewFullAngle float
---@field HTCatchDistance float
---@field HTCatchSanity float
---@field HTDetectionInterval float
---@field HTDetectionDelay float
---@field HTTargetBoundsHeightRatio float
---@field HTSightChannel int32
---@field HTAttachSocket FString
---@field HTSourceSocket FString
---@field HTConePitch float
---@field HTConeYaw float
---@field HTConeRoll float
---@field HTPatrolSpeed float
---@field HTChaseSpeed float
---@field HTMoveInterval float
---@field HTWaypointRadius float
---@field HTRouteTag FString
---@field HTRouteRefreshInterval float
---@field HTWaypointClass FString
---@field HTGroupClass FString
---@field HTCarrySocket FString
---@field HTPickupDuration float
---@field HTPutDownDuration float
---@field HTEscortSpeed float
---@field HTArriveRadius float
---@field HTEscortTimeout float
---@field HTImprisonDuration float
---@field HTStruggleInterval float
---@field HTDiagnosticInterval float
---@field HTDebug bool
---@field HTCarryOffsetX float
---@field HTCarryOffsetY float
---@field HTCarryOffsetZ float
---@field HTCarryOffsetPitch float
---@field HTCarryOffsetYaw float
---@field HTCarryOffsetRoll float
---@field HTFootstepSound UAkAudioEvent
---@field HTFootstepWalkDistance float
---@field HTFootstepRunDistance float
---@field SpeechProfile FString
---@field SpeechSocket FName
---@field SpeechViewDistance float
---@field SpeechTraceChannel int32
--Edit Below--
local Footsteps = UGCGameSystem.UGCRequire('Script.AI.HeadTeacher.HTFootsteps')
local TheHeadTeacher = {}
local destroyEnemyArrow

-- function TheHeadTeacher:ReceiveBeginPlay()
--     TheHeadTeacher.SuperClass.ReceiveBeginPlay(self)
-- end

-- function TheHeadTeacher:ReceiveTick(DeltaTime)
--     TheHeadTeacher.SuperClass.ReceiveTick(self, DeltaTime)
-- end

-- function TheHeadTeacher:ReceiveEndPlay()
--     TheHeadTeacher.SuperClass.ReceiveEndPlay(self) 
-- end

-- function TheHeadTeacher:GetReplicatedProperties()
--     return
-- end

-- ---受击前置事件
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- function TheHeadTeacher:PreTakeDamageEvent(Damage, EventInstigator, DamageCauser, DamageContext)
     
-- end

-- ---受击后置事件
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- function TheHeadTeacher:PostTakeDamageEvent(Damage, EventInstigator, DamageCauser, DamageContext)
    
-- end

-- ---受击前置伤害修改
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- ---@return float 修改后的伤害值
-- function TheHeadTeacher:PreOverrideDamage(Damage, EventInstigator, DamageCauser, DamageContext)
--     return Damage
-- end

-- ---受击后置伤害修改
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- ---@return float 修改后的伤害值
-- function TheHeadTeacher:PostOverrideDamage(Damage, EventInstigator, DamageCauser, DamageContext)
--     return Damage
-- end

---角色死亡事件
---生效范围：服务器&客户端
---@param Damage float 伤害值
---@param EventInstigator AController 伤害来源的Controller
---@param DamageCauser AActor 伤害来源
---@param FDamageEvent DamageEvent 伤害事件
---@param DamageTypeID int32 伤害类型
function TheHeadTeacher:BPDie(KillingDamage, EventInstigator, DamageCauser, DamageEvent, DamageTypeID)
    if self:HasAuthority() then
        -- 只有服务端才可以掉落
        self.UGCPresetCommonDropItemComponent:StartDrop(self, EventInstigator, {})
    else
        Footsteps.End(self)
        destroyEnemyArrow(self)
    end
end

-- ---状态进入事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 进入的状态
-- function TheHeadTeacher:OnEnterTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnEnterTagState_BP: ' .. Tag)
-- end

-- ---状态退出事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 退出的状态
-- function TheHeadTeacher:OnLeaveTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnLeaveTagState_BP: ' .. Tag)
-- end

-- ---状态打断事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 打断的状态
-- function TheHeadTeacher:OnInterruptTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnInterruptTagState_BP' .. Tag)
-- end

-- ---行为树消息
-- ---生效范围：服务器
-- ---@param NotifyMsg string 消息
-- function TheHeadTeacher:OnBehaviorNotify_BP(NotifyMsg)
--     ugcprint('OnBehaviorNotify_BP: ' .. NotifyMsg)
-- end

-- ---怪物的目标发生变化事件
-- ---生效范围：服务器&客户端
-- ---@param NewTarget AActor 新目标
-- ---@param OldTarget AActor 旧目标
-- function TheHeadTeacher:OnTargetChange_BP(NewTarget, OldTarget)
    
-- end

local H = UGCGameSystem.UGCRequire("Script.AI.HeadTeacher.HTCommon")
local C = UGCGameSystem.UGCRequire("Script.AI.HeadTeacher.HTCapture")
local Speech = UGCGameSystem.UGCRequire("Script.Gameplay.CharacterSpeech.CharacterSpeech")
local Presentation = UGCGameSystem.UGCRequire("Script.Gameplay.Capture.CapturePresentation")
local ArrowConfig = UGCGameSystem.UGCRequire("Script.UI.EnemyArrow.HTArrowConfig")

destroyEnemyArrow = function(owner)
    owner.EnemyArrowGeneration = (owner.EnemyArrowGeneration or 0) + 1
    owner.EnemyArrowCreatePending = false
    local widget = owner.EnemyArrowWidget
    owner.EnemyArrowWidget = nil
    if widget and KismetSystemLibrary.IsValid(widget) then
        widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(widget)
    end
end

local function createEnemyArrow(owner)
    if owner.EnemyArrowWidget or owner.EnemyArrowCreatePending then
        return
    end

    local generation = (owner.EnemyArrowGeneration or 0) + 1
    owner.EnemyArrowGeneration = generation
    owner.EnemyArrowCreatePending = true
    UGCWidgetUtility.CreateWidgetAsync(ArrowConfig.ClassPath, function(widget)
        if not KismetSystemLibrary.IsValid(owner)
            or owner.EnemyArrowGeneration ~= generation
            or owner.EnemyArrowWidget then
            if widget and KismetSystemLibrary.IsValid(widget) then
                UGCWidgetUtility.DestroyWidget(widget)
            end
            return
        end
        owner.EnemyArrowCreatePending = false
        if not widget or not KismetSystemLibrary.IsValid(widget) then
            return
        end
        owner.EnemyArrowWidget = widget
        widget:SetTargetActor(owner)
        widget:AddToViewport(20)
    end)
end

-- Synced so the carried player's own client can attach its pawn locally; a
-- server-only attach does not move them on their screen (measured 2026-10-26).
TheHeadTeacher.HTCaptureState = {
    PlayerKey = -1, Stage = "None", Revision = 0,
    VisionSignature = "0", VisionPlayerKeys = "", VisionProgress = "", VisionLockedKey = -1,
}
TheHeadTeacher.CharacterSpeechState = {RowId='', Serial=0, StartedAt=0, ExpiresAt=0}

-- 初始化可视组件，并处理客户端加入时已有的抓捕和对白状态。
function TheHeadTeacher:ReceiveBeginPlay()
    TheHeadTeacher.SuperClass.ReceiveBeginPlay(self)
    H.setupCone(self)
    -- Both ends: a client-side copy that still blocks players would push the carried
    -- player around and would let a player body-block the monster in local prediction.
    H.ignorePlayers(self)
    if self:HasAuthority() then
        -- This monster's head socket must remain current on the dedicated server.
        self.Mesh.MeshComponentUpdateFlag = 0
    elseif self.HTCaptureState then
        -- Late join: apply whatever the server already published for this monster.
        Presentation.Carrier(self, self.HTCaptureState)
    end
    if not self:HasAuthority() then
        Speech.Receive(self)
        Footsteps.Begin(self)
        createEnemyArrow(self)
    end
end

-- 声明侦测、抓捕和当前对白的复制状态。
function TheHeadTeacher:GetReplicatedProperties()
    return "HTDetectionEnabled", "HTViewDistance", "HTViewFullAngle",
        "HTConePitch", "HTConeYaw", "HTConeRoll", "HTAttachSocket",
        "HTCarryOffsetX", "HTCarryOffsetY", "HTCarryOffsetZ",
        "HTCarryOffsetPitch", "HTCarryOffsetYaw", "HTCarryOffsetRoll",
        "HTCaptureState", "CharacterSpeechState"
end

function TheHeadTeacher:OnRep_HTViewDistance() H.setupCone(self) end
function TheHeadTeacher:OnRep_HTViewFullAngle() H.setupCone(self) end
function TheHeadTeacher:OnRep_HTConePitch() H.setupCone(self) end
function TheHeadTeacher:OnRep_HTConeYaw() H.setupCone(self) end
function TheHeadTeacher:OnRep_HTConeRoll() H.setupCone(self) end
function TheHeadTeacher:OnRep_HTAttachSocket() H.setupCone(self) end

-- Capture replaces the old damage settlement: the caught player is carried to a
-- prison post instead of being eliminated. Returns started, reason so the Catch
-- task can decide whether to stay Running (see BTT_HTCatch).
function TheHeadTeacher:HandleCaughtPlayer(Target, ChaseSequenceId, Controller)
    if not self:HasAuthority() then return false, 'NOT_AUTHORITY' end
    local started, reason = C.begin(self, Target)
    ugcprint("[HeadTeacher] Catch sequence="..tostring(ChaseSequenceId)..
        " started="..tostring(started).." result="..tostring(reason))
    return started, reason
end

function TheHeadTeacher:OnRep_HTCaptureState()
    if self:HasAuthority() then return end
    Presentation.Carrier(self, self.HTCaptureState)
end

-- 把服务端选定的台词交给本地头顶气泡。
function TheHeadTeacher:OnRep_CharacterSpeechState()
    Speech.Receive(self)
end

-- 退场时在对应执行端收起提示、声音和抓捕状态。
function TheHeadTeacher:ReceiveEndPlay(Reason)
    if self:HasAuthority() then
        -- Never leave a player attached to an actor that is going away.
        C.cancel(self, 'MONSTER_DESTROYED')
    else
        Speech.End(self)
        destroyEnemyArrow(self)
        Footsteps.End(self)
        Presentation.End(self)
    end
    TheHeadTeacher.SuperClass.ReceiveEndPlay(self, Reason)
end

return TheHeadTeacher
