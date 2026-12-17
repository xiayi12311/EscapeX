-- 许可沿用 EscapeX 项目。共享交互按钮渲染文本和服务端进度，并把按下、抬起交给调用方。
local Button = {}

-- 缓存圆角进度层和输入委托，每次入场从零进度开始。
function Button:Construct()
    if self.Button_Interact then
        self.Button_Interact.OnPressed:Add(self.OnPressed, self)
        self.Button_Interact.OnReleased:Add(self.OnReleased, self)
    end
    self.HoldProgress = assert(self:GetWidgetFromName('HoldProgressSweep'), '[Interact] missing HoldProgressSweep')
    self:SetProgress(0)
end

-- 显示完整文案。换行和尺寸由 UMG 处理，重复扫描同一焦点时保留已有布局。
function Button:Configure(owner, label)
    self.InteractionOwner = owner
    if self.TextBlock_Label and self.CurrentLabel ~= label then
        self.TextBlock_Label:SetText(label)
        self.CurrentLabel = label
    end
end

-- 记录描边纹理中线的内距和半径，单位为纹理宽度的比例。
local outlineInset = 6 / 64
local outlineCornerRadius = 17 / 64

-- 将本地位置还原为以中心为原点的纹理坐标，抵消九宫格对直边的拉伸。
local function outlineUV(offset, extent, sourceExtent, margin)
    local halfExtent = extent * 0.5
    local cornerExtent = sourceExtent * margin
    local magnitude = math.abs(offset)
    local edgeDistance = halfExtent - magnitude
    local uv
    if edgeDistance <= cornerExtent then
        uv = 0.5 - edgeDistance / sourceExtent
    else
        uv = magnitude * (0.5 - margin) / (halfExtent - cornerExtent)
    end
    return offset < 0 and -uv or uv
end

-- 将按周长计的进度换算为材质角度，从下沿中央先向左走。后半圈与前半圈镜像。
local function sweepByLength(fraction, width, height, brush)
    if fraction >= 1 then return 1 end
    local imageWidth, imageHeight = brush.ImageSize.X, brush.ImageSize.Y
    local radius = math.min(imageWidth, imageHeight) * outlineCornerRadius
    local halfWidth = width * 0.5 - imageWidth * outlineInset
    local halfHeight = height * 0.5 - imageHeight * outlineInset
    local horizontal, vertical = halfWidth - radius, halfHeight - radius
    local quarterArc = math.pi * radius * 0.5
    local halfLength = 2 * (horizontal + vertical + quarterArc)
    local mirrored = fraction > 0.5
    local distance = (mirrored and 1 - fraction or fraction) * 2 * halfLength

    local x, y
    if distance <= horizontal then
        x, y = distance, halfHeight
    elseif distance <= horizontal + quarterArc then
        local radians = (distance - horizontal) / radius
        x, y = horizontal + radius * math.sin(radians), vertical + radius * math.cos(radians)
    elseif distance <= horizontal + quarterArc + 2 * vertical then
        x, y = halfWidth, horizontal + quarterArc + vertical - distance
    elseif distance <= halfLength - horizontal then
        local radians = (distance - horizontal - quarterArc - 2 * vertical) / radius
        x, y = horizontal + radius * math.cos(radians), -vertical - radius * math.sin(radians)
    else
        x, y = halfLength - distance, -halfHeight
    end

    local u = outlineUV(x, width, imageWidth, brush.Margin.Left)
    local v = outlineUV(y, height, imageHeight, brush.Margin.Top)
    local angle = math.pi * 0.5
    if v ~= 0 then
        angle = math.atan(u / math.abs(v))
        if v < 0 then angle = math.pi - angle end
    end
    local phase = angle / (2 * math.pi)
    return mirrored and 1 - phase or phase
end

-- 按已排版的轮廓长度显示进度；等待首帧布局时，下一次进度刷新会重新取尺寸。
function Button:UpdatePerimeterProgress()
    local perimeter = self.HoldProgress
    if not perimeter then return end
    local fraction = self.ProgressFraction or 0
    if self.AllowsProgress == false or fraction <= 0 then
        perimeter:SetVisibility(ESlateVisibility.Collapsed)
        return
    end

    self.ProgressSurface = self.ProgressSurface or assert(self:GetWidgetFromName('CanvasPanel_Content_Wrapper'))
    local size = SlateBlueprintLibrary.GetLocalSize(self.ProgressSurface:GetCachedGeometry())
    if size.X <= 0 or size.Y <= 0 then return end
    local sweep = assert(perimeter:GetDynamicMaterial(), '[Interact] missing perimeter sweep material')
    sweep:SetScalarParameterValue('Mask_Percent', sweepByLength(fraction, size.X, size.Y, perimeter:GetBrush()))
    if perimeter:GetVisibility() ~= ESlateVisibility.HitTestInvisible then
        perimeter:SetVisibility(ESlateVisibility.HitTestInvisible)
    end
end

-- 接收归一化的服务端进度，nil 表示没有正在推进的交互。
function Button:SetProgress(value)
    local fraction = math.max(0, math.min(1, value or 0))
    if self.ProgressFraction == 0 and fraction == 0 then return end
    self.ProgressFraction = fraction
    self:UpdatePerimeterProgress()
end

-- 推箱子等即时交互可以关闭进度，按压与释放仍沿用同一按钮。
function Button:SetProgressVisible(visible)
    if self.AllowsProgress == visible then return end
    self.AllowsProgress = visible
    self:UpdatePerimeterProgress()
end

-- 播放可选的按压缩放，再由当前持有者发起交互。
function Button:OnPressed()
    if self.PressedFeedback then self:SetRenderScale({X=0.9,Y=0.9}) end
    if self.InteractionOwner then self.InteractionOwner:OnSearchPressed() end
end

-- 恢复外观，并结束当前持有者的长按输入。
function Button:OnReleased()
    if self.PressedFeedback then self:SetRenderScale({X=1,Y=1}) end
    if self.InteractionOwner then self.InteractionOwner:OnSearchReleased() end
end

-- 销毁时释放委托与本次布局状态，允许同一个控件重新加入界面。
function Button:Destruct()
    if self.Button_Interact then
        self.Button_Interact.OnPressed:Remove(self.OnPressed, self)
        self.Button_Interact.OnReleased:Remove(self.OnReleased, self)
    end
    self.InteractionOwner = nil
    self.CurrentLabel = nil
    self.ProgressFraction = nil
    self.AllowsProgress = nil
    self.HoldProgress = nil
    self.ProgressSurface = nil
end

return Button
