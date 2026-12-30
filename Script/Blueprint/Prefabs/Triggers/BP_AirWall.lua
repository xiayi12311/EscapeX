---@class BP_AirWall_C:AActor
---@field AirWallVisual UStaticMeshComponent
---@field AirWallCollision UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field FadeStartDistance float
---@field FullVisibleDistance float
---@field MaxAlphaIntensity float
--Edit Below--
local AirWall = {}
local DeskOutcomeConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local DefenseCatalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')

local Config = {
    UpdateInterval = 0.05,
    FadeInterpSpeed = 4,
    MaterialSlot = 0,
    OpacityParameter = 'Alpha_Intensity',
    -- 与引擎 IgnoreBullet 预设保持一致，确保枪械命中射线、子弹与投射物均可穿透空气墙。
    BulletIgnoreChannels = {
        ECollisionChannel.ECC_GameTraceChannel6,  -- Bullet
        ECollisionChannel.ECC_GameTraceChannel7,  -- PlayerApplyDamage
        ECollisionChannel.ECC_GameTraceChannel8,  -- BotApplyDamage
        ECollisionChannel.ECC_GameTraceChannel17, -- Projectile
    },
}

local function valid(o)
    return o ~= nil and KismetSystemLibrary.IsValid(o)
end

-- 显式令空气墙碰撞体忽略全部子弹与伤害检测通道，只保留对角色与怪物的阻挡。
local function ignoreBulletChannels(collision)
    if not valid(collision) then return end
    for _, channel in ipairs(Config.BulletIgnoreChannels) do
        collision:SetCollisionResponseToChannel(channel, ECollisionResponse.ECR_Ignore)
    end
end

local function setOpacity(wall, opacity)
    wall.CurrentOpacity = opacity
    if valid(wall.AirWallMaterial) then
        wall.AirWallMaterial:SetScalarParameterValue(Config.OpacityParameter, opacity)
    end
end

function AirWall:UpdateFade()
    if self.DefenseGateActive == false or not valid(self) or not valid(self.AirWallVisual) then return end
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not valid(pawn) then
        setOpacity(self, 0)
        return
    end

    local fadeStartDistance = self.FadeStartDistance
    local fullVisibleDistance = self.FullVisibleDistance
    if type(fadeStartDistance) ~= 'number'
        or type(fullVisibleDistance) ~= 'number'
        or fullVisibleDistance < 0
        or fadeStartDistance <= fullVisibleDistance then
        if not self.FadeStartDistanceError then
            self.FadeStartDistanceError = true
            ugcprint('[AirWall] ERROR: FadeStartDistance must be greater than FullVisibleDistance')
        end
        setOpacity(self, 0)
        return
    end

    local maximumOpacity = self.MaxAlphaIntensity
    if type(maximumOpacity) ~= 'number' or maximumOpacity ~= maximumOpacity
        or maximumOpacity < 0 or maximumOpacity == math.huge then
        if not self.MaxAlphaIntensityError then
            self.MaxAlphaIntensityError = true
            ugcprint('[AirWall] ERROR: MaxAlphaIntensity must be a finite non-negative number')
        end
        return
    end

    local distance = self:GetDistanceTo(pawn)
    local target = 0
    if distance <= fullVisibleDistance then
        target = maximumOpacity
    elseif distance < fadeStartDistance then
        local ratio = (fadeStartDistance - distance)
            / (fadeStartDistance - fullVisibleDistance)
        target = maximumOpacity * ratio
    end

    local blend = math.min(1, Config.UpdateInterval * Config.FadeInterpSpeed)
    setOpacity(self, (self.CurrentOpacity or 0) + (target - (self.CurrentOpacity or 0)) * blend)
end

function AirWall:ApplyClassAirWallRemoval()
    self:SetActorEnableCollision(false)
    self:SetActorHiddenInGame(true)
    if self.AirWallFadeTimer then
        UGCTimerUtility.RemoveLuaTimer(self.AirWallFadeTimer)
        self.AirWallFadeTimer = nil
    end
end

-- 同步防守墙的显示和碰撞。不修改教室空气墙的一次性移除流程。
function AirWall:ApplyDefenseGateState(closed)
    self.DefenseGateActive = closed == true
    self:SetActorEnableCollision(self.DefenseGateActive)
    self:SetActorHiddenInGame(not self.DefenseGateActive)
    setOpacity(self, 0)
end

-- 同步守点北侧出口窗空气墙的显示与碰撞，与防守大门共用渐显控制逻辑。
function AirWall:ApplyDefenseExitGateState(closed)
    self:ApplyDefenseGateState(closed)
end

-- 同步操场 Boss 入口空气墙的显示与碰撞，与防守大门共用同一渐显控制逻辑。
function AirWall:ApplyPlaygroundBossGateState(closed)
    self:ApplyDefenseGateState(closed)
end

function AirWall:ReceiveBeginPlay()
    AirWall.SuperClass.ReceiveBeginPlay(self)
    ignoreBulletChannels(self.AirWallCollision)
    if self:ActorHasTag(DefenseCatalog.DefenseGate.Tag) then
        local state = UGCGameSystem.GetGameState()
        self:ApplyDefenseGateState(valid(state) and state.DefenseGateClosed)
        if KismetSystemLibrary.IsDedicatedServer(self) then return end
    elseif DefenseCatalog.DefenseExitGate and self:ActorHasTag(DefenseCatalog.DefenseExitGate.Tag) then
        local state = UGCGameSystem.GetGameState()
        self:ApplyDefenseExitGateState(valid(state) and state.DefenseExitGateClosed)
        if KismetSystemLibrary.IsDedicatedServer(self) then return end
    elseif DefenseCatalog.PlaygroundBossGate and self:ActorHasTag(DefenseCatalog.PlaygroundBossGate.Tag) then
        local state = UGCGameSystem.GetGameState()
        self:ApplyPlaygroundBossGateState(valid(state) and state.PlaygroundBossGateClosed)
        if KismetSystemLibrary.IsDedicatedServer(self) then return end
    end
    local tag = DeskOutcomeConfig.TaggedActorRemovals.RemoveClassAirWalls.Tag
    if not self:HasAuthority() and self:ActorHasTag(tag) then
        local state = UGCGameSystem.GetGameState()
        if valid(state) and state.ClassAirWallsRemoved then
            self:ApplyClassAirWallRemoval()
            return
        end
    end
    self.CurrentOpacity = 0

    if not valid(self.AirWallVisual) then
        ugcprint('[AirWall] ERROR: AirWallVisual is missing')
        return
    end
    self.AirWallMaterial = self.AirWallVisual:CreateDynamicMaterialInstance(Config.MaterialSlot)
    if not valid(self.AirWallMaterial) then
        ugcprint('[AirWall] ERROR: translucent material instance is unavailable')
        return
    end

    setOpacity(self, 0)
    self.AirWallFadeTimer = UGCTimerUtility.CreateLuaTimer(
        Config.UpdateInterval, function() self:UpdateFade() end, true, 'EscapeX.AirWall.Fade')
end

function AirWall:ReceiveEndPlay(Reason)
    if self.AirWallFadeTimer then
        UGCTimerUtility.RemoveLuaTimer(self.AirWallFadeTimer)
        self.AirWallFadeTimer = nil
    end
    AirWall.SuperClass.ReceiveEndPlay(self, Reason)
end

return AirWall
