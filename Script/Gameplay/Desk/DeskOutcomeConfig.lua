-- DeskSearchService 查询课桌的随机内容物和固定奖励。
-- DeskPresentation 与玩家控制器分别用随机行展示模型和提示。
local classroomGoal = 10
local Config = {
    TeacherClassPath = '/EscapeX/Asset/Blueprint/Prefabs/Monsters/TheHeadTeacher.TheHeadTeacher_C',
    ClientPreloadInterval = 0.10,
    ClassroomProgress = {
        Goal = classroomGoal,
        CaptureLoss = 3,
        CaptureHint = '课桌顺序被打乱了',
        HintSeconds = 2,
        StageTitle = '教室搜查',
        StageHint = '搜索课桌，收集关键线索',
        CompletionTitle = '关键证据已集齐',
        CompletionBody = '你已经收集到了关键线索，赶紧前往体育馆吧',
        CompletionDisplaySeconds = 2,
        CompletionRewards = {{ItemId=8310003,Count=1}},
        TeacherReturn = {
            ArrivalRadius = 75,
            MoveStopRadius = 20,
            RepathSeconds = 0.8,
            StalledSpeed = 20,
            -- 离场给单人/教学场景走基础路径跟随：DetourCrowd 在教室门口窄通道拐角会原地折返卡住。
            UseDetourCrowd = false,
            NavExtent = {X=100,Y=100,Z=250},
        },
    },
    SearchCompletionSkill = {
        ClassPath = 'Asset/Blueprint/Prefabs/Skills/SK_DeskSearchHand.SK_DeskSearchHand_C',
    },
    FixedSearchOutcomes = {[5]='NoteEvent_05', [classroomGoal]='ClassroomComplete'},
    -- Functional count triggers, dispatched by DeskSearchService when an opened
    -- search reaches the count. Outcome rendering stays in FixedSearchOutcomes.
    CountTriggers = {[7]='EnableSecondRoute'},
    -- Count-trigger removals are data driven so the map only owns actor tags.
    TaggedActorRemovals = {
        RemoveClassAirWalls = {Tag='ClassAirWall', ExpectedCount=2},
    },
    Outcomes = {
        NoteEvent_05={Label='纸条：上半张',IsNote=true,ItemId=8310002,ContentScale={X=0.16,Y=0.12,Z=0.005},Effects={{Type='Broadcast',Audience='All',Text='你们发现了第一张纸条。'}}},
        ClassroomComplete={Label='关键证据已集齐',HideContent=true},
    },
}

local tablePath = 'Data/Table/Customized/Desk/DT_DeskContents'
-- 读取随机池的全部行，进教室时也调用此入口提前解码数据表。
function Config.GetContentRows()
    local rows = UGCGameSystem.GetTableData(tablePath)
    if rows == nil then ugcprint('[DeskSearch] ERROR: cannot read '..tablePath) end
    return rows
end

-- 根据结果标识获取固定奖励或随机内容物配置。
function Config.GetOutcome(id)
    if not id then return nil end
    if Config.Outcomes[id] then return Config.Outcomes[id] end
    local row = UGCGameSystem.GetTableDataByRowName(tablePath, id)
    if not row then
        ugcprint('[DeskSearch] ERROR: missing '..tablePath..' row '..tostring(id))
        return nil
    end
    return {ContentRow=row}
end

-- 从启用的数据行按正权重抽取一个结果。
function Config.Roll(poolId, random)
    if poolId and poolId ~= '' and poolId ~= 'Default' then return nil end
    local rows = Config.GetContentRows()
    if not rows then return nil, 'NO_RANDOM_CONTENT' end
    local entries, total = {}, 0
    for key, row in pairs(rows) do
        local id, weight = tostring(key), row.Weight
        if Config.Outcomes[id] or type(weight) ~= 'number' or weight < 0 or weight ~= weight or weight == math.huge then
            ugcprint('[DeskSearch] ERROR: invalid random row or weight: '..id)
        elseif weight > 0 then
            total = total + weight
            entries[#entries+1] = {id=id, upper=total}
        end
    end
    if total == 0 then
        ugcprint('[DeskSearch] ERROR: no active rows in '..tablePath)
        return nil, 'NO_RANDOM_CONTENT'
    end
    local pick = (random or math.random)() * total
    for _, entry in ipairs(entries) do
        if pick < entry.upper then return entry.id end
    end
    return entries[#entries].id
end

return Config
