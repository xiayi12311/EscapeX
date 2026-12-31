---@class BP_ZS_StartPoint_C:AActor
---@field RewardLight UParticleSystemComponent
---@field FlamethrowerDisplay UStaticMeshComponent
---@field ChargeDisplay UWidgetComponent
---@field StartMesh UStaticMeshComponent
---@field InteractionPoint USceneComponent
---@field StartDirection UArrowComponent
---@field DefaultSceneRoot USceneComponent
---@field Enabled bool
--Edit Below--
-- 守点启动点同步运行状态和 HUD 展示快照，并控制充能底噪（S_Charge）的启停。
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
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

-- 直接更新原生进度控件与上方状态文字，避免世界空间画布插槽尺寸受运行时适配影响。
function Point:RefreshChargeDisplay()
    local display = self.ChargeDisplay
    if KismetSystemLibrary.IsDedicatedServer(self) or not UE.IsValid(display) then return end
    local widget = display:GetUserWidgetObject()
    if not UE.IsValid(widget) then return end
    local state = self.DefenseHUDState
    local percent = state and state.Phase ~= 'Failed' and state.Percent or 0
    percent = math.max(0, math.min(1, percent))
    -- 仅在装置已启动且充能尚未达到 100% 时显示 3DUI 上方的「装置充能中」文字。
    local charging = self.DefenseStarted == true and state ~= nil
        and (state.Phase == 'Preparing' or state.Phase == 'Fighting')
        and percent < 1
    if self.ChargeWidget == widget and self.ChargePercent == percent and self.ChargeStatusShowing == charging then
        return
    end
    if self.ChargeWidget ~= widget then
        self.ChargeProgress = assert(widget:GetWidgetFromName('ChargeProgress'), '[ZombieDefense] 缺少 ChargeProgress')
        self.ChargeStatusText = assert(widget:GetWidgetFromName('ChargeStatusText'), '[ZombieDefense] 缺少 ChargeStatusText')
        self.ChargeWidget = widget
    end
    self.ChargeProgress:SetPercent(percent)
    self.ChargeStatusText:SetVisibility(charging and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Collapsed)
    display:RequestRedraw()
    self.ChargePercent = percent
    self.ChargeStatusShowing = charging
    -- 装置充能中挂在启动点上播放 S_Charge 循环底噪，充能满、失败或停止后立即关闭。
    local pc = UGCGameSystem.GetLocalPlayerController()
    local loopKey = 'DefenseCharge_' .. tostring(self)
    if charging and pc then
        Sfx.StartLoop(pc, loopKey, 'S_Charge', {AttachActor = self})
    elseif pc then
        Sfx.StopLoop(pc, loopKey)
    end
end

-- 仅用领取名单控制奖励光效；喷射器模型独立常驻。
function Point:OnRep_DefenseRewardState()
    if KismetSystemLibrary.IsDedicatedServer(self) then return end
    local keys = self.DefenseRewardState.Keys
    local showing = keys ~= nil and #keys > 0
    if self.RewardVisible == showing then return end
    self.RewardVisible = showing
    local light = self.RewardLight
    if UE.IsValid(light) then
        light:SetVisibility(showing, false)
        if showing then light:Activate(true) else light:Deactivate() end
    end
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
    -- 专用服务器会裁去部分纯表现组件。保留仍存在的组件的无碰撞约束。
    for _, name in ipairs({'ChargeDisplay', 'FlamethrowerDisplay', 'RewardLight'}) do
        local component = self[name]
        if UE.IsValid(component) then component:SetCollisionEnabled(ECollisionEnabled.NoCollision) end
    end
    if not KismetSystemLibrary.IsDedicatedServer(self) and UE.IsValid(self.FlamethrowerDisplay) then
        self.FlamethrowerDisplay:SetVisibility(true, false)
    end
    self:RefreshChargeDisplay()
    self:OnRep_DefenseRewardState()
end

-- 启动点销毁或关卡卸载时停止充能底噪循环，避免音效句柄残留。
function Point:ReceiveEndPlay(reason)
    if not KismetSystemLibrary.IsDedicatedServer(self) then
        local pc = UGCGameSystem.GetLocalPlayerController()
        if pc then Sfx.StopLoop(pc, 'DefenseCharge_' .. tostring(self)) end
    end
    Point.SuperClass.ReceiveEndPlay(self, reason)
end

return Point
