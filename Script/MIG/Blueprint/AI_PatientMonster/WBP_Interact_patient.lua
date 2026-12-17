-- Shared interaction visuals; this widget never completes gameplay locally.
local Widget = {}

function Widget:Construct()
    if self.WBP_Interact_Left then self.WBP_Interact_Left:Configure(self, '搜索') end
    if self.WBP_Interact_Right then self.WBP_Interact_Right:SetVisibility(ESlateVisibility.Collapsed) end
    self:SetProgress(nil)
end

function Widget:SetRequestHandler(pressed, released)
    self.RequestHandler = pressed
    self.ReleaseHandler = released
end

function Widget:OnSearchPressed()
    if self.RequestHandler then self.RequestHandler() end
end

function Widget:OnSearchReleased()
    if self.ReleaseHandler then self.ReleaseHandler() end
end

function Widget:SetButtonVisible(visible)
    if self.WBP_Interact_Left then
        self.WBP_Interact_Left:SetVisibility(visible and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
    end
end

-- 允许推拉等即时交互使用相同按钮，同时隐藏长按读条。
function Widget:HideProgressVisuals()
    self.ProgressHidden = true
    self:SetProgress(nil)
end

-- 把服务端交互进度交给按钮。nil 表示清除这一轮读条。
function Widget:SetProgress(value)
    local button = self.WBP_Interact_Left
    if not button then return end
    button:SetProgressVisible(not self.ProgressHidden)
    button:SetProgress(self.ProgressHidden and 0 or value)
end

-- 按 DPI 和画布插槽布局投影世界锚点，供需要跟随物件的交互提示使用。
function Widget:SetWorldAnchor(controller, point)
    local ok, projected = WidgetLayoutLibrary.ProjectWorldLocationToWidgetPosition(controller, point)
    if not ok then return false end
    local slot = WidgetLayoutLibrary.SlotAsCanvasSlot(self.CP_CurrentActor)
    if not slot then return false end
    local scale = WidgetLayoutLibrary.GetViewportScale(controller)
    if not scale or scale <= 0 then return false end
    local size = WidgetLayoutLibrary.GetViewportSize(controller)
    local anchors, alignment, own = slot:GetAnchors(), slot:GetAlignment(), slot:GetSize()
    local width, height = size.X / scale, size.Y / scale
    local x = projected.X - anchors.Minimum.X * width - (0.5 - alignment.X) * own.X
    local y = projected.Y - anchors.Minimum.Y * height - (0.5 - alignment.Y) * own.Y
    if self.LastAnchorX and math.abs(x-self.LastAnchorX)<4 and math.abs(y-self.LastAnchorY)<4 then return true end
    slot:SetPosition(Vector2D.New(x, y))
    self.LastAnchorX,self.LastAnchorY=x,y
    return true
end

function Widget:ResetWorldAnchor()
    self.LastAnchorX,self.LastAnchorY=nil,nil
end

function Widget:Destruct()
    self.RequestHandler = nil
    self.ReleaseHandler = nil
end

return Widget
