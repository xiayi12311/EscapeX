---@class NormalZombie_C:BP_UGC_GenericMobPawn_Base_C
---@field HitBox UCapsuleComponent
--Edit Below--
---@type NormalZombie_C
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local NormalZombie = {}

function NormalZombie:ReceiveBeginPlay()
    NormalZombie.SuperClass.ReceiveBeginPlay(self)
    if self:HasAuthority() then
        local GMState = UGCGameSystem.UGCRequire('Script.Gameplay.Debug.GMPlayerState')
        GMState.ConfigureZombieTargeting(self)
    end
end

-- function NormalZombie:ReceiveTick(DeltaTime)
--     NormalZombie.SuperClass.ReceiveTick(self, DeltaTime)
-- end

-- function NormalZombie:ReceiveEndPlay()
--     NormalZombie.SuperClass.ReceiveEndPlay(self) 
-- end

-- function NormalZombie:GetReplicatedProperties()
--     return
-- end

-- ---受击前置事件
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- function NormalZombie:PreTakeDamageEvent(Damage, EventInstigator, DamageCauser, DamageContext)
     
-- end

-- ---受击后置事件
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- function NormalZombie:PostTakeDamageEvent(Damage, EventInstigator, DamageCauser, DamageContext)
    
-- end

-- ---受击前置伤害修改
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- ---@return float 修改后的伤害值
-- function NormalZombie:PreOverrideDamage(Damage, EventInstigator, DamageCauser, DamageContext)
--     return Damage
-- end

-- ---受击后置伤害修改
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- ---@return float 修改后的伤害值
-- function NormalZombie:PostOverrideDamage(Damage, EventInstigator, DamageCauser, DamageContext)
--     return Damage
-- end

-- 受击后向造成伤害的玩家发送命中反馈音效（S_Hit 在客户端限频防连发爆音）。
function NormalZombie:PostTakeDamageEvent(Damage, EventInstigator)
    if self:HasAuthority() and type(Damage) == 'number' and Damage > 0 and EventInstigator then
        Sfx.PlayForPlayer(EventInstigator, 'S_Hit')
    end
end

---角色死亡事件
---生效范围：服务器&客户端
---@param Damage float 伤害值
---@param EventInstigator AController 伤害来源的Controller
---@param DamageCauser AActor 伤害来源
---@param FDamageEvent DamageEvent 伤害事件
---@param DamageTypeID int32 伤害类型
function NormalZombie:BPDie(KillingDamage, EventInstigator, DamageCauser, DamageEvent, DamageTypeID)
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        -- 伪人死亡消散定位音效（S_Kill 内置 0.18s 冷却合并群怪击杀）。
        Sfx.PlayAtLocation(self, 'S_Kill', self:K2_GetActorLocation())
    end
    if self:HasAuthority() then
        -- 只有服务端才可以掉落
        self.UGCPresetCommonDropItemComponent:StartDrop(self, EventInstigator, {})
        local DefenseEngine = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEngineAdapter')
        DefenseEngine.NotifyDeath(self, EventInstigator)
    end
end

-- ---状态进入事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 进入的状态
-- function NormalZombie:OnEnterTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnEnterTagState_BP: ' .. Tag)
-- end

-- ---状态退出事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 退出的状态
-- function NormalZombie:OnLeaveTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnLeaveTagState_BP: ' .. Tag)
-- end

-- ---状态打断事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 打断的状态
-- function NormalZombie:OnInterruptTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnInterruptTagState_BP' .. Tag)
-- end

-- ---行为树消息
-- ---生效范围：服务器
-- ---@param NotifyMsg string 消息
-- function NormalZombie:OnBehaviorNotify_BP(NotifyMsg)
--     ugcprint('OnBehaviorNotify_BP: ' .. NotifyMsg)
-- end

-- ---怪物的目标发生变化事件
-- ---生效范围：服务器&客户端
-- ---@param NewTarget AActor 新目标
-- ---@param OldTarget AActor 旧目标
-- function NormalZombie:OnTargetChange_BP(NewTarget, OldTarget)
    
-- end

return NormalZombie