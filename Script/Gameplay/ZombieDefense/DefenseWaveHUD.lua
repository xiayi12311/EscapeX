-- 守点客户端适配器。波次数据进入全局阶段 HUD，原有 Boss 血条继续单独挂载。
local World = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWorldPoints')
local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local GlobalHUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local M = {}
local StageKey = 'zombie-defense'
local EventText = {
    PlaygroundGather = {'守点完成','请全员前往操场'},
    BossAppeared = {'变异班主任已出现','操场入口已封锁'},
    BossDefeated = {'变异班主任已击败'},
    Completed = {'守点完成'},
    Failed = {'守点失败'},
}
M.Config = {WidgetClassPath='Asset/UI/ZombieSurvival/WBP_ZS_StatusHUD.WBP_ZS_StatusHUD_C',
    RefreshSeconds=0.2, ZOrder=15}
local current
-- 校验启动点、Boss 和 HUD 控件的引擎引用。
local function valid(o) return o and KismetSystemLibrary.IsValid(o) end
-- 从本地已同步的 Boss 身上读取血量比例。
local function bossHealthPercent(c)
    local boss = c.boss
    if not valid(boss) or not UGCGenericCharacterSystem.IsAlive(boss) then
        c.boss = nil
        for _, actor in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(c.pc, c.bossClass)) do
            if valid(actor) and UGCGenericCharacterSystem.IsAlive(actor) then
                c.boss = actor
                break
            end
        end
        boss = c.boss
    end
    if not boss then return nil end

    local health = UGCGenericCharacterSystem.GetHealth(boss)
    local maxHealth = UGCGenericCharacterSystem.GetHealthMax(boss)
    if health <= 0 or maxHealth <= 0 then return nil end
    return math.min(1, health / maxHealth)
end

-- 使用复制快照中的遭遇和局次记录已播事件，避免 Actor 引用变化后重复弹窗。
local function showDefenseEvent(c, encounterId, data)
    local event = EventText[data.Event]
    if not event then return end
    local runId = assert(data.RunId, '[ZombieHUD] Event missing run ID: '..encounterId..'/'..data.Event)
    local runs = c.seen[encounterId]
    if not runs then
        runs = {}
        c.seen[encounterId] = runs
    end
    local events = runs[runId]
    if not events then
        events = {}
        runs[runId] = events
    end
    if events[data.Event] then return end
    events[data.Event] = true
    GlobalHUD.Important(c.pc,event[1],event[2])
end

-- 守点成功且已进入 Boss 战或失败时清除阶段；等待全员进操场期间保留阶段引导，仍接收 Boss 和结算事件。
local function updateDefenseStage(c)
    local stage, stageId
    for _, point in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(c.pc,c.class)) do
        if valid(point) and point.Enabled==true then
            -- 组件可能晚于复制回调才完成创建。相同进度会由装置自身去重。
            point:RefreshChargeDisplay()
        end
        local active=valid(point) and point.Enabled==true and point.DefenseStarted==true
        if active then
            local data=point.DefenseHUDState
            if data and data.Phase then
                -- 客户端按复制到本地的装置区分提示，地图场次查询仅在服务器生效。
                local id=KismetSystemLibrary.GetPathName(point)
                local gathering=data.Phase=='Succeeded' and data.BossState=='WaitingPlayground'
                local finished=(data.Phase=='Succeeded' and not gathering) or data.Phase=='Failed'
                if not finished and (not stage or id<stageId) then
                    stage,stageId=data,id
                end
                showDefenseEvent(c,id,data)
            end
        end
    end
    local gathering=stage and stage.Phase=='Succeeded' and stage.BossState=='WaitingPlayground'
    local title=gathering and '前往操场' or (stage and '守住装置' or nil)
    local count=stage and stage.CountText
    local percent=stage and (gathering
        and ((stage.PlaygroundTotal and stage.PlaygroundTotal>0)
            and math.min(1,(stage.PlaygroundInside or 0)/stage.PlaygroundTotal) or 0)
        or stage.Percent)
    local fractions=(not gathering) and stage and stage.WaveStartFractions or nil
    local reached=(not gathering) and stage and stage.ReachedWaves or nil
    if stageId==c.stageId and title==c.title and count==c.count and percent==c.percent
        and fractions==c.fractions and reached==c.reached then return end
    c.stageId,c.title,c.count,c.percent=stageId,title,count,percent
    c.fractions,c.reached=fractions,reached
    GlobalHUD.SetStage(c.pc, StageKey, stage and {Priority=20, Title=title,
        CountText=count, Percent=percent, HideHint=true,
        MarkerFractions=fractions, ReachedMarkers=reached} or nil, true)
end

-- 从追逐的服务端完成快照解锁金币栏，独立于防守装置，也支持晚加入。
local function updateGold(c)
    local gs = UGCGameSystem.GetGameState()
    local progress = valid(gs) and gs.GymChaseProgress
    local state = progress and progress.Phase == 'Complete' and UGCGameSystem.GetLocalPlayerState()
    GlobalHUD.SetGold(c.pc, valid(state) and state.SchoolGold or nil)
end

-- 更新金币栏、守点阶段和独立的 Boss 血条。
function M.Update()
    local c = current
    if not c then return end
    updateGold(c)
    updateDefenseStage(c)
    if not valid(c.widget) then return end
    local bossPercent = bossHealthPercent(c)
    if bossPercent ~= c.bossPercent then
        c.widget:SetBossHealth(bossPercent)
        c.bossPercent = bossPercent
    end
    c.widget:SetVisibility(bossPercent ~= nil and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end
-- 启动客户端守点适配器并创建原有 Boss 血条控件。
function M.Begin(pc)
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return false end
    if current then M.End() end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(World.Classes.Start))
    if not class then ugcprint('[ZombieHUD] start class unavailable');return false end
    local bossPath = Catalog.BossEncounters.DefenseMainTest.ClassPath
    local bossClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(bossPath))
    assert(bossClass, '[ZombieHUD] Boss class unavailable')
    local c = {pc=pc,class=class,bossClass=bossClass,seen={}}
    current = c
    c.timer = UGCTimerUtility.CreateLuaTimer(M.Config.RefreshSeconds,M.Update,true)
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(M.Config.WidgetClassPath),function(widget)
        if current ~= c then
            if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        if not valid(widget) then ugcprint('[ZombieHUD] widget unavailable');return end
        c.widget = widget
        widget:SetVisibility(ESlateVisibility.Collapsed)
        widget:AddToViewport(M.Config.ZOrder)
        widget:SetStatus('')
        M.Update()
    end)
    return true
end
-- 移除守点阶段并销毁本地 Boss 血条实例。
function M.End(pc)
    local c = current
    if not c or (pc and pc ~= c.pc) then return end
    current = nil
    GlobalHUD.SetStage(c.pc,StageKey,nil)
    if c.timer then UGCTimerUtility.RemoveLuaTimer(c.timer) end
    if valid(c.widget) then UGCWidgetUtility.DestroyWidget(c.widget) end
end
return M
