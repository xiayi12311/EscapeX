-- 本文件遵循 EscapeX 项目的授权约定。
-- 通关结算界面的单行队员条目控件，展示队员编号、昵称、本机标识与逃脱状态。

---@class WBP_SchoolEndingPlayerRow_C:UUserWidget
---@field Text_Index UTextBlock
---@field Text_PlayerName UTextBlock
---@field Text_SelfTag UTextBlock
---@field Text_Status UTextBlock
--Edit Below--
local WBP_SchoolEndingPlayerRow = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 用服务端结算快照中的单名玩家数据填充该行显示。
-- 参数 index 为 1 基排序序号，row 包含 PlayerName 与 StatusText，isLocal 指示是否为本地玩家。
function WBP_SchoolEndingPlayerRow:InitRow(index, row, isLocal)
    row = row or {}
    if valid(self.Text_Index) then
        self.Text_Index:SetText('P' .. tostring(index or 1))
    end
    if valid(self.Text_PlayerName) then
        local name = row.PlayerName
        if type(name) ~= 'string' or name == '' then
            name = '同学 ' .. tostring(row.PlayerKey or index or 1)
        end
        self.Text_PlayerName:SetText(name)
    end
    if valid(self.Text_SelfTag) then
        self.Text_SelfTag:SetVisibility(isLocal and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    end
    if valid(self.Text_Status) then
        self.Text_Status:SetText(row.StatusText or '✓ 顺利逃脱')
    end
end

return WBP_SchoolEndingPlayerRow
