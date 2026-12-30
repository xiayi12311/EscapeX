-- 本文件遵循 EscapeX 项目的授权约定。
-- 集中配置 48 条游戏配音（VO001~VO048）的元数据、开场广播时序、课桌内容物映射与角色台词映射。
-- 状态说明：
--   Active        已接入玩法 Lua 节点，可运行时触发
--   LevelSequence 已在对应 LevelSequence 音轨绑定，代码不重复播音
--   AssetReplace  已在地图/过场资产绑定旧音频，需在编辑器内替换为新 VO
--   Reserved      玩法节点/过场尚未制作，仅注册配置并开放 GM 试听
--   Deprecated    策划确认废弃，禁止触发
-- 时长说明：AudioDuration 为实测源 mp3 时长（秒）；Duration 为字幕与打断窗口时长（秒）。

local Config = {}

Config.Defaults = {
    EventPathPrefix = 'Asset/WwiseEvent/',
    SubtitleFormat = '%s：%s',
    MinSubtitleSeconds = 2.2,
    DefaultStopPrevious = true,
}

-- 开场 LS_Start（裁剪至 10.123s 镜头结束）播放期间三条广播的调度参数，单位为秒。
-- 三条语音依次衔接到尾段，镜头切回瞬间立即恢复操作与引导线，VO004 排队接在 VO003 之后。
Config.OpeningSequence = {
    BellDelaySeconds = 0.5,   -- LS_Start 开播后到第一声广播 VO001 的延迟
    RepeatGapSeconds = 0.3,   -- VO001 结束到 VO002 开始的间隔
    GlitchGapSeconds = 0.3,   -- VO002 结束到 VO003 开始的间隔
}

-- 自带音轨的过场动画（LevelSequence）对应的纯字幕时间表。
-- 键为 LevelSequence 资产短名，Delay 严格对齐 UE 音轨实测起始秒数，只推字幕不重复播音。
Config.SequenceSubtitles = {
    LS_TeacherShow = {
        {Id = 'VO008', Delay = 1.00, Duration = 3.20},
        {Id = 'VO009', Delay = 5.00, Duration = 2.40},
    },
    LS_Class2GYM = {
        {Id = 'VO024', Delay = 0.00, Duration = 3.00},
    },
    LS_GirlBookChase = {
        {Id = 'VO030', Delay = 0.00, Duration = 3.80},
    },
    LS_GirlFarewell = {
        {Id = 'VO032', Delay = 0.00, Duration = 6.90},
        {Id = 'VO033', Delay = 6.90, Duration = 2.60},
    },
}

-- 课桌随机内容物行名到专属配音的映射，由 UGCPlayerController:ClientDeskContentFound 消费。
Config.DeskContentBindings = {
    Homework = 'VO010',
    Spider = 'VO011',
    Bread = 'VO012',
}

-- 普通班主任头顶气泡台词组到默认配音的映射，由 CharacterSpeech.PlayCue 在数据表未配 AudioPath 时消费。
Config.SpeechCueBindings = {
    HeadTeacher = {
        Patrol = 'VO014',
        Discover = 'VO015',
        Catch = 'VO016',
        Leave = 'VO023',
    },
}

-- 全部 48 条配音配置，键为标准化编号（VO001~VO048）。
-- Audience 仅表达策划预期的播报对象：All 全队/广播、Target 指定玩家、Local 仅本机。
Config.Entries = {
    VO001 = {
        Id = 'VO001', Code = 1, Scene = '走廊', Speaker = '广播',
        Subtitle = '请同学们尽快回到座位。',
        EventPath = 'Asset/WwiseEvent/VO001.VO001',
        AudioDuration = 3.000, Duration = 3.500,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO002 = {
        Id = 'VO002', Code = 2, Scene = '走廊', Speaker = '广播',
        Subtitle = '请同学们回到座位。',
        EventPath = 'Asset/WwiseEvent/VO002.VO002',
        AudioDuration = 3.792, Duration = 4.292,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO003 = {
        Id = 'VO003', Code = 3, Scene = '走廊', Speaker = '广播',
        Subtitle = '请同学们回到座位。',
        EventPath = 'Asset/WwiseEvent/VO003.VO003',
        AudioDuration = 6.000, Duration = 6.500,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO004 = {
        Id = 'VO004', Code = 4, Scene = '走廊', Speaker = '玩家',
        Subtitle = '刚才不是已经放学了吗？',
        EventPath = 'Asset/WwiseEvent/VO004.VO004',
        AudioDuration = 4.152, Duration = 4.652,
        Audience = 'Local', ShowSubtitle = true, Status = 'Active',
    },
    VO005 = {
        Id = 'VO005', Code = 5, Scene = '走廊', Speaker = '学生',
        Subtitle = '别让老师看见你。',
        EventPath = 'Asset/WwiseEvent/VO005.VO005',
        AudioDuration = 4.560, Duration = 5.060,
        Audience = 'Local', ShowSubtitle = true, Status = 'AssetReplace',
    },
    VO006 = {
        Id = 'VO006', Code = 6, Scene = '走廊', Speaker = '学生',
        Subtitle = '我们都走不掉了……',
        EventPath = 'Asset/WwiseEvent/VO006.VO006',
        AudioDuration = 4.272, Duration = 4.772,
        Audience = 'Local', ShowSubtitle = true, Status = 'AssetReplace',
    },
    VO007 = {
        Id = 'VO007', Code = 7, Scene = '走廊', Speaker = '学生',
        Subtitle = '这里永远不会下课。',
        EventPath = 'Asset/WwiseEvent/VO007.VO007',
        AudioDuration = 3.696, Duration = 4.196,
        Audience = 'Local', ShowSubtitle = true, Status = 'Reserved',
    },
    VO008 = {
        Id = 'VO008', Code = 8, Scene = '走廊', Speaker = '班主任',
        Subtitle = '铃都响了，还在外面干什么？',
        EventPath = 'Asset/WwiseEvent/VO008.VO008',
        AudioDuration = 5.280, Duration = 5.780,
        Audience = 'All', ShowSubtitle = true, Status = 'AssetReplace',
    },
    VO009 = {
        Id = 'VO009', Code = 9, Scene = '教室', Speaker = '班主任',
        Subtitle = '进教室，坐好！',
        EventPath = 'Asset/WwiseEvent/VO009.VO009',
        AudioDuration = 2.088, Duration = 2.588,
        Audience = 'All', ShowSubtitle = true, Status = 'AssetReplace',
    },
    VO010 = {
        Id = 'VO010', Code = 10, Scene = '教室', Speaker = '玩家',
        Subtitle = '暑假作业？从来没做过。',
        EventPath = 'Asset/WwiseEvent/VO010.VO010',
        AudioDuration = 4.728, Duration = 5.228,
        Audience = 'Target', ShowSubtitle = true, Status = 'Active',
    },
    VO011 = {
        Id = 'VO011', Code = 11, Scene = '教室', Speaker = '玩家',
        Subtitle = '什么东西！',
        EventPath = 'Asset/WwiseEvent/VO011.VO011',
        AudioDuration = 1.200, Duration = 2.200,
        Audience = 'Target', ShowSubtitle = true, Status = 'Active',
    },
    VO012 = {
        Id = 'VO012', Code = 12, Scene = '教室', Speaker = '玩家',
        Subtitle = '这放了多久了……',
        EventPath = 'Asset/WwiseEvent/VO012.VO012',
        AudioDuration = 3.408, Duration = 3.908,
        Audience = 'Target', ShowSubtitle = true, Status = 'Active',
    },
    VO013 = {
        Id = 'VO013', Code = 13, Scene = '教室', Speaker = '班主任',
        Subtitle = '下面检查纪律。',
        EventPath = 'Asset/WwiseEvent/VO013.VO013',
        AudioDuration = 2.472, Duration = 2.972,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO014 = {
        Id = 'VO014', Code = 14, Scene = '教室', Speaker = '班主任',
        Subtitle = '把头低下。',
        EventPath = 'Asset/WwiseEvent/VO014.VO014',
        AudioDuration = 1.992, Duration = 2.492,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO015 = {
        Id = 'VO015', Code = 15, Scene = '教室', Speaker = '班主任',
        Subtitle = '老师看得见。',
        EventPath = 'Asset/WwiseEvent/VO015.VO015',
        AudioDuration = 3.432, Duration = 3.932,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO016 = {
        Id = 'VO016', Code = 16, Scene = '教室', Speaker = '班主任',
        Subtitle = '你怎么这么不听话？',
        EventPath = 'Asset/WwiseEvent/VO016.VO016',
        AudioDuration = 4.224, Duration = 4.724,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO017 = {
        Id = 'VO017', Code = 17, Scene = '教室', Speaker = '玩家',
        Subtitle = '别光看啊，救我！',
        EventPath = 'Asset/WwiseEvent/VO017.VO017',
        AudioDuration = 3.288, Duration = 3.788,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO018 = {
        Id = 'VO018', Code = 18, Scene = '教室', Speaker = '玩家',
        Subtitle = '下次作业借你抄！',
        EventPath = 'Asset/WwiseEvent/VO018.VO018',
        AudioDuration = 2.856, Duration = 3.356,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO019 = {
        Id = 'VO019', Code = 19, Scene = '教室', Speaker = '玩家',
        Subtitle = '松开了……',
        EventPath = 'Asset/WwiseEvent/VO019.VO019',
        AudioDuration = 4.800, Duration = 5.300,
        Audience = 'Target', ShowSubtitle = true, Status = 'Active',
    },
    VO020 = {
        Id = 'VO020', Code = 20, Scene = '教室', Speaker = '班主任',
        Subtitle = '刚才是谁在说话？',
        EventPath = 'Asset/WwiseEvent/VO020.VO020',
        AudioDuration = 3.168, Duration = 3.668,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO021 = {
        Id = 'VO021', Code = 21, Scene = '教室', Speaker = '班主任',
        Subtitle = '打小报告的那位，也别笑。',
        EventPath = 'Asset/WwiseEvent/VO021.VO021',
        AudioDuration = 4.680, Duration = 5.180,
        Audience = 'All', ShowSubtitle = true, Status = 'Reserved',
    },
    VO022 = {
        Id = 'VO022', Code = 22, Scene = '教室', Speaker = '玩家',
        Subtitle = '钥匙找到了，走！',
        EventPath = 'Asset/WwiseEvent/VO022.VO022',
        AudioDuration = 3.648, Duration = 4.148,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO023 = {
        Id = 'VO023', Code = 23, Scene = '教室', Speaker = '班主任',
        Subtitle = '你们待在教室里，我出去一趟。',
        EventPath = 'Asset/WwiseEvent/VO023.VO023',
        AudioDuration = 5.088, Duration = 5.588,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
        -- 紧跟第十次搜桌结算的 VO022 播出，禁止在 VO022 尚未播完时强行打断。
        Queue = true,
    },
    VO024 = {
        Id = 'VO024', Code = 24, Scene = '追击', Speaker = '班主任',
        Subtitle = '你们想去哪啊！',
        EventPath = 'Asset/WwiseEvent/VO024.VO024',
        AudioDuration = 3.408, Duration = 3.908,
        Audience = 'All', ShowSubtitle = true, Status = 'LevelSequence',
    },
    VO025 = {
        Id = 'VO025', Code = 25, Scene = '追击', Speaker = '玩家',
        Subtitle = '跳窗！下面是水池！',
        EventPath = 'Asset/WwiseEvent/VO025.VO025',
        AudioDuration = 4.200, Duration = 4.700,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO026 = {
        Id = 'VO026', Code = 26, Scene = '追击', Speaker = '玩家',
        Subtitle = '拉开箱子！快！',
        EventPath = 'Asset/WwiseEvent/VO026.VO026',
        AudioDuration = 3.264, Duration = 3.764,
        Audience = 'All', ShowSubtitle = true, Status = 'Reserved',
    },
    VO027 = {
        Id = 'VO027', Code = 27, Scene = '追击', Speaker = '班主任',
        Subtitle = '跑得挺快啊，体育满分！',
        EventPath = 'Asset/WwiseEvent/VO027.VO027',
        AudioDuration = 4.296, Duration = 4.796,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO028 = {
        Id = 'VO028', Code = 28, Scene = '体育馆', Speaker = '玩家',
        Subtitle = '够不着……把箱子推过来！',
        EventPath = 'Asset/WwiseEvent/VO028.VO028',
        AudioDuration = 4.632, Duration = 5.132,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO029 = {
        Id = 'VO029', Code = 29, Scene = '体育馆', Speaker = '玩家',
        Subtitle = '这段别录啊！',
        EventPath = 'Asset/WwiseEvent/VO029.VO029',
        AudioDuration = 2.520, Duration = 3.020,
        Audience = 'Local', ShowSubtitle = true, Status = 'Reserved',
    },
    VO030 = {
        Id = 'VO030', Code = 30, Scene = '屋顶', Speaker = '女孩',
        Subtitle = '想要这个？跟我来。',
        EventPath = 'Asset/WwiseEvent/VO030.VO030',
        AudioDuration = 4.704, Duration = 5.204,
        Audience = 'All', ShowSubtitle = true, Status = 'LevelSequence',
    },
    VO031 = {
        Id = 'VO031', Code = 31, Scene = '屋顶', Speaker = '玩家',
        Subtitle = '站住！把档案袋还给我！',
        EventPath = 'Asset/WwiseEvent/VO031.VO031',
        AudioDuration = 4.896, Duration = 5.396,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO032 = {
        Id = 'VO032', Code = 32, Scene = '保安室门口', Speaker = '女孩',
        Subtitle = '保安室的钥匙给你，希望你能打败班主任。',
        EventPath = 'Asset/WwiseEvent/VO032.VO032',
        AudioDuration = 6.984, Duration = 7.484,
        Audience = 'All', ShowSubtitle = true, Status = 'LevelSequence',
    },
    VO033 = {
        Id = 'VO033', Code = 33, Scene = '保安室门口', Speaker = '女孩',
        Subtitle = '替我解脱。',
        EventPath = 'Asset/WwiseEvent/VO033.VO033',
        AudioDuration = 1.296, Duration = 2.200,
        Audience = 'All', ShowSubtitle = true, Status = 'LevelSequence',
    },
    VO034 = {
        Id = 'VO034', Code = 34, Scene = '保安室', Speaker = '玩家',
        Subtitle = '有了它，也许就能对付班主任。',
        EventPath = 'Asset/WwiseEvent/VO034.VO034',
        AudioDuration = 4.632, Duration = 5.132,
        Audience = 'Local', ShowSubtitle = true, Status = 'Active',
    },
    VO035 = {
        Id = 'VO035', Code = 35, Scene = '保安室', Speaker = '广播',
        Subtitle = '装置启动中。将于五分钟后充能完毕。',
        EventPath = 'Asset/WwiseEvent/VO035.VO035',
        AudioDuration = 4.200, Duration = 4.700,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO036 = {
        Id = 'VO036', Code = 36, Scene = '保安室', Speaker = '玩家',
        Subtitle = '先把窗户封住！',
        EventPath = 'Asset/WwiseEvent/VO036.VO036',
        AudioDuration = 1.704, Duration = 2.204,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO037 = {
        Id = 'VO037', Code = 37, Scene = '保安室', Speaker = '班主任',
        Subtitle = '开门！我知道你们在里面！',
        EventPath = 'Asset/WwiseEvent/VO037.VO037',
        AudioDuration = 4.992, Duration = 5.492,
        Audience = 'All', ShowSubtitle = true, Status = 'Deprecated',
    },
    VO038 = {
        Id = 'VO038', Code = 38, Scene = '保安室', Speaker = '广播',
        Subtitle = '充能完成。请领取火焰喷射器。',
        EventPath = 'Asset/WwiseEvent/VO038.VO038',
        AudioDuration = 4.896, Duration = 5.396,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO039 = {
        Id = 'VO039', Code = 39, Scene = '保安室', Speaker = '玩家',
        Subtitle = '这一次，该我们反击了。',
        EventPath = 'Asset/WwiseEvent/VO039.VO039',
        AudioDuration = 2.544, Duration = 3.044,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO040 = {
        Id = 'VO040', Code = 40, Scene = '操场', Speaker = '班主任',
        Subtitle = '拿到武器，就敢不听老师的话了？',
        EventPath = 'Asset/WwiseEvent/VO040.VO040',
        AudioDuration = 5.232, Duration = 5.732,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO041 = {
        Id = 'VO041', Code = 41, Scene = '操场', Speaker = '班主任',
        Subtitle = '谁允许你们离开教室的？',
        EventPath = 'Asset/WwiseEvent/VO041.VO041',
        AudioDuration = 3.504, Duration = 4.004,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
        -- 全员进操场先播 VO040，一阶段 Boss 出场台词 Queue 在其后，避免互相截断。
        Queue = true,
    },
    VO042 = {
        Id = 'VO042', Code = 42, Scene = '操场', Speaker = '班主任',
        Subtitle = '不听话……你们都不听话！',
        EventPath = 'Asset/WwiseEvent/VO042.VO042',
        AudioDuration = 4.632, Duration = 5.132,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO043 = {
        Id = 'VO043', Code = 43, Scene = '操场', Speaker = '班主任',
        Subtitle = '你们……谁也别想走！',
        EventPath = 'Asset/WwiseEvent/VO043.VO043',
        AudioDuration = 4.344, Duration = 4.844,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO044 = {
        Id = 'VO044', Code = 44, Scene = '战斗通用', Speaker = '广播',
        Subtitle = '本节课，重新开始。',
        EventPath = 'Asset/WwiseEvent/VO044.VO044',
        AudioDuration = 2.424, Duration = 2.924,
        Audience = 'All', ShowSubtitle = true, Status = 'Active',
    },
    VO045 = {
        Id = 'VO045', Code = 45, Scene = '校门', Speaker = '玩家',
        Subtitle = '门开了。',
        EventPath = 'Asset/WwiseEvent/VO045.VO045',
        AudioDuration = 2.928, Duration = 3.428,
        Audience = 'Local', ShowSubtitle = true, Status = 'Reserved',
    },
    VO046 = {
        Id = 'VO046', Code = 46, Scene = '校门', Speaker = '广播',
        Subtitle = '下课了。',
        EventPath = 'Asset/WwiseEvent/VO046.VO046',
        AudioDuration = 1.632, Duration = 2.200,
        Audience = 'All', ShowSubtitle = true, Status = 'Reserved',
    },
    VO047 = {
        Id = 'VO047', Code = 47, Scene = '校门', Speaker = '广播',
        Subtitle = '同学们，回家吧。',
        EventPath = 'Asset/WwiseEvent/VO047.VO047',
        AudioDuration = 1.824, Duration = 2.324,
        Audience = 'All', ShowSubtitle = true, Status = 'Reserved',
    },
    VO048 = {
        Id = 'VO048', Code = 48, Scene = '校门', Speaker = '女孩',
        Subtitle = '谢谢。',
        EventPath = 'Asset/WwiseEvent/VO048.VO048',
        AudioDuration = 2.400, Duration = 2.900,
        Audience = 'All', ShowSubtitle = true, Status = 'Reserved',
    },
}

return Config
