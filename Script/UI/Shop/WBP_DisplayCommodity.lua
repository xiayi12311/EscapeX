---@class WBP_DisplayCommodity_C:UUserWidget
---@field BuyButton UButton
---@field CommodityIcon UImage
---@field GoldIcon UImage
---@field HeadingRule UImage
--Edit Below--
---@class WBP_DisplayCommodity_C:UUserWidget
-- 许可沿用所属项目。购买面板只渲染当前焦点与交易状态。
local WBP_DisplayCommodity = {}

-- 注册触屏按钮。键盘交互通过现有准星交互层调用同一个购买入口。
function WBP_DisplayCommodity:Construct()
    self:GetWidgetFromName('BuyButton').OnClicked:Add(self.OnBuyClicked, self)
end

-- 移除按钮委托和本地回调，防止重复加入视口时注册多次。
function WBP_DisplayCommodity:Destruct()
    self:GetWidgetFromName('BuyButton').OnClicked:Remove(self.OnBuyClicked, self)
    self.BuyHandler = nil
end

-- 把点击交给当前聚焦上下文。
function WBP_DisplayCommodity:OnBuyClicked()
    if self.BuyHandler then self.BuyHandler() end
end

-- 显示新聚焦商品。空图标收起其插槽，标题可以占满整行。
function WBP_DisplayCommodity:SetCommodity(row)
    local name = tostring(row.Name):gsub('[\r\n]+', ' ')
    self:GetWidgetFromName('CommodityName'):SetText(name)
    self:GetWidgetFromName('CommodityNameEllipsis'):SetText(name)
    self:GetWidgetFromName('CommodityDescription'):SetText(tostring(row.Description or ''))
    local iconSlot = self:GetWidgetFromName('CommodityIconSize')
    if row.Icon then
        self:GetWidgetFromName('CommodityIcon'):SetBrushFromTexture(row.Icon, false)
    end
    iconSlot:SetVisibility(row.Icon and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    self.TitleWidthAtMinimum = nil
end

-- 根据当前布局在缩放标题和省略标题之间切换。最小字号由省略控件的字体设置决定。
function WBP_DisplayCommodity:UpdateCommodityNameLayout()
    local area = self:GetWidgetFromName('CommodityTitleArea')
    local width = UGCWidgetUtility.GetLocalSize(UGCWidgetUtility.GetWidgetGeometry(area)).X
    if width <= 0 then return end

    local title = self:GetWidgetFromName('CommodityName')
    local ellipsis = self:GetWidgetFromName('CommodityNameEllipsis')
    if self.TitleWidthAtMinimum == nil then
        title:ForceLayoutPrepass()
        self.TitleWidthAtMinimum = title:GetDesiredSize().X * ellipsis.Font.Size / title.Font.Size
    end
    local useEllipsis = width < self.TitleWidthAtMinimum
    if self.TitleUsesEllipsis ~= useEllipsis then
        self.TitleUsesEllipsis = useEllipsis
        local scale = self:GetWidgetFromName('CommodityTitleScale')
        scale:SetVisibility(useEllipsis and ESlateVisibility.Hidden or ESlateVisibility.HitTestInvisible)
        ellipsis:SetVisibility(useEllipsis and ESlateVisibility.HitTestInvisible or ESlateVisibility.Hidden)
    end
end

-- 按复制库存和当前请求状态更新面板中的价格、余量与可点击性。
function WBP_DisplayCommodity:SetPurchaseState(remaining, price, busy, message)
    local count = remaining == -1 and '不限量' or (remaining >= 0 and tostring(remaining) or '同步中…')
    self:GetWidgetFromName('RemainingSales'):SetText('剩余数量  '..count)
    self:GetWidgetFromName('BuyPrice'):SetText(tostring(price))
    self:GetWidgetFromName('BuyButton'):SetIsEnabled(not busy and (remaining == -1 or remaining > 0))
    local status = self:GetWidgetFromName('PurchaseStatus')
    status:SetText(message or '')
    status:SetVisibility(message and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end

return WBP_DisplayCommodity
