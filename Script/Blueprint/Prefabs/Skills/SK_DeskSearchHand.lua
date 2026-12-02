---@class SK_DeskSearchHand_C:PESkillTemplate_Base_C
--Edit Below--
---@type SK_DeskSearchHand_C
local SK_DeskSearchHand = {}
 
function SK_DeskSearchHand:OnEnableSkill_BP()
    SK_DeskSearchHand.SuperClass.OnEnableSkill_BP(self)
end

function SK_DeskSearchHand:OnDisableSkill_BP()
    SK_DeskSearchHand.SuperClass.OnDisableSkill_BP(self)
end

function SK_DeskSearchHand:OnActivateSkill_BP()
    SK_DeskSearchHand.SuperClass.OnActivateSkill_BP(self)
end

function SK_DeskSearchHand:OnDeActivateSkill_BP()
    SK_DeskSearchHand.SuperClass.OnDeActivateSkill_BP(self)
end

function SK_DeskSearchHand:CanActivateSkill_BP()
    return SK_DeskSearchHand.SuperClass.CanActivateSkill_BP(self)
end

return SK_DeskSearchHand