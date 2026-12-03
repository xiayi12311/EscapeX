---@class WBP_HTEnemyArrow_C:UUserWidget
---@field CanvasPanel_Arrow UCanvasPanel
---@field Image_Arrow UImage
---@field Image_RedOverlay UImage
---@field InScreenPnl UCanvasPanel
---@field OutScreenPnl UCanvasPanel
--Edit Below--
-- 班主任方向箭头，随目标方位旋转。读取 HTArrowState 解析的复制进度，
-- 用 WBP 中的对称裁剪槽显示红色填充，并在离场时清除音效与计时器。
local WBP_HTEnemyArrow = {}

local State = UGCGameSystem.UGCRequire("Script.UI.EnemyArrow.HTArrowState")
local Config = UGCGameSystem.UGCRequire("Script.UI.EnemyArrow.HTArrowConfig")

local TIER_ASSETS = {
    [State.WHITE] = "Asset/UI/Textures/T_EnemyArrow/ar_white.ar_white",
    [State.YELLOW] = "Asset/UI/Textures/T_EnemyArrow/ar_yellow.ar_yellow",
}

local TextureCache = {}
local ORBIT_MARGIN = 48
local DIRECTION_OFFSET_DEGREES = 90

-- 判断数值能否用于位置或时间计算。
local function finite(value)
    return type(value) == "number"
        and value == value
        and math.abs(value) < math.huge
end

-- 判断投影尺寸或二维向量是否可用。
local function validVector2(value)
    return value
        and finite(value.X)
        and finite(value.Y)
end

-- 根据平面分量计算带象限的方向角。
local function atan2(y, x)
    if x > 0 then
        return math.atan(y / x)
    elseif x < 0 and y >= 0 then
        return math.atan(y / x) + math.pi
    elseif x < 0 then
        return math.atan(y / x) - math.pi
    elseif y > 0 then
        return math.pi * 0.5
    elseif y < 0 then
        return -math.pi * 0.5
    end
    return 0
end

-- 加载并复用不同距离段的底色纹理。
local function loadTexture(tier)
    if TextureCache[tier] then
        return TextureCache[tier]
    end

    local relativePath = TIER_ASSETS[tier]
    if not relativePath then
        return nil
    end

    local fullPath = UGCGameSystem.GetUGCResourcesFullPath(relativePath)
    local texture = UGCObjectUtility.LoadObject(fullPath)
    if not texture then
        ugcprint("[HTArrow] Missing texture " .. tostring(fullPath))
        return nil
    end

    TextureCache[tier] = texture
    return texture
end

-- 替换底色贴图并沿用控件槽的尺寸。
local function setImageTexture(image, texture)
    if not image or not texture then
        return
    end
    image:SetBrushFromTexture(texture, false)
end

-- ****** 缩放裁剪槽而非贴图。两端各揭开一段，填满时由左槽显示完整红箭头。 ******
local function drawProgress(self)
    local fill = self.FillWidgets
    if not fill then return end
    local size = fill.Root.Slot:GetSize()
    if not validVector2(size) or size.X <= 0 or size.Y <= 0 then return end
    local progress = self.FillProgress
    if progress == fill.LastProgress and size.X == fill.Width and size.Y == fill.Height then return end
    if size.X ~= fill.Width or size.Y ~= fill.Height then
        fill.LeftImage.Slot:SetSize(size)
        fill.RightImage.Slot:SetSize(size)
        fill.Width, fill.Height = size.X, size.Y
    end
    local width = size.X * progress * 0.5
    fill.Left.Slot:SetSize({X = progress == 1 and size.X or width, Y = size.Y})
    fill.Right.Slot:SetSize({X = width, Y = size.Y})
    fill.Left:SetVisibility(progress > 0 and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    fill.Right:SetVisibility(progress > 0 and progress < 1 and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    fill.LastProgress = progress
end

-- 整组箭头和裁剪区域一起旋转。
local function setArrowTransform(self, angle)
    self.CanvasPanel_Arrow:SetRenderTransform({
        Translation = {X = 0, Y = 0},
        Scale = {X = 1, Y = 1},
        Shear = {X = 0, Y = 0},
        Angle = angle or 0,
    })
end

-- 更新距离底色和当前已显示的档位。
local function applyTier(self, tier)
    if not tier or tier == self.CurrentArrowTier then
        return
    end

    local texture = loadTexture(tier)
    if not texture then
        return
    end

    setImageTexture(self.Image_InScreenArrow, texture)
    setImageTexture(self.Image_Arrow, texture)
    self.CurrentArrowTier = tier
end

-- 取得挂载该指示的本地玩家角色。
local function getPlayer(self)
    return self:GetOwningPlayerPawn() or UGCGameSystem.GetLocalPlayerPawn()
end

-- 计算本地玩家到班主任的直线距离。
local function getDistanceToPlayer(self)
    local target = self:GetTargetActor()
    local player = getPlayer(self)
    if not target or not player then
        return nil
    end
    local targetLocation = target:K2_GetActorLocation()
    local playerLocation = player:K2_GetActorLocation()
    local dx = targetLocation.X - playerLocation.X
    local dy = targetLocation.Y - playerLocation.Y
    local dz = targetLocation.Z - playerLocation.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- 根据班主任方位更新环绕屏幕中心的箭头。
local function updateOrbitArrow(self)
    local player = getPlayer(self)
    local target = self:GetTargetActor()
    if not player or not target then
        self.OutScreenPnl:SetVisibility(1)
        return
    end

    self.InScreenPnl:SetVisibility(1)
    self.OutScreenPnl:SetVisibility(4)

    local rootGeometry = UGCWidgetUtility.GetWidgetGeometry(self)
    local rootLocalSize = UGCWidgetUtility.GetLocalSize(rootGeometry)
    if not validVector2(rootLocalSize)
        or rootLocalSize.X <= 0
        or rootLocalSize.Y <= 0 then
        return
    end

    local playerLocation = player:K2_GetActorLocation()
    local targetLocation = target:K2_GetActorLocation()
    local forward = player:GetActorForwardVector()
    local right = player:GetActorRightVector()

    local dx = targetLocation.X - playerLocation.X
    local dy = targetLocation.Y - playerLocation.Y
    local forwardDistance = dx * forward.X + dy * forward.Y
    local rightDistance = dx * right.X + dy * right.Y
    local bearing = atan2(rightDistance, forwardDistance)
    local outwardX = math.sin(bearing)
    local outwardY = -math.cos(bearing)

    local centerX = rootLocalSize.X * 0.5
    local centerY = rootLocalSize.Y * 0.5
    local orbitRadius = math.max(
        1,
        math.min(rootLocalSize.X, rootLocalSize.Y) * 0.5 - ORBIT_MARGIN
    )
    self.OutScreenPnl.Slot:SetPosition({
        X = centerX + outwardX * orbitRadius,
        Y = centerY + outwardY * orbitRadius,
    })

    local angle = math.deg(atan2(outwardY, outwardX)) + DIRECTION_OFFSET_DEGREES
    setArrowTransform(self, angle)
end

-- 从当前班主任的复制状态中取得本玩家的侦测数据。
local function localDetection(self)
    local target, player = self:GetTargetActor(), getPlayer(self)
    if not target or not player then return false, false, 0 end
    return State.detectionFor(target.HTCaptureState, UGCGameSystem.GetPlayerKeyByPlayerPawn(player))
end

-- 播放距离、发现或锁定对应的提示音。
local function playSound(self, name)
    local path = Config[name]
    if type(path) ~= 'string' or path == '' then return nil end
    if string.sub(path,1,1) ~= '/' then path = UGCGameSystem.GetUGCResourcesFullPath(path) end
    local event = UGCObjectUtility.LoadObject(path)
    if not event then
        if not self.SoundErrors then self.SoundErrors = {} end
        if not self.SoundErrors[name] then
            ugcprint('[HTArrow] Missing AkAudioEvent: '..path)
            self.SoundErrors[name] = true
        end
        return nil
    end
    return UGCSoundManagerSystem.PlaySound2D(event)
end

-- 停止正在播放的发现音并释放句柄。
local function stopDetectionSound(self)
    if self.DetectionSoundId and self.DetectionSoundId ~= 0 then
        UGCSoundManagerSystem.StopSoundByID(self.DetectionSoundId)
    end
    self.DetectionSoundId = nil
end

-- 离开侦测范围后缩回红色部分，画面推进时沿用最近的同步进度。
local function retreatProgress(self)
    local player = getPlayer(self)
    if not player then
        self.ProgressLastTime = nil
        return
    end
    local now = UGCGameSystem.GetTimeSeconds(player)
    local delta = self.ProgressLastTime and math.max(0, now - self.ProgressLastTime) or 0
    self.ProgressLastTime = now
    if not self.WasLocked and not self.WasDetecting and self.FillProgress > 0 then
        self.FillProgress = math.max(0, self.FillProgress - Config.ProgressRetreatPerSecond * delta)
        drawProgress(self)
    end
end

-- 绑定当前箭头所指的班主任。
function WBP_HTEnemyArrow:SetTargetActor(target)
    self.TargetActor = target
end

-- 取得当前箭头的目标。
function WBP_HTEnemyArrow:GetTargetActor()
    return self.TargetActor
end

-- 刷新方位、服务器侦测比例、底色和状态切换音效。
function WBP_HTEnemyArrow:Refresh()
    -- 演出或同步销毁可能先使目标失效，再执行怪物的 EndPlay。
    if not KismetSystemLibrary.IsValid(self.TargetActor) then
        self:RemoveFromParent()
        return
    end
    updateOrbitArrow(self)
    local distance = tonumber(getDistanceToPlayer(self))
    if not finite(distance) then
        stopDetectionSound(self)
        self.WasDetecting = false
        self.WasLocked = false
        return
    end

    local detected, locked, progress = localDetection(self)
    if detected ~= self.DebugDetected or locked ~= self.DebugLocked then
        ugcprint(string.format('[HTArrow] detection=%s locked=%s progress=%.3f',
            tostring(detected), tostring(locked), progress))
        self.DebugDetected = detected
        self.DebugLocked = locked
    end
    local baseTier = State.tierFor(distance, false)
    if locked and not self.WasLocked then playSound(self, 'LockSound') end
    if detected and not locked and not self.WasDetecting then
        self.DetectionSoundId = playSound(self, 'DetectionSound')
    elseif (not detected or locked) and self.WasDetecting then
        stopDetectionSound(self)
    end
    self.WasDetecting = detected and not locked
    self.WasLocked = locked
    if detected or locked then self.FillProgress = progress end
    drawProgress(self)
    local showDetectionColor = detected
        or locked
        or self.FillProgress > 0
    local visibleTier = showDetectionColor and State.YELLOW or baseTier
    applyTier(self, visibleTier)
    if visibleTier == State.WHITE and self.PreviousVisibleTier == nil then
        playSound(self, 'WhiteSound')
    elseif visibleTier == State.YELLOW and self.PreviousVisibleTier == State.WHITE then
        playSound(self, 'NearSound')
    end
    self.PreviousVisibleTier = visibleTier
end

-- 绑定 UMG 裁剪槽并启动方位刷新和退回动画。
function WBP_HTEnemyArrow:Construct()
    self.CurrentArrowTier = nil
    self.PreviousVisibleTier = nil
    self.FillProgress = 0
    local fill = {
        Root = self:GetWidgetFromName('ArrowProgress'),
        Left = self:GetWidgetFromName('LeftProgressClip'),
        Right = self:GetWidgetFromName('RightProgressClip'),
        LeftImage = self:GetWidgetFromName('Image_RedOverlay'),
        RightImage = self:GetWidgetFromName('Image_RedOverlayRight'),
    }
    if KismetSystemLibrary.IsValid(fill.Root) and KismetSystemLibrary.IsValid(fill.Left)
        and KismetSystemLibrary.IsValid(fill.Right) and KismetSystemLibrary.IsValid(fill.LeftImage)
        and KismetSystemLibrary.IsValid(fill.RightImage) then
        self.FillWidgets = fill
    else
        self.FillWidgets = nil
        ugcprint('[HTArrow] Missing progress clip or arrow image in WBP_HTEnemyArrow')
    end
    self.CanvasPanel_Arrow:SetRenderTransformPivot({X = 0.5, Y = 0.5})
    setArrowTransform(self, 0)
    self.InScreenPnl:SetVisibility(1)
    self.OutScreenPnl:SetVisibility(4)
    applyTier(self, State.WHITE)
    drawProgress(self)
    if not self.ArrowRefreshTimer then
        local timer
        timer = UGCTimerUtility.CreateLuaTimer(0.05, function()
            if not KismetSystemLibrary.IsValid(self) then
                UGCTimerUtility.RemoveLuaTimer(timer)
                return
            end
            self:Refresh()
        end, true)
        self.ArrowRefreshTimer = timer
    end
    if not self.ProgressRetreatTimer and self.FillWidgets then
        local timer
        timer = UGCTimerUtility.CreateLuaTimer(Config.ProgressRefreshInterval, function()
            if not KismetSystemLibrary.IsValid(self) then
                UGCTimerUtility.RemoveLuaTimer(timer)
                return
            end
            retreatProgress(self)
        end, true)
        self.ProgressRetreatTimer = timer
    end
end

-- 结束两条定时器、发现音和对目标的引用。
function WBP_HTEnemyArrow:Destruct()
    stopDetectionSound(self)
    if self.ArrowRefreshTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ArrowRefreshTimer)
        self.ArrowRefreshTimer = nil
    end
    if self.ProgressRetreatTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ProgressRetreatTimer)
        self.ProgressRetreatTimer = nil
    end
    self.FillWidgets = nil
    self.ProgressLastTime = nil
    self.TargetActor = nil
end

return WBP_HTEnemyArrow
