---@class TheHeadTeacher_C:BP_UGC_GenericMobPawn_Base_C
---@field EnemyArrow BP_EnemyArrowComponent_C
---@field SpeechBubble UWidgetComponent
---@field Widget UWidgetComponent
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
local Phase1Combat = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.BossPhase1Combat')
local BossConfig = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.BossDualPhaseConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local TheHeadTeacher = {}

-- 教室巡逻版班主任携带的非战斗组件，一阶段 Boss 模式下需按组件类型分别隐藏与停用碰撞。
local ClassroomVisibilityComponents = {
    'RedLightMesh',
    'SpotLight',
    'HTProximityArea',
    'Widget',
    'SpeechBubble',
    'EnemyArrow',
}
-- 仅对 UPrimitiveComponent 派生组件关闭碰撞，避免对 SpotLightComponent 等无碰撞组件读取 SetCollisionEnabled 产生报错。
local ClassroomCollisionComponents = {
    'RedLightMesh',
    'HTProximityArea',
    'Widget',
    'SpeechBubble',
}

-- 判断引擎对象引用当前是否有效。
local function validObj(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 在非专用服务器端停止当前正在播放的一阶段动态蒙太奇，避免死亡动画被默认槽位覆盖。
local function stopPhase1DynamicMontage(self)
    if KismetSystemLibrary.IsDedicatedServer(self) then return end
    local active = self.Phase1ActiveMontage
    self.Phase1ActiveMontage = nil
    if not validObj(self.Mesh) then return end
    local animInst = self.Mesh:GetAnimInstance()
    if validObj(animInst) and validObj(active) then
        animInst:Montage_Stop(0.1, active)
    end
end

-- 在非专用服务器端生成粒子特效；传入正数 lifetimeSeconds 时定时停止并销毁，防止烟雾长久滞留。
local function spawnLocalPhase1Effect(self, effectPath, location, scale, lifetimeSeconds)
    if KismetSystemLibrary.IsDedicatedServer(self) then return end
    if type(effectPath) ~= 'string' or effectPath == '' then return end
    local fxPath = effectPath
    if fxPath:sub(1, 1) ~= '/' then
        fxPath = UGCGameSystem.GetUGCResourcesFullPath(fxPath)
    end
    local emitter = UGCObjectUtility.LoadObject(fxPath)
    if not validObj(emitter) then
        ugcprint('[BossPhase1] ERROR: effect not found: ' .. tostring(fxPath))
        return
    end
    local s = tonumber(scale) or 1.0
    local loc = location or self:K2_GetActorLocation()
    local comp = GameplayStatics.SpawnEmitterAtLocation(
        self, emitter, loc, self:K2_GetActorRotation(), {X = s, Y = s, Z = s}, true
    )
    if validObj(comp) and type(lifetimeSeconds) == 'number' and lifetimeSeconds > 0 then
        UGCTimerUtility.CreateLuaTimer(lifetimeSeconds, function()
            if validObj(comp) then
                comp:Deactivate()
                comp:K2_DestroyComponent(comp)
            end
        end, false, 'EscapeX.BossPhaseTransitionVFX')
    end
end

-- 在非专用服务器端按路径加载并播放一阶段技能动画（AnimSequence 通过动态蒙太奇播到 DefaultSlot）与可选特效。
local function playLocalPhase1Action(self, animPath, playRate, effectPath, hasEffectLoc, ex, ey, ez)
    if KismetSystemLibrary.IsDedicatedServer(self) then return end
    if type(animPath) == 'string' and animPath ~= '' then
        local path = animPath
        if path:sub(1, 1) ~= '/' then
            path = UGCGameSystem.GetUGCResourcesFullPath(path)
        end
        local animObj = UGCObjectUtility.LoadObject(path)
        if not validObj(animObj) then
            ugcprint('[BossPhase1] ERROR: anim not found: ' .. tostring(path))
        else
            local rate = tonumber(playRate) or 1.0
            local montageClass = UE.LoadClass('/Script/Engine.AnimMontage')
            local objClass = GameplayStatics.GetObjectClass(animObj)
            if montageClass and objClass and KismetMathLibrary.ClassIsChildOf(objClass, montageClass) then
                UGCGenericCharacterSystem.PlayAnimMontage(self, animObj, rate)
                self.Phase1ActiveMontage = animObj
            else
                -- ABP_UGC_MobMainAnimInstance 主动画图仅监听 DefaultSlot；用动态蒙太奇直接播到该槽位。
                local animInst = validObj(self.Mesh) and self.Mesh:GetAnimInstance() or nil
                if validObj(animInst) then
                    local slotName = (BossConfig.Phase1 and BossConfig.Phase1.AnimSlotName) or 'DefaultSlot'
                    local blendIn = (BossConfig.Phase1 and BossConfig.Phase1.AnimBlendIn) or 0.12
                    local blendOut = (BossConfig.Phase1 and BossConfig.Phase1.AnimBlendOut) or 0.15
                    local dynMontage = animInst:PlaySlotAnimationAsDynamicMontage(
                        animObj, slotName, blendIn, blendOut, rate, 1, -1.0, 0.0
                    )
                    if validObj(dynMontage) then
                        self.Phase1ActiveMontage = dynMontage
                    else
                        ugcprint('[BossPhase1] ERROR: PlaySlotAnimationAsDynamicMontage failed: ' .. tostring(path))
                    end
                else
                    ugcprint('[BossPhase1] ERROR: AnimInstance unavailable on Mesh for: ' .. tostring(path))
                end
            end
        end
    end
    if type(effectPath) == 'string' and effectPath ~= '' then
        local loc = hasEffectLoc and {X = ex, Y = ey, Z = ez} or self:K2_GetActorLocation()
        spawnLocalPhase1Effect(self, effectPath, loc, 1.0, nil)
    end
end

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
    if self.BossPhase1Mode == true then
        if not KismetSystemLibrary.IsDedicatedServer(self) then
            stopPhase1DynamicMontage(self)
            if validObj(self.EnemyArrow) and self.EnemyArrow.StopArrow then
                self.EnemyArrow:StopArrow()
            end
            -- 一阶段血量清空时在客户端原地播放转阶段烟雾特效，并在配置时长后自动销毁。
            local transition = BossConfig.Transition
            if transition and type(transition.EffectPath) == 'string' and transition.EffectPath ~= '' then
                spawnLocalPhase1Effect(
                    self, transition.EffectPath, self:K2_GetActorLocation(),
                    transition.EffectScale or 1.0, transition.EffectLifetimeSeconds
                )
            end
        end
        if self:HasAuthority() then
            Phase1Combat.Stop(self)
            UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEngineAdapter').NotifyDeath(self, EventInstigator)
        else
            Footsteps.End(self)
        end
        return
    end
    if not KismetSystemLibrary.IsDedicatedServer(self) then self.EnemyArrow:StopArrow() end
    if self:HasAuthority() then
        -- 只有服务端才可以掉落
        self.UGCPresetCommonDropItemComponent:StartDrop(self, EventInstigator, {})
    else
        Footsteps.End(self)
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
-- 校验来自引擎或复制字段的数值。
local function finite(value)
    return type(value) == "number"
        and value == value
        and math.abs(value) < math.huge
end

-- 从服务端复制的 key:progress 列表中读取本玩家的侦测和锁定状态。
local function readArrowDetection(owner, player)
    local state = owner.HTCaptureState
    local playerKey = UGCGameSystem.GetPlayerKeyByPlayerPawn(player)
    if not state or not finite(playerKey) or playerKey < 0 then return false, false, 0 end
    if tonumber(state.VisionLockedKey) == playerKey then return false, true, 1 end
    for key, value in string.gmatch(state.VisionProgress or '', '([^:,]+):([^,]+)') do
        if tonumber(key) == playerKey then
            local progress = tonumber(value)
            if finite(progress) then return true, false, math.max(0, math.min(1, progress)) end
        end
    end
    return false, false, 0
end

-- Synced so the carried player's own client can attach its pawn locally; a
-- server-only attach does not move them on their screen (measured 2026-10-26).
TheHeadTeacher.HTCaptureState = {
    PlayerKey = -1, Stage = "None", Revision = 0,
    VisionSignature = "0", VisionPlayerKeys = "", VisionProgress = "", VisionLockedKey = -1,
}
TheHeadTeacher.CharacterSpeechState = {RowId='', Serial=0, StartedAt=0, ExpiresAt=0}
-- 复制标记：为 true 时切换为最终 Boss 一阶段战斗模式，屏蔽教室巡逻抓捕与头顶/箭头提示。
TheHeadTeacher.BossPhase1Mode = false

-- 将当前班主任实例切换为一阶段 Boss 表现：解除无敌并允许受击、开启对玩家阻挡碰撞、隐藏教室组件并关闭巡逻提示。
local function applyBossPhase1Mode(self)
    if self.BossPhase1Mode ~= true then return end
    self.bCanBeDamaged = true
    self.bInvincible = type(self.bInvincible) == 'number' and 0 or false
    -- 一阶段 Boss 开启对玩家胶囊体的实体阻挡碰撞（教室巡逻版保持忽略玩家以便巡逻与搬运）。
    if validObj(self.CapsuleComponent) then
        local pawnChannel = H.config(self, 'HTPawnChannel') or ECollisionChannel.ECC_Pawn
        local playerPawnChannel = H.config(self, 'HTPlayerPawnChannel') or ECollisionChannel.ECC_GameTraceChannel3
        self.CapsuleComponent:SetCollisionResponseToChannel(pawnChannel, ECollisionResponse.ECR_Block)
        self.CapsuleComponent:SetCollisionResponseToChannel(playerPawnChannel, ECollisionResponse.ECR_Block)
    end
    for _, name in ipairs(ClassroomVisibilityComponents) do
        local comp = self[name]
        if validObj(comp) and comp.SetVisibility then
            comp:SetVisibility(false, true)
        end
    end
    for _, name in ipairs(ClassroomCollisionComponents) do
        local comp = self[name]
        if validObj(comp) and comp.SetCollisionEnabled then
            comp:SetCollisionEnabled(0)
        end
    end
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        if validObj(self.EnemyArrow) and self.EnemyArrow.StopArrow then
            self.EnemyArrow:StopArrow()
        end
    end
    if self:HasAuthority() then
        self.HTDetectionEnabled = false
    else
        Speech.End(self)
        Footsteps.End(self)
        Presentation.End(self)
    end
end

-- 服务端入口：将操场生成的班主任实例启用为一阶段 Boss，并按操场包围盒启动三技能战斗状态机。
function TheHeadTeacher:EnableBossPhase1Mode(playgroundBounds)
    if not self:HasAuthority() then return false end
    self.BossPhase1Mode = true
    self.BossPlaygroundBounds = playgroundBounds
    applyBossPhase1Mode(self)
    self:ForceNetUpdate()
    return Phase1Combat.Start(self, playgroundBounds)
end

-- 服务端调用：向全体客户端广播一次一阶段技能动画与特效（监听服务器同步在本地播放）。
function TheHeadTeacher:BroadcastPhase1Action(montagePath, playRate, effectPath, effectLocation)
    if not self:HasAuthority() then return end
    local hasLoc = type(effectLocation) == 'table'
    local ex = hasLoc and (tonumber(effectLocation.X) or 0) or 0
    local ey = hasLoc and (tonumber(effectLocation.Y) or 0) or 0
    local ez = hasLoc and (tonumber(effectLocation.Z) or 0) or 0
    UnrealNetwork.CallUnrealRPC_Multicast(
        self, 'Multicast_PlayPhase1Action',
        montagePath or '', tonumber(playRate) or 1.0, effectPath or '', hasLoc, ex, ey, ez
    )
    playLocalPhase1Action(self, montagePath, playRate, effectPath, hasLoc, ex, ey, ez)
end

-- 远端客户端接收技能表现广播；权威端已在 BroadcastPhase1Action 中本地播放，跳过重复执行。
function TheHeadTeacher:Multicast_PlayPhase1Action(montagePath, playRate, effectPath, hasLoc, ex, ey, ez)
    if self:HasAuthority() then return end
    playLocalPhase1Action(self, montagePath, playRate, effectPath, hasLoc, ex, ey, ez)
end

-- 初始化可视组件，并处理客户端加入时已有的抓捕、对白或一阶段 Boss 模式状态。
function TheHeadTeacher:ReceiveBeginPlay()
    TheHeadTeacher.SuperClass.ReceiveBeginPlay(self)
    -- Both ends: a client-side copy that still blocks players would push the carried
    -- player around and would let a player body-block the monster in local prediction.
    -- 一阶段 Boss 模式下需保持对玩家实体阻挡碰撞，仅在教室巡逻版中忽略玩家碰撞。
    if self.BossPhase1Mode ~= true then
        H.ignorePlayers(self)
    end
    if self:HasAuthority() then
        -- This monster's head socket must remain current on the dedicated server.
        self.Mesh.MeshComponentUpdateFlag = 0
    end
    if self.BossPhase1Mode == true then
        applyBossPhase1Mode(self)
        return
    end
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        self.EnemyArrow:SetDetectionProvider(readArrowDetection)
    end
    H.setupCone(self)
    if not self:HasAuthority() and self.HTCaptureState then
        -- Late join: apply whatever the server already published for this monster.
        Presentation.Carrier(self, self.HTCaptureState)
    end
    if not self:HasAuthority() then
        Speech.Receive(self)
        Footsteps.Begin(self)
    end
end

-- 声明侦测、抓捕、当前对白及一阶段 Boss 模式的复制状态。
function TheHeadTeacher:GetReplicatedProperties()
    return "HTDetectionEnabled", "HTViewDistance", "HTViewFullAngle",
        "HTConePitch", "HTConeYaw", "HTConeRoll", "HTAttachSocket",
        "HTCarryOffsetX", "HTCarryOffsetY", "HTCarryOffsetZ",
        "HTCarryOffsetPitch", "HTCarryOffsetYaw", "HTCarryOffsetRoll",
        "HTCaptureState", "CharacterSpeechState", "BossPhase1Mode"
end

function TheHeadTeacher:OnRep_BossPhase1Mode()
    applyBossPhase1Mode(self)
end

function TheHeadTeacher:OnRep_HTViewDistance() if self.BossPhase1Mode ~= true then H.setupCone(self) end end
function TheHeadTeacher:OnRep_HTViewFullAngle() if self.BossPhase1Mode ~= true then H.setupCone(self) end end
function TheHeadTeacher:OnRep_HTConePitch() if self.BossPhase1Mode ~= true then H.setupCone(self) end end
function TheHeadTeacher:OnRep_HTConeYaw() if self.BossPhase1Mode ~= true then H.setupCone(self) end end
function TheHeadTeacher:OnRep_HTConeRoll() if self.BossPhase1Mode ~= true then H.setupCone(self) end end
function TheHeadTeacher:OnRep_HTAttachSocket() if self.BossPhase1Mode ~= true then H.setupCone(self) end end

-- Capture replaces the old damage settlement: the caught player is carried to a
-- prison post instead of being eliminated. Returns started, reason so the Catch
-- task can decide whether to stay Running (see BTT_HTCatch).
function TheHeadTeacher:HandleCaughtPlayer(Target, ChaseSequenceId, Controller)
    if not self:HasAuthority() then return false, 'NOT_AUTHORITY' end
    if self.BossPhase1Mode == true then return false, 'BOSS_PHASE1_MODE' end
    local started, reason = C.begin(self, Target)
    ugcprint("[HeadTeacher] Catch sequence="..tostring(ChaseSequenceId)..
        " started="..tostring(started).." result="..tostring(reason))
    return started, reason
end

function TheHeadTeacher:OnRep_HTCaptureState()
    if self:HasAuthority() or self.BossPhase1Mode == true then return end
    Presentation.Carrier(self, self.HTCaptureState)
end

-- 把服务端选定的台词交给本地头顶气泡。
function TheHeadTeacher:OnRep_CharacterSpeechState()
    if self.BossPhase1Mode == true then return end
    Speech.Receive(self)
end

-- 一阶段西服班主任 Boss 受击后向攻击者反馈命中音效（S_Hit）；教室巡逻形态不触发。
function TheHeadTeacher:PostTakeDamageEvent(Damage, EventInstigator)
    if self:HasAuthority() and self.BossPhase1Mode == true
        and type(Damage) == 'number' and Damage > 0 and EventInstigator then
        Sfx.PlayForPlayer(EventInstigator, 'S_Hit')
    end
end

-- 退场时在对应执行端收起提示、声音、抓捕及一阶段 Boss 战斗状态。
function TheHeadTeacher:ReceiveEndPlay(Reason)
    if self:HasAuthority() then
        if self.BossPhase1Mode == true then
            Phase1Combat.Stop(self)
        end
        -- Never leave a player attached to an actor that is going away.
        C.cancel(self, 'MONSTER_DESTROYED')
    else
        Speech.End(self)
        Footsteps.End(self)
        Presentation.End(self)
    end
    TheHeadTeacher.SuperClass.ReceiveEndPlay(self, Reason)
end

return TheHeadTeacher
