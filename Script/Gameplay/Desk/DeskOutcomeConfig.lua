-- Placeholder content/text: replace resources before production acceptance.
local classroomGoal = 10
local libraryKey = 8310000
local Config = {
    ClassroomProgress = {
        Goal = classroomGoal,
        CaptureLoss = 3,
        CaptureHint = '课桌顺序被打乱了',
        HintSeconds = 2,
        BoundHint = '你被绑住了!等待队友帮助或等待自行解救',
        HintFadeSeconds = 0.2,
        CompletionDisplaySeconds = 2,
        CompletionFadeSeconds = 0.2,
        CompletionKeyItemId = libraryKey,
        CompletionRewards = {{ItemId=8310003,Count=1},{ItemId=libraryKey,Count=1}},
        TeacherReturn = {
            ArrivalRadius = 75,
            MoveStopRadius = 20,
            RepathSeconds = 0.8,
            StalledSpeed = 20,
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
    Pools = {Default={{Id='Ordinary',Weight=80},{Id='Strange',Weight=20}}},
    Outcomes = {
        Ordinary={Label='普通物件',ContentScale={X=0.1,Y=0.1,Z=0.1},Effects={}},
        Strange={Label='异常物件',ContentScale={X=0.2,Y=0.05,Z=0.08},Effects={{Type='UI',Audience='Searcher',Text='抽屉里似乎有什么动静……'}}},
        NoteEvent_05={Label='纸条：上半张',IsNote=true,ItemId=8310002,ContentScale={X=0.16,Y=0.12,Z=0.005},Effects={{Type='Broadcast',Audience='All',Text='你们发现了第一张纸条。'}}},
        ClassroomComplete={Label='关键证据已集齐',HideContent=true},
    },
}

function Config.Roll(poolId,random)
    local pool=Config.Pools[poolId or 'Default']
    if not pool then return nil end
    local total=0
    for _,entry in ipairs(pool) do
        if entry.Weight>0 and Config.Outcomes[entry.Id] then total=total+entry.Weight end
    end
    if total<=0 then return nil end
    local value=(random or math.random)()*total
    for _,entry in ipairs(pool) do
        if entry.Weight>0 and Config.Outcomes[entry.Id] then
            value=value-entry.Weight
            if value<0 then return entry.Id end
        end
    end
    return pool[#pool].Id
end

return Config
