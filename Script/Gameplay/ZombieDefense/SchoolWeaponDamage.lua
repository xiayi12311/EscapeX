-- 许可沿用 EscapeX 项目。本模块在服务器配置玩家枪械实例和喷射器的实际伤害任务。
local Damage = {}
local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local GunSlots = {'SWPS_MainShootWeapon1', 'SWPS_MainShootWeapon2', 'SWPS_SubShootWeapon'}

-- 从正式喷射技能查找唯一的扣血任务。以类型识别轨道任务，允许时间轴调整顺序。
local function findFlameDamageTask(skillClass)
    local cdo = UGCObjectUtility.GetClassDefaultObject(skillClass)
    if not UE.IsValid(cdo) then return nil end
    local damageClass = UE.LoadClass('/Script/ShadowTrackerExtra.PESkillTask_TakeDamage')
    local sequences = cdo.InnerSkillSequence
    local found
    for seqIndex = 1, sequences:Num() do
        local bindings = sequences:Get(seqIndex).MovieScene.ObjectBindings
        for bindingIndex = 1, bindings:Num() do
            local tracks = bindings:Get(bindingIndex).Tracks
            for trackIndex = 1, tracks:Num() do
                local sections = tracks:Get(trackIndex).Sections
                for sectionIndex = 1, sections:Num() do
                    local task = sections:Get(sectionIndex).Task
                    if UE.IsValid(task) and UE.IsA(task, damageClass) then
                        if found then return nil end
                        found = task
                    end
                end
            end
        end
    end
    return found
end

-- 在局内技能实例创建前设置每跳的基础伤害，避免技能沿用武器的无关弹道字段。
function Damage.BeginMatch(gameMode)
    if not gameMode:HasAuthority() or gameMode.SchoolFlameDamage then return end
    local config = Catalog.FlamethrowerDamage
    local skillClass = UE.LoadClass(config.DamageSkillClass)
    local task = UE.IsValid(skillClass) and findFlameDamageTask(skillClass)
    if not task or task.DamageValueWrapper.CalculatorType ~= 0 then
        ugcprint('[SchoolWeaponDamage] Cannot find the flamethrower constant damage task: '..config.DamageSkillClass)
        return
    end
    local original = task.DamageValueWrapper.Value
    task.DamageValueWrapper.Value = config.DamagePerTick
    if task.DamageValueWrapper.Value ~= config.DamagePerTick then
        ugcprint('[SchoolWeaponDamage] Failed to set flamethrower damage to '..config.DamagePerTick)
        return
    end
    gameMode.SchoolFlameDamage = {Task=task, Original=original, Applied=config.DamagePerTick}
end

-- 复原当前进程的模板值，使编辑器复用进程开下一局时能重新应用其项目配置。
function Damage.EndMatch(gameMode)
    local change = gameMode.SchoolFlameDamage
    if not change then return end
    gameMode.SchoolFlameDamage = nil
    local task = change.Task
    if UE.IsValid(task) and task.DamageValueWrapper.Value == change.Applied then
        task.DamageValueWrapper.Value = change.Original
    end
end

-- 按物品编号调整原生基础伤害。官方 M79 也从这个入口设置爆心伤害。
-- 武器在装备转换中可能已经销毁，此时无需再应用。
local function apply(_, weapon)
    if not UE.IsValid(weapon) then return end
    local item = weapon:GetItemDefineID()
    local balance = item and Catalog.WeaponDamage[item.TypeSpecificID]
    if balance then UGCGunSystem.SetBulletBaseDamage(weapon, balance) end
end

-- 在服务端武器创建完成后更新。先绑定事件再检查已有枪，覆盖初始装备和后续换枪。
function Damage.Bind(pawn)
    if not pawn:HasAuthority() or pawn.SchoolDamageWeaponManager then return end
    local manager = UGCWeaponManagerSystem.GetWeaponManagerComponent(pawn)
    if not UE.IsValid(manager) then
        ugcprint('[SchoolWeaponDamage] Weapon manager unavailable on player begin play')
        return
    end
    pawn.SchoolDamageWeaponManager = manager
    manager.OnPostGetWeaponDelegate:Add(apply, pawn)
    for _, slot in ipairs(GunSlots) do
        apply(pawn, UGCWeaponManagerSystem.GetWeaponBySlot(pawn, ESurviveWeaponPropSlot[slot]))
    end
end

-- 随 Pawn 释放绑定，避免重生后继续引用之前的玩家对象。
function Damage.Clear(pawn)
    local manager = pawn.SchoolDamageWeaponManager
    if UE.IsValid(manager) then manager.OnPostGetWeaponDelegate:Remove(apply, pawn) end
    pawn.SchoolDamageWeaponManager = nil
end

return Damage
