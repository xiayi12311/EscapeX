-- 许可沿用 EscapeX 项目。集中配置各阶段背景音乐，避免调度逻辑散落硬编码音频路径和时长。
local Config = {
    -- 客户端按固定节拍核对复制状态，发现阶段变化或后台音乐自然结束后再切换。
    RefreshSeconds = 0.1,
    -- 守点 HUD 的进度分布固定以第五波开始时间为终点；音乐前四分钟与四波倒计时对齐。
    DefenseCombatSeconds = 240,
    -- M_Boss 的前半段在 47.6 秒处结束，等待半秒后从 48 秒续入异变后的重鼓段落。
    BossTransitionSilenceSeconds = 0.5,
    Tracks = {
        BGM01 = {
            EventPath = 'Asset/WwiseEvent/BGM01.BGM01',
            DurationMilliseconds = 48100,
            Playback = 'loop',
        },
        MChase = {
            EventPath = 'Asset/WwiseEvent/MChase.MChase',
            DurationMilliseconds = 60080,
            Playback = 'once',
        },
        MGym = {
            EventPath = 'Asset/WwiseEvent/MGym.MGym',
            DurationMilliseconds = 48100,
            Playback = 'loop',
        },
        MDef = {
            EventPath = 'Asset/WwiseEvent/MDef.MDef',
            DurationMilliseconds = 300100,
            Playback = 'once',
        },
        MBoss = {
            EventPath = 'Asset/WwiseEvent/MBoss.MBoss',
            DurationMilliseconds = 96080,
            Playback = 'once',
            Phase1StartMilliseconds = 0,
            Phase1EndMilliseconds = 47600,
            Phase2StartMilliseconds = 48000,
            Phase2EndMilliseconds = 96080,
        },
        MEnd = {
            EventPath = 'Asset/WwiseEvent/MEnd.MEnd',
            DurationMilliseconds = 40100,
            Playback = 'once',
        },
    },
    DefenseStartPointClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_ZS_StartPoint.BP_ZS_StartPoint_C',
}

return Config
