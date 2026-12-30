-- 本文件遵循 EscapeX 项目的授权约定。
-- 集中配置最终 Boss 双阶段（西服班主任 / 变异班主任）的全部可调参数与派生计算工具。
-- 逻辑模块只读取本配置表，不在战斗中散落硬编码数值；所有时长单位均为秒、距离为厘米。

local Config = {}

-- 玩家基准奔跑速度（cm/s），阶段移速按各自 SpeedRatio 换算。
Config.PlayerSprintSpeed = 600

-- 参战人数对应的 Boss 血量倍率：1~4 人查表，超过 4 人按每多 1 名玩家线性外推。
Config.PlayerCountHealthScale = { [1] = 1.0, [2] = 1.6, [3] = 2.2, [4] = 2.8 }
Config.PlayerCountHealthScaleStep = 0.6

-- 一阶段清空血量后的原地异变过渡配置。
Config.Transition = {
    DurationSeconds = 2.5,
    -- 一阶段死亡后延迟多久由服务端销毁尸体（秒）：留出客户端起烟同步窗口，烟雾升起即退场，避免拖到二阶段出现。
    Phase1DespawnDelaySeconds = 0.4,
    -- 转阶段烟雾特效（复用引擎内置烟雾弹粒子，按 EffectLifetimeSeconds 自动收尾避免长久遮挡视野）。
    EffectPath = '/Game/Arts_Effect/ParticleSystems/Grenade/P_Grenade_Smoke.P_Grenade_Smoke',
    EffectScale = 0.85,
    EffectLifetimeSeconds = 4.0,
    -- 预留可选 LevelSequence 路径，后续制作变身过场时直接挂载。
    TransitionSequence = nil,
}

-- 一阶段：西服班主任。由 BossPhase1Combat 以固定节拍驱动移动与三技能。
Config.Phase1 = {
    Title = '班主任',
    -- 复用 TheHeadTeacher 蓝图并通过 BossPhase1Mode 复制开关与教室巡逻形态完全隔离，
    -- 避免 UE 4.18 复制该蓝图时触发再生断言崩溃。
    ClassPath = 'Asset/Blueprint/Prefabs/Monsters/TheHeadTeacher.TheHeadTeacher_C',
    BaseHealth = 1500,
    SpeedRatio = 1.10,

    -- ABP_UGC_MobMainAnimInstance 主图仅消费 DefaultSlot；通过动态蒙太奇把 AnimSequence 播到该槽位。
    AnimSlotName = 'DefaultSlot',
    AnimBlendIn = 0.12,
    AnimBlendOut = 0.15,

    TickSeconds = 0.05,
    TargetRefreshSeconds = 0.2,
    RepathSeconds = 0.35,
    MoveStopRadius = 120,
    ChaseRange = 5000,

    Skills = {
        -- 挥击：近距离前方扇形伤害。
        Swipe = {
            MinRange = 0,
            MaxRange = 220,
            Cooldown = 1.8,
            Duration = 0.75,
            HitTime = 0.28,
            Radius = 250,
            HalfAngleDeg = 55,
            Damage = 18,
            AnimPath = '/Game/Arts_Timeliness/GameMode/TeamCompetition/CG010/Arts_Player/Animation/InfectedMan_02/Stand/MutantThin_Stand_Attack_1.MutantThin_Stand_Attack_1',
            PlayRate = 1.25,
        },
        -- 飞扑：中远距离蓄力后直线突进，沿途对每名玩家最多结算一次伤害。
        Pounce = {
            MinRange = 420,
            MaxRange = 1300,
            Cooldown = 6.5,
            WindupSeconds = 0.45,
            RushSeconds = 0.55,
            RecoverySeconds = 0.35,
            RushSpeed = 1350,
            HitRadius = 140,
            Damage = 25,
            -- 突进被障碍阻挡时，实际位移低于预期步长的该比例即提前进入收招停顿。
            BlockedProgressRatio = 0.2,
            WindupAnimPath = '/Game/Arts_Timeliness/GameMode/TeamCompetition/CG010/Arts_Player/Animation/InfectedMan_02/Stand/MutantThin_Stand_Skill.MutantThin_Stand_Skill',
            WindupPlayRate = 1.0,
            RushAnimPath = '/Game/Arts_Timeliness/GameMode/TeamCompetition/CG010/Arts_Player/Animation/InfectedMan_02/Stand/MutantThin_Stand_Attack_3.MutantThin_Stand_Attack_3',
            RushPlayRate = 1.1,
            -- 一阶段保持干净体术近战，不挂载违和粒子；后续如需专属预警特效可直接填路径。
            WindupEffectPath = nil,
        },
        -- 疯狂连击：多段扇形挥击后接圆形重砸，末尾保留明确收招输出窗口。
        FrenzyCombo = {
            MinRange = 0,
            MaxRange = 300,
            Cooldown = 8.0,
            RecoverySeconds = 0.95,
            TotalDuration = 2.67,
            Steps = {
                {
                    Start = 0.00, Hit = 0.28, Kind = 'Fan',
                    Radius = 260, HalfAngleDeg = 60, Damage = 15, LungeDistance = 70,
                    AnimPath = '/Game/Arts_Timeliness/GameMode/TeamCompetition/CG010/Arts_Player/Animation/InfectedMan_02/Stand/MutantThin_Stand_Attack_1.MutantThin_Stand_Attack_1',
                    PlayRate = 1.15,
                },
                {
                    Start = 0.62, Hit = 0.90, Kind = 'Fan',
                    Radius = 270, HalfAngleDeg = 60, Damage = 15, LungeDistance = 70,
                    AnimPath = '/Game/Arts_Timeliness/GameMode/TeamCompetition/CG010/Arts_Player/Animation/InfectedMan_02/Stand/MutantThin_Stand_Attack_2.MutantThin_Stand_Attack_2',
                    PlayRate = 1.15,
                },
                {
                    Start = 1.30, Hit = 1.72, Kind = 'Circle',
                    Radius = 360, Damage = 30, LungeDistance = 50,
                    AnimPath = '/Game/Arts_Timeliness/GameMode/TeamCompetition/CG010/Arts_Player/Animation/InfectedMan_02/Stand/MutantThin_Stand_Attack_3.MutantThin_Stand_Attack_3',
                    PlayRate = 1.0,
                    -- 保持纯动作表现，避免挂载二阶段毒液类违和粒子。
                    EffectPath = nil,
                },
            },
        },
    },
}

-- 二阶段：变异班主任。仅施放腐蚀毒雨并可召唤普通僵尸小怪。
Config.Phase2 = {
    Title = '变异班主任',
    ClassPath = 'Asset/Blueprint/Prefabs/Monsters/TheHeadTeacherMutated.TheHeadTeacherMutated_C',
    BaseHealth = 4500,
    SpeedRatio = 0.45,
    PoisonRainSummon = {
        EnemyClassPath = 'Asset/Blueprint/Prefabs/Monsters/NormalZombie.NormalZombie_C',
        CountPerProjectile = 1,
        MaxAliveSummons = 10,
        NavProjectExtent = { X = 250, Y = 250, Z = 400 },
        SpawnZOffset = 88,
        -- 召唤小怪仇恨重检间隔（秒）：原锁定玩家倒地/退局/隐身时自动切锁最近存活玩家。
        TargetRefreshSeconds = 1.0,
    },
}

-- 取得指定阶段配置并校验存在，避免拼写错误的阶段名静默得到 nil。
local function getPhase(phaseKey)
    local phase = Config[phaseKey]
    assert(type(phase) == 'table', '[BossDualPhaseConfig] unknown phase: ' .. tostring(phaseKey))
    return phase
end

-- 将参战人数规范为正整数且至少 1 人；非数字按 1 人处理。
local function normalizePlayerCount(playerCount)
    local count = tonumber(playerCount) or 1
    count = math.floor(count)
    if count < 1 then count = 1 end
    assert(count < math.huge, '[BossDualPhaseConfig] invalid player count: ' .. tostring(playerCount))
    return count
end

-- 根据参战人数返回血量倍率：1~4 人查表，超出查表上限后按每多 1 人线性增加。
local function healthScaleForCount(count)
    local scaleTable = Config.PlayerCountHealthScale
    assert(type(scaleTable) == 'table', '[BossDualPhaseConfig] missing PlayerCountHealthScale')
    local maxTabulated = nil
    for n in pairs(scaleTable) do
        if type(n) == 'number' and (maxTabulated == nil or n > maxTabulated) then
            maxTabulated = n
        end
    end
    assert(maxTabulated ~= nil, '[BossDualPhaseConfig] empty PlayerCountHealthScale')
    local scale
    if count <= maxTabulated then
        scale = scaleTable[count]
    else
        local step = Config.PlayerCountHealthScaleStep
        assert(type(step) == 'number' and step > 0, '[BossDualPhaseConfig] invalid PlayerCountHealthScaleStep')
        scale = scaleTable[maxTabulated] + (count - maxTabulated) * step
    end
    assert(type(scale) == 'number' and scale > 0 and scale < math.huge,
        '[BossDualPhaseConfig] invalid health scale for count=' .. tostring(count))
    return scale
end

-- 计算指定阶段在给定参战人数下的 Boss 最大生命值。
function Config.HealthForPhase(phaseKey, playerCount)
    local phase = getPhase(phaseKey)
    local base = phase.BaseHealth
    assert(type(base) == 'number' and base > 0 and base < math.huge,
        '[BossDualPhaseConfig] invalid BaseHealth for ' .. tostring(phaseKey))
    return base * healthScaleForCount(normalizePlayerCount(playerCount))
end

-- 计算指定阶段的移动速度（cm/s）：玩家奔跑速度基准 × 阶段速度比例。
function Config.SpeedForPhase(phaseKey)
    local phase = getPhase(phaseKey)
    local base = Config.PlayerSprintSpeed
    local ratio = phase.SpeedRatio
    assert(type(base) == 'number' and base > 0 and base < math.huge,
        '[BossDualPhaseConfig] invalid PlayerSprintSpeed')
    assert(type(ratio) == 'number' and ratio > 0 and ratio < math.huge,
        '[BossDualPhaseConfig] invalid SpeedRatio for ' .. tostring(phaseKey))
    return base * ratio
end

return Config
