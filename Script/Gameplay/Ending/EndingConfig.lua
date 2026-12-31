-- 本文件遵循 EscapeX 项目的授权约定。
-- 集中管理校门结局过场、夜转昼、散雾、花瓣粒子、双开门动画、校门毕业合影与通关结算的全部可调参数。

local EndingConfig = {}

-- 资产路径配置（均为项目原生 /EscapeX/ 或引擎内置 /Game/ 路径，无跨项目依赖）。
EndingConfig.Assets = {
    SequencePath = 'Asset/Sequences/LS_Ending.LS_Ending',
    DayWeatherPath = '/Game/Arts_Scenes/WeatherV2_DynamicAtmosphereSky/Weather_Common_UGC/Common_WeatherSequence_Sunny01.Common_WeatherSequence_Sunny01',
    -- 实测确认具备真实花瓣材质 M_Particle_flower_01 且 loops=0 的循环飘落花瓣粒子。
    PetalParticlePath = '/Game/Arts_Timeliness/CG009_Midauturm/Arts_Effect/P_Mid_flower_big_03.P_Mid_flower_big_03',
    PhotoMaterialPath = 'Asset/UI/Ending/MI_SchoolGroupPhoto.MI_SchoolGroupPhoto',
    FlashTexturePath = '/Engine/EngineResources/WhiteSquareTexture.WhiteSquareTexture',
    GroupPhotoWidgetPath = 'Asset/UI/Ending/WBP_SchoolGroupPhoto.WBP_SchoolGroupPhoto_C',
    FlashWidgetPath = 'Asset/UI/Ending/WBP_SchoolFullscreenFlash.WBP_SchoolFullscreenFlash_C',
    SettlementWidgetPath = 'Asset/UI/Ending/WBP_SchoolEndingSettlement.WBP_SchoolEndingSettlement_C',
    PlayerRowWidgetPath = 'Asset/UI/Ending/WBP_SchoolEndingPlayerRow.WBP_SchoolEndingPlayerRow_C',
}

-- 关卡 Actor 查找标识，与 UGCmap 中摆放实例保持一致。
EndingConfig.World = {
    GateTag = 'EscapeX.SchoolEndingGate',
    BackdropHideTag = 'EscapeX.EndingHideBackdrop',
    PhotoStageTag = 'EscapeX.SchoolGroupPhotoStage',
    FogActorName = 'HT_Fog',
    GateSoundLocation = {X = 26859, Y = 32270, Z = 220},
    -- 结局触发时若队友处于阵亡态，自动复活至校门前空地等待合照入镜。
    AutoReviveLocation = {X = 26420, Y = 32270, Z = 195},
}

-- 结局 LS 演出时序参数（单位均为秒，偏移量均以 LS 共享开播时刻 StartsAt 为 0 点）。
EndingConfig.Cutscene = {
    FallbackDurationSeconds = 11.5,
    WeatherBlendSeconds = 4.5,
    FogFadeStartSeconds = 0.0,
    FogFadeDurationSeconds = 4.5,
    GateOpenStartSeconds = 6.2,
    GateOpenDurationSeconds = 3.0,
    ClassEndBellOffset = 0.0,
    VO046Offset = 1.2,
    EndingMusicOffset = 3.3,
    VO047Offset = 3.8,
    GateSoundOffset = 6.2,
    VO045Offset = 7.0,
    VO048Offset = 9.3,
}

-- 天空运镜区与校门/合照区的多点位花瓣发射器配置，保证天空仰拍和校门合影画面均有清晰飘落花瓣。
EndingConfig.Petals = {
    {Location = {X = 24100, Y = 32270, Z = 1020}, Scale = {X = 3.0, Y = 3.0, Z = 2.5}},
    {Location = {X = 25100, Y = 32270, Z = 1120}, Scale = {X = 3.2, Y = 3.2, Z = 2.5}},
    {Location = {X = 26550, Y = 32270, Z = 680}, Scale = {X = 2.6, Y = 2.6, Z = 2.2}},
    {Location = {X = 27180, Y = 32270, Z = 760}, Scale = {X = 2.8, Y = 2.8, Z = 2.2}},
}

-- 校门全队合照参数与 8 个引擎内置免费动作（取消 VIP 限制，单屏全部开放）。
EndingConfig.GroupPhoto = {
    PrepareSeconds = 0.5,
    CountdownSeconds = 10,
    CaptureGraceSeconds = 1.2,
    PosePinBeforeShutterSeconds = 0.17,
    PoseLockBeforeShutterSeconds = 0.2,
    MaxPlayers = 4,
    RenderTargetWidth = 768,
    RenderTargetHeight = 432,
    FlashDurationSeconds = 0.22,
    BoundsCheckIntervalSeconds = 0.12,
    ClientTickIntervalSeconds = 0.04,
    HUDZOrder = 10001,
    FlashZOrder = 10002,
    SettlementZOrder = 10005,
    -- 允许玩家在站位前后左右小幅微调而不离开镜头取景范围（厘米）。
    BoundsMarginX = 65,
    BoundsMarginY = 30,
    PoseOrder = {'Clap', 'Wave', 'HandsOnHips', 'Victory', 'ThumbsUp', 'BlowKiss', 'Provoke', 'Laugh'},
    Poses = {
        Stand = {Label = '站好'},
        Clap = {
            Label = '鼓掌',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Settlement/Settle_guzhang02.Settle_guzhang02',
            Slot = 'DefaultSlot',
            PhotoTime = 1.6,
        },
        Wave = {
            Label = '挥手',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Settlement/Settle_huishou04.Settle_huishou04',
            Slot = 'DefaultSlot',
            PhotoTime = 1.2,
        },
        HandsOnHips = {
            Label = '叉腰',
            Animation = '/Game/Actor_Timeliness/TidePlayStage/Blueprints/Arts_Players/3rdAnniversary_Stage/Anim/3rdAnniversary_Player_Idle.3rdAnniversary_Player_Idle',
            Slot = 'DefaultSlot',
            PhotoTime = 1.5,
        },
        Victory = {
            Label = '胜利',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Emote/Unarmed_Combat_Emote_Victory.Unarmed_Combat_Emote_Victory',
            Slot = 'DefaultSlot',
            PhotoTime = 1.2,
        },
        ThumbsUp = {
            Label = '点赞',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Emote/Unarmed_Combat_Emote_Thumbs_up.Unarmed_Combat_Emote_Thumbs_up',
            Slot = 'DefaultSlot',
            PhotoTime = 1.05,
        },
        BlowKiss = {
            Label = '飞吻',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Emote/Unarmed_Combat_Emote_ThankYou.Unarmed_Combat_Emote_ThankYou',
            Slot = 'DefaultSlot',
            PhotoTime = 1.2,
        },
        Provoke = {
            Label = '挑衅',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Emote/Unarmed_Combat_Emote_Provoke.Unarmed_Combat_Emote_Provoke',
            Slot = 'DefaultSlot',
            PhotoTime = 2.0,
        },
        Laugh = {
            Label = '大笑',
            Animation = '/Game/Arts_Player/Characters/Animation/Shared_Anim/Lobby_Anim/Emote/Unarmed_Combat_Emote_Laughter.Unarmed_Combat_Emote_Laughter',
            Slot = 'DefaultSlot',
            PhotoTime = 1.4,
        },
    },
}

-- 通关结算界面固定文案配置。
EndingConfig.Settlement = {
    Title = '顺利毕业 · 逃离成功',
    Subtitle = '天亮了，黑雾散去，校门为你敞开。',
    DefaultStatus = '✓ 顺利逃脱',
    PhotoCaptionReady = '校门毕业合影 · 点击查看大图',
    PhotoCaptionMissing = '校门毕业合影',
    EndingNote = '下课了，同学们，回家吧。',
}

return EndingConfig
