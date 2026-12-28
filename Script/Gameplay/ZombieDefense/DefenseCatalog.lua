-- 集中配置防守地图、点位玩法和个人金币初值。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseConfig')
local targeting = {RepathSeconds = 0.6, WindowStopRadius = 18}
local Catalog = {
    Mode = Config,
    EncountersByMap = {ZombieTestMap = 'ZombieTest', UGCmap = 'DefenseMainTest'},
    StartingGold = 200,
    DefenseGate = {Encounter = 'DefenseMainTest', Tag = 'EscapeX.DefenseGate'},
    -- 守点北侧出口窗在守点期间由独立空气墙封锁，守点成功后自动解除并清空该窗残留木板。
    DefenseExitGate = {Encounter = 'DefenseMainTest', Tag = 'EscapeX.DefenseExitGate', WindowName = 'DefenseWindow01'},
    PlaygroundBossGate = {Encounter = 'DefenseMainTest', Tag = 'EscapeX.PlaygroundBossGate'},
    -- 枪械由原生物品编号映射到实际伤害入口。榴弹配置为爆心伤害。
    WeaponDamage = {
        [831103001] = 120,
        [831107096] = 150,
    },
    -- 喷射器走循环持续技能，单次伤害取自扣血任务。
    FlamethrowerDamage = {
        DamagePerTick = 25,
        DamageSkillClass = '/Game/UGC/UGCGame/Weapon/MainWeapon/SkillShootWeapon/FireLauncher/BP_SKill_FireLauncher.BP_SKill_FireLauncher_C',
    },
    -- 补板价格由服务端和交互按钮共用。
    BoardInstallPrice = 15,
    SpawnRetrySeconds = 0.5,
    -- 保留官方燃气瓶弹药以兼容原生换弹；免占格配置位于 BP_UGCBackpack 的货币物品 ID 列表。
    FlamethrowerReward = {WeaponItemId = 831105004, FuelItemId = 831309001, FuelCount = 600, PickupRange = 210},
    BossEncounters = {
        DefenseMainTest = {
            Level = 'UGCmap',
            SpawnTag = 'EscapeX.DefenseBossSpawn',
            ClassPath = 'Asset/Blueprint/Prefabs/Monsters/TheHeadTeacherMutated.TheHeadTeacherMutated_C',
            PlaygroundGateTag = 'EscapeX.PlaygroundBossGate',
            Playground = {
                -- 玩家需越过 Cube_2 入口向操场内推进至少 80 cm，避免封门时卡进空气墙碰撞体。
                SafeInsetDistance = 80,
                -- 操场引导落点设在入口向内 350 cm，让流动箭头穿过门口指向操场内部。
                GuideInsetDistance = 350,
                -- 与 UGCmap 操场围栏 PlaygroundFence_001..076 范围保持一致。
                Bounds = {
                    MinX = 18050, MaxX = 23560,
                    MinY = 27600, MaxY = 37100,
                    MinZ = -100, MaxZ = 1000,
                },
            },
        },
    },
    Enemies = {NormalZombie = {
        ClassPath = 'Asset/Blueprint/Prefabs/Monsters/NormalZombie.NormalZombie_C',
        DeathEvent = 'NormalZombie.BPDie',
        Placement = {SearchRadius=400,Rings=3,SamplesPerRing=8,Radius=34,HalfHeight=88,
            Spacing=10,GroundClearance=3,QueryExtent={X=40,Y=40,Z=200},ObjectTypes={0,1,2,3,4,7,12}},
    }},
    -- 开口宽度以窗点实测值计算，搜索距离限制动作的横移与拉伸。
    Traversal = {
        EntryLockSeconds = 0.35, ApproachProjectionHeight = 48,
        -- 动作姿态比站立胶囊窄。起跳范围包含贴近入口时的群体避让距离。
        EntryApproachPadding = 28, EntryPoseHalfWidth = 24,
        LandingProjectionTolerance = 25, LandingSpacing = 8, LandingSideMargin = 12,
        LandingForwardOffsets = {0, 78},
    },
    BoardInstallCheckSeconds = 0.1,
    BoardAttackSkill = {
        ClassPath = 'Asset/Blueprint/Prefabs/Skills/ZS_BoardClaw.ZS_BoardClaw_C',
        Slot = 'Skill.Slot.Slot1',
    },
    BoardPresentation = {
        ClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_ZS_BoardVisual.BP_ZS_BoardVisual_C',
        AssetWidth = 178,
        InstallRollDegrees = 10,
        HealthOnAimSeconds = 0.5,
        HealthOnDamageSeconds = 2,
        Hit = {
            Effect = '/Game/Arts_Effect/ParticleSystems/Impacts/P_impact_Wood_01.P_impact_Wood_01',
            Sound = '/Game/WwiseEvent/Impact/Play_ImpactWood.Play_ImpactWood',
        },
        Break = {
            Effect = '/Game/Arts_Effect/ParticleSystems/build/WoodWall/p_broken_ST_Prop_WoodWall_01.P_broken_ST_Prop_WoodWall_01',
            Sound = '/Game/WwiseEvent/Survive/Build/Play_Wood_Explosion.Play_Wood_Explosion',
        },
    },
    BoardAssault = {
        DamagePerHit = 40, AttackRange = 125, AttackApproachDistance = 65, ClimbSeconds = 3.0, MaxAttackers = 2,
        SwingInterval = 1.6, SwingDamageDelay = 0.9,
    },
    Targeting = {ZombieTest = targeting, DefenseMainTest = targeting},
    Shops = {
        Prototype = {Range = 350},
        SpawnShop = {Range = 350, StandaloneLevel = 'UGCmap'},
    },
}

-- 按点位实际所在地图取得场次，未配置的地图无法启动防守。
function Catalog.EncounterFor(actor)
    return Catalog.EncountersByMap[UGCGameSystem.GetCurrentLevel(actor, true)]
end

-- Shared by the client prompt and server shop transactions.
function Catalog.CanUseShop(point, pawn)
    local box = point.ShopInteractionBox
    if not box or not KismetSystemLibrary.IsValid(box) then return false end
    local eye = pawn:K2_GetActorLocation()
    local center = box:K2_GetComponentLocation()
    local x, y, z = eye.X-center.X, eye.Y-center.Y, eye.Z-center.Z
    local extent = box:GetScaledBoxExtent()
    local function outside(axis, limit)
        return math.abs(x*axis.X + y*axis.Y + z*axis.Z) > limit
    end
    if outside(box:GetForwardVector(), extent.X) or outside(box:GetRightVector(), extent.Y)
        or outside(box:GetUpVector(), extent.Z) then return false end

    -- Keep the trace above the floor even when the anchor is at the root.
    eye.Z = eye.Z + pawn.BaseEyeHeight
    local target = point.InteractionPoint:K2_GetComponentLocation()
    target.Z = math.max(target.Z, point:K2_GetActorLocation().Z + 90)
    return not KismetSystemLibrary.LineTraceSingleForObjects(
        pawn, eye, target, {0,1}, false, {pawn,point}, 0, {}, true,
        {R=1,G=0,B=0,A=1}, {R=0,G=1,B=0,A=1}, 0)
end

return Catalog
