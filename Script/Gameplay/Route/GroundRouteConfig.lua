-- EscapeX 项目源码。集中配置地面引导线的视觉参数、寻路节流与两条路线的目标参数。
-- 视觉参数沿用 NightClincX 医院地面引导线，便于保持一致的箭头比例与流动观感。
local Config = {
    -- 客户端本地生成的无碰撞箭头标记蓝图路径。
    MarkerClassPath = 'Asset/Art/RouteMarkers/BP_GroundRouteMarker.BP_GroundRouteMarker_C',
    -- 箭头绘制参数（单位：厘米 / 秒）。
    Visual = {
        Spacing = 240,
        MarkLength = 132,
        FlowSpeed = 150,
        MaxMarks = 96,
        -- 大于约 20 度的转角收缩尾部 8 cm，防止长箭头在墙角穿出墙面。
        CornerAngleCos = 0.94,
        CornerInset = 8,
        FloorOffsetZ = 5,
        MarkScaleY = 0.16,
        MarkScaleZ = 0.05,
        DrawInterval = 0.1,
    },
    -- 服务端寻路与同步节流参数（单位：厘米 / 秒）。
    Navigation = {
        ServerTickSeconds = 0.5,
        QueryInterval = 0.75,
        MoveThreshold = 75,
        ArrivalMoveThreshold = 5,
        RecheckSeconds = 5,
        RetrySeconds = 2,
        ProjectionExtent = {X = 120, Y = 120, Z = 300},
    },
    -- 路线 1：开局指引玩家前往教室最近的课桌（BP_SearchableDesk3）。
    OpeningDesk = {
        TargetName = 'BP_SearchableDesk3',
        DeskClassPath = 'Asset/Blueprint/Prefabs/Interactables/BP_SearchableDesk.BP_SearchableDesk_C',
        ArrivalDistance = 200,
    },
    -- 路线 2：守点完成后指引玩家前往操场触发 Boss 战。
    -- 守点房北侧出口 DefenseWindow01 属于翻越口，导航网格在窗台处断开，需配置桥接窗点。
    Playground = {
        Encounter = 'DefenseMainTest',
        ArrivalDistance = 120,
        ExitWindowName = 'DefenseWindow01',
        WindowClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_ZS_WindowPoint.BP_ZS_WindowPoint_C',
    },
}

return Config
