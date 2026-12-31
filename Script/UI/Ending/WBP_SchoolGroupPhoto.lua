-- 本文件遵循 EscapeX 项目的授权约定。
-- 校门毕业合影 HUD 控件：展示取景框、倒计时、P1~P4 头顶标牌、全部 8 个免费动作按钮及跳跃/下蹲操作。
-- 与医院版本不同，本控件取消 VIP 动作限制，单屏直接呈现全部 8 个动作以减少点击层级。

---@class WBP_SchoolGroupPhoto_C:UUserWidget
---@field Text_Title UTextBlock
---@field Text_Countdown UTextBlock
---@field PoseMenu UCanvasPanel
---@field Btn_Jump UButton
---@field Btn_Crouch UButton
--Edit Below--
local EndingConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local WBP_SchoolGroupPhoto = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 绑定 8 个免费合影动作与跳跃/下蹲回调；仅在客户端生效，重复绑定前会自动清理旧句柄。
-- 参数 callbacks 需提供 OnSelectPose(poseId)、OnJumpPressed()、OnJumpReleased()、OnCrouchClicked()。
function WBP_SchoolGroupPhoto:BindControls(pc, callbacks)
    if UGCGameSystem.IsServer() then return end
    self:UnbindControls()
    self.OwnerPC = pc
    self.Callbacks = callbacks or {}
    self.PoseHandlers = {}
    self.DisplayedPoseIds = {}

    local order = EndingConfig.GroupPhoto.PoseOrder or {}
    local poses = EndingConfig.GroupPhoto.Poses or {}
    for index = 1, 8 do
        local poseId = order[index]
        local pose = poseId and poses[poseId] or nil
        local button = self['PosePick' .. index]
        local label = self['PoseName' .. index]
        self.DisplayedPoseIds[index] = poseId
        if valid(button) then
            button:SetVisibility(pose and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
            if pose then
                local handler = function()
                    if not valid(self) then return end
                    Sfx.PlayLocal(self.OwnerPC, 'S_Tap')
                    if self.Callbacks and self.Callbacks.OnSelectPose then
                        self.Callbacks.OnSelectPose(poseId)
                    end
                end
                self.PoseHandlers[index] = handler
                button.OnClicked:Add(handler, self)
            end
        end
        if valid(label) and pose then
            label:SetText(pose.Label or '动作')
        end
    end

    if valid(self.Btn_Jump) then
        self.JumpPressedHandler = function()
            if valid(self) and self.Callbacks and self.Callbacks.OnJumpPressed then
                self.Callbacks.OnJumpPressed()
            end
        end
        self.JumpReleasedHandler = function()
            if valid(self) and self.Callbacks and self.Callbacks.OnJumpReleased then
                self.Callbacks.OnJumpReleased()
            end
        end
        self.Btn_Jump.OnPressed:Add(self.JumpPressedHandler, self)
        self.Btn_Jump.OnReleased:Add(self.JumpReleasedHandler, self)
    end

    if valid(self.Btn_Crouch) then
        self.CrouchClickedHandler = function()
            if not valid(self) then return end
            Sfx.PlayLocal(self.OwnerPC, 'S_Tap')
            if self.Callbacks and self.Callbacks.OnCrouchClicked then
                self.Callbacks.OnCrouchClicked()
            end
        end
        self.Btn_Crouch.OnClicked:Add(self.CrouchClickedHandler, self)
    end
end

-- 更新顶部合影标题文案，例如「毕业合影 · 全体到齐」。
function WBP_SchoolGroupPhoto:SetHeaderText(text)
    if valid(self.Text_Title) then
        self.Text_Title:SetText(tostring(text or ''))
    end
end

-- 更新中央倒计时数字；传入空字符串时隐藏文字内容。
function WBP_SchoolGroupPhoto:SetCountdownText(text)
    if valid(self.Text_Countdown) then
        self.Text_Countdown:SetText(tostring(text or ''))
    end
end

-- 隐藏所有 P1~P4 头顶标牌，用于初始化或快门落下前清屏。
function WBP_SchoolGroupPhoto:HideAllMarkers()
    for index = 1, 4 do
        local marker = self['PlayerMarker' .. index]
        if valid(marker) then
            marker:SetVisibility(ESlateVisibility.Collapsed)
        end
    end
end

-- 返回指定索引（1~4）对应的头顶标牌控件；越界或缺失返回 nil。
function WBP_SchoolGroupPhoto:GetPlayerMarker(index)
    local marker = self['PlayerMarker' .. tostring(index)]
    return valid(marker) and marker or nil
end

-- 解绑全部按钮委托，防止界面销毁或重新绑定后出现悬空回调。
function WBP_SchoolGroupPhoto:UnbindControls()
    if UGCGameSystem.IsServer() then return end
    if self.PoseHandlers then
        for index, handler in pairs(self.PoseHandlers) do
            local button = self['PosePick' .. index]
            if valid(button) and handler then
                button.OnClicked:Remove(handler, self)
            end
        end
    end
    if valid(self.Btn_Jump) then
        if self.JumpPressedHandler then self.Btn_Jump.OnPressed:Remove(self.JumpPressedHandler, self) end
        if self.JumpReleasedHandler then self.Btn_Jump.OnReleased:Remove(self.JumpReleasedHandler, self) end
    end
    if valid(self.Btn_Crouch) and self.CrouchClickedHandler then
        self.Btn_Crouch.OnClicked:Remove(self.CrouchClickedHandler, self)
    end
    self.PoseHandlers = nil
    self.JumpPressedHandler = nil
    self.JumpReleasedHandler = nil
    self.CrouchClickedHandler = nil
    self.Callbacks = nil
    self.OwnerPC = nil
end

-- 控件销毁时自动解绑所有输入委托。
function WBP_SchoolGroupPhoto:Destruct()
    self:UnbindControls()
end

return WBP_SchoolGroupPhoto
