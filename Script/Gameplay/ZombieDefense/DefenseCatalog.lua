-- 集中配置防守地图、点位玩法和个人金币初值。
local Config = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseConfig')
local targeting = {RepathSeconds = 0.6, WindowStopRadius = 5}
local Catalog = {
    Mode = Config,
    EncountersByMap = {ZombieTestMap = 'ZombieTest', UGCmap = 'DefenseMainTest'},
    StartingGold = 500,
    -- 板材物品仍用于掉落。补板价格由服务端和交互按钮共用。
    BoardItemId = 8310006,
    BoardInstallPrice = 15,
    SpawnRetrySeconds = 0.5,
    -- 官方喷射器使用燃气瓶弹药。赠送量按默认 50 发容量的两倍配置。
    FlamethrowerReward = {WeaponItemId = 831105004, FuelItemId = 831309001, FuelCount = 100, PickupRange = 210},
    BossEncounters = {
        DefenseMainTest = {
            Level = 'UGCmap',
            SpawnTag = 'EscapeX.DefenseBossSpawn',
            ClassPath = 'Asset/Blueprint/Prefabs/Monsters/TheHeadTeacherMutated.TheHeadTeacherMutated_C',
        },
    },
    Enemies = {NormalZombie = {
        ClassPath = 'Asset/Blueprint/Prefabs/Monsters/NormalZombie.NormalZombie_C',
        DeathEvent = 'NormalZombie.BPDie',
        BoardDropChance = 0.25,
        Placement = {SearchRadius=400,Rings=3,SamplesPerRing=8,Radius=34,HalfHeight=88,
            Spacing=10,GroundClearance=3,QueryExtent={X=40,Y=40,Z=200},ObjectTypes={0,1,2,3,4,7,12}},
    }},
    WindowQueue = {
        WaitOffsets = {-110, -220, -330}, RetreatOffset = 110,
        Clearance = 85, StopRadius = 15, ProjectionTolerance = 35, VerticalClearance = 140,
        ProgressDistance = 15, StallSeconds = 4, RetrySeconds = 3,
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
        DamagePerHit = 40, AttackRange = 200, ClimbSeconds = 2.5, MaxAttackers = 2,
        SwingInterval = 1.6,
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

return Catalog
