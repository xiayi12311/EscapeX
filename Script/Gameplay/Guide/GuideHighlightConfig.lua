-- EscapeX 项目源码。集中配置交互物高亮引导的目标类、识别规则、颜色与刷新节拍，
-- 避免把资源路径和观感参数散落在客户端渲染模块中。
local Config = {
    -- 高亮组件颜色（暖金色，与现有交互聚焦黄色描边的观感保持一致）。
    HighlightColor = {R = 1.0, G = 0.8, B = 0.0, A = 0.4},
    -- 高亮网格是否允许被墙体等遮挡；设为 false 可让引导高亮穿墙可见。
    CanBeOccluded = true,
    -- 本地扫描目标状态并刷新高亮的间隔（秒）。
    RefreshInterval = 0.2,
    -- 路线开局目标课桌：按名称精确匹配 BP_SearchableDesk3。
    OpeningDesk = {
        ClassPath = 'Asset/Blueprint/Prefabs/Interactables/BP_SearchableDesk.BP_SearchableDesk_C',
        TargetName = 'BP_SearchableDesk3',
    },
    -- 全部推拉箱子实例：交互判定读取复制状态中的 Interacted 标记。
    -- 高亮只作用于箱体四周的横向黄色扶手组件，箱体网格保持正常显示。
    Crate = {
        ClassPath = 'Asset/Blueprint/Prefabs/Interactables/BP_PushPullCrate.BP_PushPullCrate_C',
        HighlightComponents = {'CrateHandleFront', 'CrateHandleRight', 'CrateHandleBack', 'CrateHandleLeft'},
    },
    -- 体育馆档案袋拾取物：拾取后由 BagTaken 状态关闭高亮。
    GirlBag = {
        ClassPath = 'Asset/Blueprint/Prefabs/Triggers/BP_GirlBagPickup.BP_GirlBagPickup_C',
    },
    -- 保安室守点启动装置：仅高亮装置本体网格，守点启动（DefenseStarted=true）后关闭高亮。
    DefenseStart = {
        ClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_ZS_StartPoint.BP_ZS_StartPoint_C',
        HighlightComponents = {'StartMesh'},
    },
    -- 保安室展示商品「沙漠之鹰」：无限库存展示枪，本机成功购买一次或进入操场阶段后关闭高亮。
    DesertEagle = {
        ClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_DisplayCommodity.BP_DisplayCommodity_C',
        CommodityID = 2000000003,
        HighlightComponents = {'DisplayMesh1', 'DisplayMesh2', 'DisplayMesh3'},
    },
    -- 保安室可封板窗户：使用窗点上默认隐藏、无碰撞的四条引导边框网格实现窗框高亮。
    -- 全队完成首次装板或最后一波开放操场出口后关闭高亮并重新隐藏边框网格。
    DefenseWindow = {
        ClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_ZS_WindowPoint.BP_ZS_WindowPoint_C',
        HighlightComponents = {'WindowGuideTop', 'WindowGuideBottom', 'WindowGuideLeft', 'WindowGuideRight'},
        ToggleVisibility = true,
    },
}

return Config
