---@class BP_ZS_StartPoint_C:AActor
---@field RewardLight UParticleSystemComponent
---@field FlamethrowerDisplay UStaticMeshComponent
---@field ChargeDisplay UWidgetComponent
---@field StartMesh UStaticMeshComponent
---@field InteractionPoint USceneComponent
---@field StartDirection UArrowComponent
---@field DefaultSceneRoot USceneComponent
---@field EncounterId FString
---@field PointId FString
---@field ModeConfigId FString
---@field Enabled bool
--Edit Below--
-- 守点启动点同步运行状态和 HUD 展示快照。
local Point = {DefenseStarted = false, DefenseStatusText = '', DefenseHUDState = {}, DefenseRewardState = {}}
-- 注册客户端需要的守点和展示状态。
function Point:GetReplicatedProperties()
    return 'DefenseStarted', 'DefenseStatusText', 'DefenseHUDState', 'DefenseRewardState'
end
-- 立即应用服务端阶段数据。启动标志和阶段快照可能按不同顺序抵达。
function Point:OnRep_DefenseHUDState()
    self:RefreshChargeDisplay()
    UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWaveHUD').Update()
end

function Point:OnRep_DefenseStarted()
    self:OnRep_DefenseHUDState()
end

-- 读取 WBP 中设定的填充尺寸。进度只改变填充宽度，轨道和圆角样式由 WBP 管理。
function Point:RefreshChargeDisplay()
    if KismetSystemLibrary.IsDedicatedServer(self) then return end
    local widget = self.ChargeDisplay:GetUserWidgetObject()
    if not widget then return end
    local fill = widget:GetWidgetFromName('ChargeFill')
    if not self.ChargeFillSize then self.ChargeFillSize = fill.Slot:GetSize() end
    local state = self.DefenseHUDState
    local fraction = state and state.Phase ~= 'Failed' and state.Percent or 0
    local width = self.ChargeFillSize.X * math.max(0, math.min(1, fraction))
    fill.Slot:SetSize({X = width, Y = self.ChargeFillSize.Y})
    fill:SetVisibility(width > 0 and ESlateVisibility.HitTestInvisible or ESlateVisibility.Hidden)
end

-- 在拥有画面的端应用已同步的装置信息。组件自带模型和粒子资产，迟加入也能恢复。
function Point:OnRep_DefenseRewardState()
    if KismetSystemLibrary.IsDedicatedServer(self) then return end
    local keys = self.DefenseRewardState.Keys
    local showing = keys ~= nil and #keys > 0
    if self.RewardVisible == showing then return end
    self.RewardVisible = showing
    self.FlamethrowerDisplay:SetVisibility(showing, false)
    self.RewardLight:SetVisibility(showing, false)
    if showing then self.RewardLight:Activate(true) else self.RewardLight:Deactivate() end
end

-- 同步奖励状态，供独立运行和联机主机即时更新箱顶表现。
function Point:SetDefenseRewardState(state)
    self.DefenseRewardState = state
    self:OnRep_DefenseRewardState()
end

-- 同步阶段快照，3D 面板与顶部 HUD 共用其中的充能进度。
function Point:SetDefenseHUDState(state)
    self.DefenseHUDState = state
    self:RefreshChargeDisplay()
end

-- 客户端生成装置后立即应用当前状态，覆盖迟加入时已有的进度和奖励。
function Point:ReceiveBeginPlay()
    Point.SuperClass.ReceiveBeginPlay(self)
    -- 世界空间显示组件不参与玩家、僵尸或武器碰撞。
    self.ChargeDisplay:SetCollisionEnabled(ECollisionEnabled.NoCollision)
    self.FlamethrowerDisplay:SetCollisionEnabled(ECollisionEnabled.NoCollision)
    self.RewardLight:SetCollisionEnabled(ECollisionEnabled.NoCollision)
    self:RefreshChargeDisplay()
    self:OnRep_DefenseRewardState()
end

return Point
