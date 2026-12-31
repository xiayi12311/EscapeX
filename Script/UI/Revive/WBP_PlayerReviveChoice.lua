-- 许可沿用 EscapeX 项目。绑定死亡选择控件，只呈现服务端会话状态。
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local Widget = {}

-- 连接 UMG 的两个按钮；不在 Lua 创建或定位控件。
function Widget:Construct()
    self:GetWidgetFromName('BuyButton').OnClicked:Add(self.OnBuy, self)
    self:GetWidgetFromName('GiveUpButton').OnClicked:Add(self.OnGiveUp, self)
end

-- 解除同一实例的委托，避免控件重建后重复提交。
function Widget:Destruct()
    self:GetWidgetFromName('BuyButton').OnClicked:Remove(self.OnBuy, self)
    self:GetWidgetFromName('GiveUpButton').OnClicked:Remove(self.OnGiveUp, self)
end

-- 根据截止时间与服务端阶段更新按钮和文字。
function Widget:Refresh()
    local remaining = math.max(0, math.ceil(self.Deadline - UGCGameSystem.GetServerTimeSec()))
    local choosing = self.RevivePhase == 'Choice'
    self:GetWidgetFromName('BuyButton'):SetIsEnabled(choosing and remaining > 0 and not self.Submitted)
    self:GetWidgetFromName('GiveUpButton'):SetIsEnabled(choosing and not self.Submitted)
    self:GetWidgetFromName('CountdownRow'):SetVisibility(
        choosing and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    self:GetWidgetFromName('CountdownText'):SetText(tostring(remaining))
end

-- 保存当前会话快照，只允许当前面板提交下一次操作。
function Widget:SetChoice(controller, id, phase, deadline, price, message)
    self.ReviveController, self.ReviveSession = controller, id
    self.RevivePhase, self.Deadline, self.Submitted = phase, deadline, false
    -- 价格取自服务端快照，币种图标由蓝图布局独立维护。
    self:GetWidgetFromName('ActionText'):SetText('复活 '..price)
    self:GetWidgetFromName('StatusText'):SetText(message ~= '' and message or '复活后优先回到队友身边继续游戏')
    self:Refresh()
end

-- 提交一个操作并锁定本地按钮；服务端状态到达后才解除锁定。
function Widget:Submit(action)
    if self.Submitted or self.RevivePhase ~= 'Choice' then return end
    Sfx.PlayLocal(self.ReviveController, 'S_Tap')
    self.Submitted = true
    self:Refresh()
    local controller = self.ReviveController
    UnrealNetwork.CallUnrealRPC(controller, controller, 'ServerPaidReviveChoose', self.ReviveSession, action)
end

-- 请求使用已有凭证或打开官方购买确认。
function Widget:OnBuy() self:Submit('Buy') end

-- 放弃本次死亡机会，不发起交易。
function Widget:OnGiveUp() self:Submit('GiveUp') end

return Widget
