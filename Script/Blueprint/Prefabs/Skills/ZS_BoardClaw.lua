---@class ZS_BoardClaw_C:PESkillTemplate_Base_C
--Edit Below--
---@type ZS_BoardClaw_C
local ZS_BoardClaw = {}

-- 技能时间轴到达挥爪命中帧时，消费本次服务端登记的回调。
function ZS_BoardClaw:OnBoardImpact()
    local impact = self.DefenseBoardImpact
    self.DefenseBoardImpact = nil
    if impact and self:IsActivating() then impact() end
end

function ZS_BoardClaw:OnEnableSkill_BP()
    ZS_BoardClaw.SuperClass.OnEnableSkill_BP(self)
end

function ZS_BoardClaw:OnDisableSkill_BP()
    ZS_BoardClaw.SuperClass.OnDisableSkill_BP(self)
end

function ZS_BoardClaw:OnActivateSkill_BP()
    ZS_BoardClaw.SuperClass.OnActivateSkill_BP(self)
end

function ZS_BoardClaw:OnDeActivateSkill_BP(reason)
    if self.DefenseBoardImpact and reason == EPESkillDeActivateReason.E_PESKILL_DeActivateReason_Normal then
        ugcprint('[EscapeX][WARN] ZS_BoardClaw finished without OnBoardImpact')
    end
    self.DefenseBoardImpact = nil
    ZS_BoardClaw.SuperClass.OnDeActivateSkill_BP(self, reason)
end

function ZS_BoardClaw:CanActivateSkill_BP()
    return ZS_BoardClaw.SuperClass.CanActivateSkill_BP(self)
end

return ZS_BoardClaw