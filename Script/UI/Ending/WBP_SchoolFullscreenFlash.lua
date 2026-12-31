-- 本文件遵循 EscapeX 项目的授权约定。
-- 合影快门全屏白闪控件，按余弦包络驱动单次亮起再平滑淡出，结束后自动停止定时器。

---@class WBP_SchoolFullscreenFlash_C:UUserWidget
---@field FlashImage UImage
---@field FlashDuration number
--Edit Below--
local WBP_SchoolFullscreenFlash = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 控件构建时归零透明度，避免首帧闪屏。
function WBP_SchoolFullscreenFlash:Construct()
    self:StopFlash()
end

-- 设置白闪所用贴图；传入空值时显式报错以暴露配置缺失。
function WBP_SchoolFullscreenFlash:SetFlashTexture(texture)
    assert(valid(texture), '[EndingFlash] SetFlashTexture requires a valid Texture2D')
    if valid(self.FlashImage) then
        self.FlashImage:SetBrushFromTexture(texture, false)
    end
end

-- 播放一次全屏白闪动效；duration 为正数秒值，省略时使用蓝图变量 FlashDuration。
function WBP_SchoolFullscreenFlash:PlayFlash(duration)
    local span = tonumber(duration) or tonumber(self.FlashDuration) or 0.22
    assert(span > 0 and span < math.huge, '[EndingFlash] PlayFlash duration must be finite positive')
    self:StopFlash()
    self.ActiveDuration = span
    self.StartTime = GameplayStatics.GetRealTimeSeconds(self)
    self.Playing = true
    self.FlashTimer = UGCTimerUtility.CreateLuaTimer(0, function()
        if not valid(self) or not valid(self.FlashImage) then
            self:StopFlash()
            return
        end
        local elapsed = GameplayStatics.GetRealTimeSeconds(self) - self.StartTime
        local phase = math.min(1, math.max(0, elapsed / self.ActiveDuration))
        -- 使用 0.5 - 0.5*cos(2πt) 在中点达到全白峰值并平滑回落至透明。
        self.FlashImage:SetOpacity(0.5 - 0.5 * math.cos(phase * 2 * math.pi))
        if phase >= 1 then
            self:StopFlash()
        end
    end, true, 'EscapeX.EndingFlash')
end

-- 立即停止白闪定时器并将画面透明度归零。
function WBP_SchoolFullscreenFlash:StopFlash()
    if self.FlashTimer then
        UGCTimerUtility.RemoveLuaTimer(self.FlashTimer)
        self.FlashTimer = nil
    end
    self.Playing = false
    if valid(self.FlashImage) then
        self.FlashImage:SetOpacity(0)
    end
end

-- 控件销毁时清理运行中的定时器。
function WBP_SchoolFullscreenFlash:Destruct()
    self:StopFlash()
end

return WBP_SchoolFullscreenFlash
