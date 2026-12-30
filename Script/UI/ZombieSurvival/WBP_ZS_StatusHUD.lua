-- 本文件遵循 EscapeX 项目的授权约定。
-- 守点与最终 Boss 双阶段共用屏幕 HUD：负责展示守点文本与顶部 Boss 血条及阶段名称。
local Widget = {}

-- 更新守点调试/状态文本。
function Widget:SetStatus(text)
    self.WaveStatus:SetText(text)
end

-- 更新顶部 Boss 血条比例与可选名称；percent 为 nil 时折叠整组 Boss 血条控件。
function Widget:SetBossHealth(percent, title)
    local visibility = percent ~= nil and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed
    if percent ~= nil then
        self.BossHealthBar:SetPercent(percent)
        if type(title) == 'string' and title ~= '' then
            self.BossName:SetText(title)
        end
    end
    self.BossName:SetVisibility(visibility)
    self.BossHealthBar:SetVisibility(visibility)
    self.BossHealthFrame:SetVisibility(visibility)
    self.BossHealthEmblem:SetVisibility(visibility)
end

return Widget
