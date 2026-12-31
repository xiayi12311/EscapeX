-- 本文件遵循 EscapeX 项目的授权约定。
-- 集中配置全部 113 条音效（S_ClassBegin ~ S_Win）的资产路径、实测时长、播放方式、
-- 状态分级、限频/并发参数，以及课桌内容物、方向箭头和环境监测的可调配置。
--
-- 状态说明：
--   Active   已接入现有 Lua 玩法节点或已接管旧音频，运行时正常触发（73 条）
--   Native   沿用和平精英原生角色/武器/消耗品音效，Lua 层不叠播，开放 GM 试听（17 条）
--   Reserved 对应玩法、技能或校门结局尚未制作，预留标准入口并开放 GM 试听（23 条）
--
-- 运行时铁律：全部 113 个事件均为 UGC_Ambience_3D_Template（3D 模板），
-- 严禁调用 PlaySound2D，且严禁对 PlayerController 调用 StopSoundByActor。

local Config = {}

-- 通用默认播放与控制参数，支持集中调优而无需修改播放逻辑。
Config.Defaults = {
    EventPathPrefix = 'Asset/WwiseEvent/',
    -- 循环音提前续播重叠秒数，避免 6 秒循环音频在衔接处出现瞬时断音。
    LoopOverlapSeconds = 0.12,
    -- 最小循环续播周期（秒），防止异常短时长导致定时器高频空转。
    MinLoopIntervalSeconds = 0.50,
    -- 贴脸惊吓音播放后抑制任务更新提示音的避让窗口（秒）。
    HorrorSuppressTaskSeconds = 1.50,
}

-- 客户端状态与环境监测器（SfxMonitor）的可调参数。
Config.Monitor = {
    TickSeconds = 0.10,
    -- 冲刺后急促喘气（S_Breath）：持续高速奔跑满时长后降速停步触发。
    SprintSpeedThreshold = 460,
    SprintMinSeconds = 2.0,
    BreathStopSpeedThreshold = 220,
    -- 高处下落风声（S_Fall）：连续下落时长与竖直下坠速度阈值（cm/s）。
    FallMinSeconds = 0.45,
    FallMinDownSpeed = 350,
    -- 首次看黑板粉笔声（S_Chalk）：注视距离（cm）与视线点积阈值。
    BlackboardClassPath = 'Asset/Blueprint/Prefabs/Items/object/Blackboard.Blackboard_C',
    BlackboardViewDistance = 550,
    BlackboardViewDot = 0.75,
    -- 保安室伪人声场（S_Mob / S_MobStep）采样参数。
    ZombieClassPath = 'Asset/Blueprint/Prefabs/Monsters/NormalZombie.NormalZombie_C',
    ZombieSampleInterval = 0.25,
    ZombieHearDistance = 2200,
    ZombieGroanMinInterval = 3.0,
    ZombieGroanMaxInterval = 5.5,
    ZombieStepStride = 110,
    ZombieMaxTrackedWalkers = 4,
    -- 二阶段变异班主任脚步（S_Giant）采样参数。
    MutatedBossClassPath = 'Asset/Blueprint/Prefabs/Monsters/TheHeadTeacherMutated.TheHeadTeacherMutated_C',
    GiantStepStride = 165,
    GiantMinMove = 2.0,
    -- 班主任硬底鞋（S_Heel）三步周期步距倍率，体现两重一轻节奏。
    HeelStridePattern = {0.92, 0.92, 1.16},
    -- 走廊第一/二窗过场与特效触发偏移（秒）。
    Window1HorrorDelaySeconds = 0.55,
    Window2PagesDelaySeconds = 1.80,
    -- 屋顶女孩奔跑（S_GirlRun）节拍循环间隔（秒）。
    GirlRunStepInterval = 1.15,
    -- 燃料物品编号（燃气瓶），用于商店或奖励发放识别 S_Fuel。
    FuelItemId = 831309001,
}

-- 课桌随机内容物行名到专属音效的映射，供 UGCPlayerController:ClientDeskContentFound 消费。
Config.DeskContentBindings = {
    Homework = 'S_Paper',
    ClassPhoto = 'S_Paper',
    DismissalNote = 'S_Paper',
    GymLeave = 'S_Paper',
    RollBook = 'S_Paper',
    NoteEvent_05 = 'S_Paper',
    Spider = 'S_Spider',
    Bread = 'S_Bread',
    PaperDoll = 'S_Knock',
}

-- 班主任方向箭头组件旧音频字段到新 S* 音效编号的映射（纯 Lua 接管，不改蓝图资产）。
Config.ArrowSoundBindings = {
    WhiteSound = 'S_WhiteWarning',
    NearSound = 'S_YellowWarning',
    DetectionSound = 'S_Scan',
    LockSound = 'S_RedWarning',
}

-- 构造单条音效配置项，统一生成去下划线的资产名与资源路径，杜绝手工拼写漂移。
local function entry(id, scene, name, mode, duration, status, opts)
    local assetName = id:gsub('_', '')
    local item = {
        Id = id,
        AssetName = assetName,
        EventPath = Config.Defaults.EventPathPrefix .. assetName .. '.' .. assetName,
        Scene = scene,
        Name = name,
        Mode = mode,
        Duration = duration,
        Status = status,
    }
    if opts then
        for k, v in pairs(opts) do
            item[k] = v
        end
    end
    return item
end

-- 全部 113 条音效注册表，键为标准带下划线编号（S_*）。
Config.Entries = {
    -- 走廊（10 条）
    S_ClassBegin = entry('S_ClassBegin', '走廊', '上课铃', 'Global', 3.09, 'Active'),
    S_Electric = entry('S_Electric', '走廊', '日光灯电流', 'Loop', 6.00, 'Active'),
    S_Radio = entry('S_Radio', '走廊', '喇叭杂音', 'Global', 0.61, 'Active'),
    S_GlassTap = entry('S_GlassTap', '走廊', '指甲敲玻璃', 'Location', 1.07, 'Active'),
    S_HorrorSound = entry('S_HorrorSound', '走廊', '贴脸惊吓', 'Local', 1.88, 'Active'),
    S_Frame = entry('S_Frame', '走廊', '手掌擦窗框', 'Location', 0.48, 'Active'),
    S_Pages = entry('S_Pages', '走廊', '整班翻书', 'Location', 1.16, 'Active'),
    S_Turn = entry('S_Turn', '走廊', '衣领齐刷转动', 'Location', 0.56, 'Reserved'),
    S_Flicker = entry('S_Flicker', '走廊', '灯管跳闪', 'Location', 0.61, 'Reserved'),
    S_Appear = entry('S_Appear', '走廊', '黑雾突现', 'Global', 1.88, 'Active'),

    -- 通用（12 条）
    S_DoorOpen = entry('S_DoorOpen', '通用', '门把转动与开门', 'Location', 1.12, 'Reserved'),
    S_DoorClose = entry('S_DoorClose', '通用', '关门声', 'Location', 0.65, 'Reserved'),
    S_Slam = entry('S_Slam', '通用', '猛关门', 'Location', 1.05, 'Reserved'),
    S_Locked = entry('S_Locked', '通用', '门锁卡住', 'Local', 0.30, 'Reserved'),
    S_Steps = entry('S_Steps', '通用', '玩家鞋底踏砖', 'Location', 0.30, 'Native'),
    S_Run = entry('S_Run', '通用', '玩家奔跑', 'Location', 0.82, 'Native'),
    S_Sneak = entry('S_Sneak', '通用', '蹲行', 'Location', 0.64, 'Native'),
    S_WoodStep = entry('S_WoodStep', '通用', '木板脚步', 'Location', 0.34, 'Native'),
    S_Jump = entry('S_Jump', '通用', '起跳', 'Local', 0.52, 'Native'),
    S_Land = entry('S_Land', '通用', '落地', 'Location', 0.31, 'Native'),
    S_Breath = entry('S_Breath', '通用', '急促喘气', 'Local', 1.33, 'Active', {Cooldown = 6.0}),
    S_Wind = entry('S_Wind', '通用', '校园夜风', 'Loop', 6.00, 'Active'),

    -- 教室（21 条）
    S_Chalk = entry('S_Chalk', '教室', '粉笔划过黑板', 'Location', 0.76, 'Active'),
    S_Chair = entry('S_Chair', '教室', '椅子拖地', 'Location', 0.76, 'Reserved'),
    S_Drawer = entry('S_Drawer', '教室', '木抽屉拉开', 'Location', 1.12, 'Active'),
    S_Shut = entry('S_Shut', '教室', '抽屉合上', 'Location', 0.65, 'Active', {Cooldown = 0.25}),
    S_Paper = entry('S_Paper', '教室', '作业纸摩擦', 'Local', 0.64, 'Active', {Cooldown = 0.20}),
    S_Spider = entry('S_Spider', '教室', '蜘蛛弹出爬行', 'Location', 0.61, 'Active'),
    S_Bread = entry('S_Bread', '教室', '面包袋挤压', 'Local', 0.44, 'Active'),
    S_Knock = entry('S_Knock', '教室', '身后敲桌', 'Local', 0.64, 'Active'),
    S_Key = entry('S_Key', '教室', '钥匙串叮响', 'Local', 0.62, 'Active'),
    S_Heel = entry('S_Heel', '教室', '班主任硬底鞋', 'Location', 0.31, 'Active'),
    S_GlassHit = entry('S_GlassHit', '教室', '贴窗闷响', 'Location', 0.56, 'Active', {Cooldown = 1.0}),
    S_Scan = entry('S_Scan', '教室', '视线扫过', 'Loop', 6.00, 'Active'),
    S_WhiteWarning = entry('S_WhiteWarning', '教室', '白色预警', 'Local', 0.37, 'Active', {Cooldown = 0.30}),
    S_YellowWarning = entry('S_YellowWarning', '教室', '黄色预警', 'Local', 0.47, 'Active', {Cooldown = 0.30}),
    S_RedWarning = entry('S_RedWarning', '教室', '红色锁定', 'Local', 0.57, 'Active', {Cooldown = 0.30}),
    S_Dash = entry('S_Dash', '教室', '班主任冲刺', 'Location', 0.91, 'Active', {Cooldown = 0.50}),
    S_Grab = entry('S_Grab', '教室', '抓捕', 'Location', 1.88, 'Active'),
    S_Rope = entry('S_Rope', '教室', '捆绑', 'Location', 0.68, 'Active'),
    S_Free = entry('S_Free', '教室', '挣脱或被救', 'Location', 0.55, 'Active'),
    S_Report = entry('S_Report', '教室', '打小报告', 'Global', 0.47, 'Reserved'),
    S_Repel = entry('S_Repel', '教室', '驱退老师', 'Location', 1.56, 'Reserved'),

    -- 追击（10 条）
    S_LookBack = entry('S_LookBack', '追击', '镜头回头', 'Local', 0.61, 'Active'),
    S_Clock = entry('S_Clock', '追击', '最后十秒', 'Local', 0.17, 'Reserved'),
    S_Vault = entry('S_Vault', '追击', '翻窗', 'Location', 0.31, 'Native'),
    S_Fall = entry('S_Fall', '追击', '高处下落', 'Local', 1.45, 'Active', {Cooldown = 0.60}),
    S_Splash = entry('S_Splash', '追击', '落水', 'Location', 1.36, 'Active', {Cooldown = 0.40}),
    S_Swim = entry('S_Swim', '追击', '划水', 'Location', 0.90, 'Native'),
    S_Ladder = entry('S_Ladder', '追击', '爬梯', 'Location', 1.07, 'Reserved'),
    S_Drag = entry('S_Drag', '追击', '门口拉箱', 'Loop', 6.00, 'Reserved'),
    S_Safe = entry('S_Safe', '追击', '进入安全区', 'Local', 0.57, 'Active'),
    S_Timeout = entry('S_Timeout', '追击', '超时抓回', 'Local', 1.88, 'Reserved'),

    -- 体育馆（5 条）
    S_Gym = entry('S_Gym', '体育馆', '空馆回声', 'Loop', 6.00, 'Active'),
    S_Ball = entry('S_Ball', '体育馆', '无人拍球', 'Location', 1.99, 'Active'),
    S_Crate = entry('S_Crate', '体育馆', '推拉木箱', 'Loop', 6.00, 'Active'),
    S_Stop = entry('S_Stop', '体育馆', '箱子到位', 'Location', 0.32, 'Active', {Cooldown = 0.25}),
    S_Climb = entry('S_Climb', '体育馆', '攀爬', 'Location', 0.69, 'Native'),

    -- 屋顶（2 条）
    S_Bag = entry('S_Bag', '屋顶', '档案袋被拿走', 'Location', 0.59, 'Active'),
    S_GirlRun = entry('S_GirlRun', '屋顶', '女孩脚步', 'Location', 1.19, 'Active'),

    -- 保安室（14 条）
    S_Unlock = entry('S_Unlock', '保安室', '插钥匙开锁', 'Location', 0.74, 'Reserved'),
    S_Power = entry('S_Power', '保安室', '装置启动', 'Location', 1.51, 'Active'),
    S_Charge = entry('S_Charge', '保安室', '充能底噪', 'Loop', 6.00, 'Active'),
    S_Wave = entry('S_Wave', '保安室', '新一波来袭', 'Global', 1.88, 'Active'),
    S_Mob = entry('S_Mob', '保安室', '伪人低吼', 'Location', 1.38, 'Active', {Cooldown = 0.80, MaxConcurrent = 2}),
    S_MobStep = entry('S_MobStep', '保安室', '伪人拖步', 'Location', 0.60, 'Active', {Cooldown = 0.22, MaxConcurrent = 2}),
    S_Barricade = entry('S_Barricade', '保安室', '安装木板', 'Location', 0.84, 'Active', {Cooldown = 0.15}),
    S_HitBoard = entry('S_HitBoard', '保安室', '撞击木板', 'Location', 0.32, 'Active', {Cooldown = 0.08}),
    S_Break = entry('S_Break', '保安室', '木板断裂', 'Location', 0.51, 'Active', {Cooldown = 0.08}),
    S_Breach = entry('S_Breach', '保安室', '破窗闯入', 'Location', 0.76, 'Active', {Cooldown = 0.25}),
    S_Ready = entry('S_Ready', '保安室', '充能完成', 'Global', 0.57, 'Active'),
    S_Equip = entry('S_Equip', '保安室', '拿取武器', 'Local', 0.29, 'Active', {Cooldown = 0.12}),
    S_Ammo = entry('S_Ammo', '保安室', '补弹', 'Local', 0.51, 'Active', {Cooldown = 0.20}),
    S_Heal = entry('S_Heal', '保安室', '使用药品', 'Local', 0.60, 'Native'),

    -- 战斗（15 条）
    S_Gun = entry('S_Gun', '战斗', '武器开火', 'Location', 0.51, 'Native'),
    S_Reload = entry('S_Reload', '战斗', '换弹', 'Location', 0.60, 'Native'),
    S_Dry = entry('S_Dry', '战斗', '空弹', 'Local', 0.18, 'Native'),
    S_Boom = entry('S_Boom', '战斗', '爆炸', 'Location', 2.18, 'Native'),
    S_Spin = entry('S_Spin', '战斗', '加特林预转', 'Location', 1.51, 'Reserved'),
    S_Mount = entry('S_Mount', '战斗', '立式机枪就位', 'Location', 0.40, 'Reserved'),
    S_Ignite = entry('S_Ignite', '战斗', '喷火器点燃', 'Location', 0.75, 'Native'),
    S_Flame = entry('S_Flame', '战斗', '持续喷火', 'Loop', 6.00, 'Native'),
    S_Off = entry('S_Off', '战斗', '喷火结束', 'Location', 0.75, 'Native'),
    S_Fuel = entry('S_Fuel', '战斗', '燃料补充', 'Local', 0.61, 'Active', {Cooldown = 0.20}),
    S_Hit = entry('S_Hit', '战斗', '命中反馈', 'Local', 0.32, 'Active', {Cooldown = 0.08}),
    S_Kill = entry('S_Kill', '战斗', '伪人消散', 'Location', 1.56, 'Active', {Cooldown = 0.18, MaxConcurrent = 3}),
    S_Hurt = entry('S_Hurt', '战斗', '玩家受伤', 'Local', 0.64, 'Active', {Cooldown = 0.40}),
    S_Down = entry('S_Down', '战斗', '倒地', 'Local', 0.90, 'Active', {Cooldown = 0.50}),
    S_Revive = entry('S_Revive', '战斗', '扶起或复活', 'Local', 0.57, 'Active', {Cooldown = 0.40}),

    -- 操场（11 条）
    S_Gate = entry('S_Gate', '操场', '铁门开合', 'Location', 1.50, 'Active'),
    S_Boss = entry('S_Boss', '操场', '首阶段登场', 'Global', 1.88, 'Active'),
    S_Rush = entry('S_Rush', '操场', '直线冲撞', 'Location', 0.64, 'Active', {Cooldown = 0.40}),
    S_Stun = entry('S_Stun', '操场', '班主任踉跄', 'Location', 0.95, 'Active', {Cooldown = 0.40}),
    S_Morph = entry('S_Morph', '操场', '异变', 'Global', 1.88, 'Active'),
    S_Roar = entry('S_Roar', '操场', '巨怪咆哮', 'Location', 2.90, 'Active'),
    S_Giant = entry('S_Giant', '操场', '巨怪脚步', 'Location', 1.48, 'Active', {Cooldown = 0.25}),
    S_Danger = entry('S_Danger', '操场', '红区预警', 'Local', 0.57, 'Active', {Cooldown = 0.40}),
    S_Whip = entry('S_Whip', '操场', '触手横扫', 'Location', 0.64, 'Reserved'),
    S_Shock = entry('S_Shock', '操场', '砸地震波', 'Location', 1.88, 'Reserved'),
    S_Vanish = entry('S_Vanish', '操场', '怪物消散', 'Global', 2.67, 'Active'),

    -- 校门（4 条）
    S_Open = entry('S_Open', '校门', '校门解锁', 'Location', 1.98, 'Reserved'),
    S_ClassEnd = entry('S_ClassEnd', '校门', '下课铃', 'Global', 3.26, 'Reserved'),
    S_Day = entry('S_Day', '校门', '天亮', 'Loop', 6.00, 'Reserved'),
    S_Photo = entry('S_Photo', '校门', '毕业合影', 'Global', 0.26, 'Reserved'),

    -- 界面（9 条）
    S_Tap = entry('S_Tap', '界面', '按钮点击', 'Local', 0.09, 'Active', {Cooldown = 0.08}),
    S_Task = entry('S_Task', '界面', '目标更新', 'Local', 0.39, 'Active', {Cooldown = 0.30}),
    S_Pickup = entry('S_Pickup', '界面', '获得物品', 'Local', 0.39, 'Active', {Cooldown = 0.15}),
    S_Coin = entry('S_Coin', '界面', '金币入账', 'Local', 0.39, 'Active', {Cooldown = 1.00}),
    S_Buy = entry('S_Buy', '界面', '购买成功', 'Local', 0.48, 'Active', {Cooldown = 0.15}),
    S_Fail = entry('S_Fail', '界面', '操作失败', 'Local', 0.39, 'Active', {Cooldown = 0.25}),
    S_Save = entry('S_Save', '界面', '队友救场', 'Global', 0.48, 'Active', {Cooldown = 0.50}),
    S_Reset = entry('S_Reset', '界面', '检查点重试', 'Global', 0.48, 'Active', {Cooldown = 0.50}),
    S_Win = entry('S_Win', '界面', '通关结算', 'Global', 1.42, 'Reserved'),
}

-- 构建大小写不敏感与去下划线别名索引，支持传 "S_ClassBegin"、"SClassBegin" 或小写形式。
Config.Lookup = {}
for id, item in pairs(Config.Entries) do
    Config.Lookup[id:lower()] = id
    Config.Lookup[item.AssetName:lower()] = id
end

return Config
