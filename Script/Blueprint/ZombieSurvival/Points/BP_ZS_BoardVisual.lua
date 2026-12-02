---@class BP_ZS_BoardVisual_C:AActor
---@field RemoveSequence UActorSequenceComponent
---@field InstallSequence UActorSequenceComponent
---@field BoardCollision UBoxComponent
---@field BoardMesh UStaticMeshComponent
---@field BoardHealthWidget UWidgetComponent
---@field BoardHealthBackWidget UWidgetComponent
---@field BoardPivot USceneComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type BP_ZS_BoardVisual_C
local BP_ZS_BoardVisual = {}

local faces = {'BoardHealthWidget', 'BoardHealthBackWidget'}

function BP_ZS_BoardVisual:SetBoardHealth(fraction, maximum)
    self.HealthFraction, self.HealthMax = fraction, maximum
    for _, name in ipairs(faces) do
        local component = self[name]
        local widget = UE.IsValid(component) and component:GetUserWidgetObject()
        if widget then
            widget.BoardHealthFill:SetPercent(fraction)
            widget.BoardHealthValue:SetText(string.format('%d / %d', math.ceil(fraction * maximum - 0.000001), math.ceil(maximum)))
        end
    end
end

local function show(board, visible)
    for _, name in ipairs(faces) do
        if UE.IsValid(board[name]) then board[name]:SetVisibility(visible, false) end
    end
end

function BP_ZS_BoardVisual:ShowHealthFor(seconds)
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self)
    self.HealthVisibleUntil = math.max(self.HealthVisibleUntil or 0, now + seconds)
    if self.HealthTimer then return end
    show(self, true)
    if self.HealthFraction then self:SetBoardHealth(self.HealthFraction, self.HealthMax) end
    local function expire()
        if not UE.IsValid(self) then return end
        local remaining = self.HealthVisibleUntil - KismetSystemLibrary.GetGameTimeInSeconds(self)
        if remaining > 0 then
            self.HealthTimer = UGCGameSystem.SetTimer(self, expire, remaining, false)
        else
            self.HealthTimer = nil
            show(self, false)
        end
    end
    self.HealthTimer = UGCGameSystem.SetTimer(self, expire, seconds, false)
end

function BP_ZS_BoardVisual:ReceiveEndPlay(reason)
    if self.HealthTimer then UGCGameSystem.ClearTimer(self, self.HealthTimer) end
    BP_ZS_BoardVisual.SuperClass.ReceiveEndPlay(self, reason)
end

return BP_ZS_BoardVisual
