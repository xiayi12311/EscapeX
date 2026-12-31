-- 课桌服务端入口，负责注册、搜索、重置及揭示结算。
-- DeskSearchManager 管理状态，DeskOutcomeConfig 提供结果，玩家控制器展示提示，
-- DeskRewards 向参赛玩家发放固定物品。
local Manager=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskSearchManager')
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local DeskClock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local TeacherSpawner=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskTeacherSpawner')
local Rewards=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskRewards')
local Class2Gym=UGCGameSystem.UGCRequire('Script.Gameplay.Gym.Class2Gym')
local Service={}
local Inventory=UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.Inventory')
local VoiceOver=UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local Sfx=UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')

local function valid(obj)
    return obj~=nil and KismetSystemLibrary.IsValid(obj)
end

local function log(text) ugcprint('[DeskSearch] '..text) end

local function publishProgress(gm, hint, hintUntil)
    local state=UGCGameSystem.GetGameState()
    if not valid(state) then
        log('ERROR: GameState unavailable for classroom progress')
        return false,'GAME_STATE_UNAVAILABLE'
    end
    local count=gm.DeskSearchManager:GetOpenedCount()
    local completed=gm.DeskSearchManager.ClassroomCompleted==true
    local previous=state.ClassroomSearchProgress
    if not hint and previous and previous.Active and previous.Count==count and previous.Completed==completed then return true end
    -- 进度和提示一起复制，后续搜桌不会提前清掉正在显示的提示。
    state.ClassroomSearchProgress={
        Active=true,
        Started=count>0 or (previous and previous.Started==true) or false,
        Count=count,
        Completed=completed,
        Hint=hint or (previous and previous.Hint),
        HintUntil=hintUntil or (previous and previous.HintUntil),
    }
    return true
end

local function cancelEffect(gm,actor)
    local timer=gm.DeskEffectTimers and gm.DeskEffectTimers[actor]
    if timer then UGCTimerUtility.RemoveLuaTimer(timer); gm.DeskEffectTimers[actor]=nil end
end

-- 在揭示时校验开桌事件，再发送随机提示或办理固定奖励。
local function scheduleEffects(gm,actor,data)
    local outcome=Config.GetOutcome(data.FinalOutcomeId)
    if not outcome then return end
    local hasEffects=outcome.Effects and #outcome.Effects>0
    if not outcome.ContentRow and not hasEffects and outcome.ItemId==nil then return end
    cancelEffect(gm,actor)
    gm.DeskEffectTimers[actor]=UGCTimerUtility.CreateLuaTimer(data.RevealOffset or 0.8,function()
        if not valid(gm) or not gm.DeskSearchManager or not valid(actor) then return end
        gm.DeskEffectTimers[actor]=nil
        local current=gm.DeskSearchManager:GetSnapshot(data.DeskId)
        if not current or current.ResetVersion~=data.ResetVersion or current.OpenEventId~=data.OpenEventId then return end
        -- ******随机陈列物只通知搜索者，固定物品才交给入包服务。******
        if outcome.ContentRow then
            local pc=UGCGameSystem.GetPlayerControllerByPlayerKey(data.SearcherPlayerId)
            if valid(pc) then
                UnrealNetwork.CallUnrealRPC(pc,pc,'ClientDeskContentFound',data.FinalOutcomeId)
            end
            log('Revealed event='..tostring(data.OpenEventId)..' outcome='..tostring(data.FinalOutcomeId))
            return
        end
        if outcome.ItemId then
            Rewards.Enqueue(gm,data.OpenEventId,outcome.ItemId,outcome.PickupCount or 1)
            if outcome.IsNote then
                Sfx.PlayForPlayer(data.SearcherPlayerId, 'S_Paper')
            end
        end
        for _,effect in ipairs(outcome.Effects or {}) do
            -- 处理固定结果关联的文字通知。
            local recipients={}
            if effect.Audience=='All' then recipients=UGCGameSystem.GetAllPlayerController(false)
            else
                local pc=UGCGameSystem.GetPlayerControllerByPlayerKey(data.SearcherPlayerId)
                if valid(pc) then recipients={pc} end
            end
            if effect.Text then
                for _,pc in pairs(recipients) do
                    if valid(pc) then pc:RPC_Client_PopupTip(effect.Text) end
                end
            end
        end
        log('Revealed event='..tostring(data.OpenEventId)..' outcome='..tostring(data.FinalOutcomeId))
    end,false)
end

local function validate(actor,key,radius)
    if not valid(actor) then return false,'DESK_DESTROYED' end
    local pc=UGCGameSystem.GetPlayerControllerByPlayerKey(key)
    local pawn=UGCGameSystem.GetPlayerPawnByPlayerKey(key)
    if not valid(pc) or not valid(pawn) then return false,'PLAYER_UNAVAILABLE' end
    if not UGCPlayerStateSystem.IsAlive(key) or UGCPlayerStateSystem.IsExit(key) then
        return false,'PLAYER_DEAD_OR_EXITED'
    end
    -- 兼容已有课桌的姿态开关，站立、冲刺和蹲姿都能搜索。
    if actor.DeskRequireStanding and pawn.PoseState~=ESTEPoseState.Stand
        and pawn.PoseState~=ESTEPoseState.Sprint
        and pawn.PoseState~=ESTEPoseState.Crouch then return false,'NOT_STANDING' end
    if not valid(actor.SearchArea) then return false,'MISSING_SEARCH_AREA' end
    local point=actor.SearchArea:K2_GetComponentLocation()
    local pos=pawn:K2_GetActorLocation()
    local x,y,z=pos.X-point.X,pos.Y-point.Y,pos.Z-point.Z
    local areaRadius=actor.SearchArea:GetScaledSphereRadius()
    if x*x+y*y+z*z>math.min(radius,areaRadius)^2 then return false,'TOO_FAR' end
    return true
end

local function itemExists(gm,itemId)
    if Rewards.HasPending(gm,itemId) then return true end
    local wrappers=UGCItemSystemV2.GetPickupWrapperListByItemID(itemId,true)
    if wrappers and #wrappers>0 then return true end
    for _,pawn in ipairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        local count=Inventory.Count(pawn,itemId)
        if type(count)=='number' and count>0 then return true end
    end
    return false
end

local function removeTaggedActors(gm, config)
    if not config or type(config.Tag)~='string' or config.Tag=='' then
        log('ERROR: tagged actor removal is missing a tag')
        return 0
    end
    local actors=UGCActorComponentUtility.GetAllActorsWithTag(gm,config.Tag) or {}
    local state=UGCGameSystem.GetGameState()
    if not valid(state) then
        log('ERROR: GameState unavailable for classroom wall removal')
        return 0
    end
    if state.ClassAirWallsRemoved then return 0 end

    local targets={}
    for _,actor in pairs(actors) do
        if valid(actor) then targets[#targets+1]=actor end
    end
    if #targets~=config.ExpectedCount then
        log(string.format('ERROR: classroom wall removal tag=%s expected=%d matched=%d',
            config.Tag,config.ExpectedCount,#targets))
        return 0
    end

    state.ClassAirWallsRemoved=true
    for _,actor in ipairs(targets) do actor:K2_DestroyActor() end
    log(string.format('Removed tagged actors tag=%s matched=%d removed=%d',
        config.Tag,#targets,#targets))
    return #targets
end

function Service.Get(gm)
    if not valid(gm) or not gm:HasAuthority() then return nil,'SERVER_ONLY' end
    return gm.DeskSearchManager
end

local function finishClassroom(gm,data)
    -- 第十次搜索完成先播报找到钥匙与钥匙串叮响（S_Key）；随后班主任离场台词以 Queue 方式接在其后。
    Sfx.PlayAll(gm, 'S_Key')
    VoiceOver.PlayAll(gm, 'VO022')
    TeacherSpawner.BeginReturn(gm,function()
        if removeTaggedActors(gm,Config.TaggedActorRemovals.RemoveClassAirWalls)>0 then
            Class2Gym.OnExitOpened(gm)
        end
    end)
    local settings=Config.ClassroomProgress
    for _,reward in ipairs(settings.CompletionRewards) do
        Rewards.Enqueue(gm,data.OpenEventId..':'..reward.ItemId,reward.ItemId,reward.Count)
    end
    for _,pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if key and key>=0 and not UGCPlayerStateSystem.IsExit(key) then
                UnrealNetwork.CallUnrealRPC(pc,pc,'ClientClassroomSearchCompleted')
            end
        end
    end
end

-- 播放搜索成功动作，优先使用注册课桌时预加载的技能类。
local function playSearchCompletion(gm,playerKey)
    local pawn=UGCGameSystem.GetPlayerPawnByPlayerKey(playerKey)
    if not valid(pawn) then return end
    local settings=Config.SearchCompletionSkill
    local class=gm.DeskCompletionSkillClass
    -- 极早触发或预加载失败时保留原有动作释放路径。
    if not valid(class) then
        class=UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(settings.ClassPath))
    end
    if not valid(class) then
        log('ERROR: desk completion skill unavailable '..settings.ClassPath)
        return
    end
    local skill=UGCPersistEffectSystem.GetSkillsByClass(pawn,class)[1]
    if not valid(skill) then skill=UGCPersistEffectSystem.AddSkillByClass(pawn,class) end
    if not valid(skill) then
        log('ERROR: desk completion skill grant failed, key='..tostring(playerKey))
        return
    end
    if not skill:IsActivating() and skill:CanActivateSkill() then skill:ActivateSkill() end
end

function Service.Setup(gm)
    if not gm:HasAuthority() or gm.DeskSearchManager then return end
    gm.DeskEffectTimers={}
    Rewards.Setup(gm)
    gm.DeskSearchManager=Manager.new({
        now=function() return DeskClock.ServerNow(gm) end,
        roll=function(pool) return Config.Roll(pool) end,
        validate=validate,
        itemExists=function(itemId) return itemExists(gm,itemId) end,
        log=log,
        emit=function(actor,data,kind,reason)
            if valid(actor) then
                -- Replace the whole table; consumers register this one atomic replication field.
                actor.DeskState=data
                if actor.OnDeskServerState then actor:OnDeskServerState(data,kind,reason) end
            end
            if kind=='Reset' or kind=='Removed' then cancelEffect(gm,actor)
            elseif kind=='Opened' then
                publishProgress(gm)
                TeacherSpawner.OnCompleted(gm,data.CompletedSearchCount)
                local action=Config.CountTriggers and Config.CountTriggers[data.CompletedSearchCount]
                if action=='EnableSecondRoute' then
                    TeacherSpawner.OnRouteMilestone(gm)
                elseif action then
                    log('Unknown count trigger '..tostring(action))
                end
                if data.CompletedSearchCount==Config.ClassroomProgress.Goal then
                    finishClassroom(gm,data)
                else
                    scheduleEffects(gm,actor,data)
                end
                playSearchCompletion(gm,data.SearcherPlayerId)
            end
            log(string.format('desk=%s version=%s interaction=%s state=%s event=%s reason=%s count=%d epoch=%d',
                tostring(data.DeskId),tostring(data.ResetVersion),tostring(data.InteractionId),
                tostring(data.State),kind,tostring(reason),gm.DeskSearchManager:GetOpenedCount(),
                gm.DeskSearchManager.CounterEpoch))
        end,
    },Config)
    gm.DeskSearchTimer=UGCTimerUtility.CreateLuaTimer(0.1,function()
        if not valid(gm) or not gm.DeskSearchManager then return end
        gm.DeskSearchManager:Update()
        TeacherSpawner.UpdateReturn(gm)
    end,true,'EscapeX.DeskSearch.Update')
    log('Server service initialized')
end

function Service.Shutdown(gm)
    for _,timer in pairs(gm.DeskEffectTimers or {}) do UGCTimerUtility.RemoveLuaTimer(timer) end
    gm.DeskEffectTimers={}
    Rewards.Shutdown(gm)
    if gm.DeskSearchTimer then
        UGCTimerUtility.RemoveLuaTimer(gm.DeskSearchTimer)
        gm.DeskSearchTimer=nil
    end
    gm.DeskSearchManager=nil
    gm.DeskContentsPrepared=nil
    gm.DeskCompletionSkillClass=nil
end

function Service.Register(gm,actor,id,options)
    local m,reason=Service.Get(gm)
    if not m then return false,reason or 'SERVICE_NOT_READY' end
    if not valid(actor) then return false,'INVALID_DESK' end
    local ok,detail=m:Register(actor,id,options)
    m:FlushEvents()
    if ok then
        if not gm.DeskContentsPrepared then
            -- 首张课桌进场时先解码表，避免搜索成功帧承担首次读表。
            gm.DeskContentsPrepared = true
            Config.GetContentRows()
            local path=UGCGameSystem.GetUGCResourcesFullPath(Config.SearchCompletionSkill.ClassPath)
            local function onLoaded(class)
                if not valid(gm) or gm.DeskSearchManager~=m then return end
                if valid(class) then
                    gm.DeskCompletionSkillClass=class
                    log('Desk completion skill preloaded')
                else
                    log('ERROR: could not preload desk completion skill '..path)
                end
            end
            if UGCObjectUtility.AsyncLoadClass(path,onLoaded,nil)==false then onLoaded(nil) end
        end
        publishProgress(gm)
    end
    return ok,detail
end

function Service.StartSearch(gm,actor,pc)
    local m,reason=Service.Get(gm)
    if not m then return false,reason or 'SERVICE_NOT_READY' end
    if not valid(pc) then return false,'INVALID_PLAYER' end
    local d=m:FindActor(actor)
    if not d then return false,'UNKNOWN_DESK' end
    local key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if key==nil or key<0 then return false,'INVALID_PLAYER_KEY' end
    local ok,detail,version=m:StartSearch(d.id,key)
    m:FlushEvents()
    return ok,detail,version
end

function Service.GetOpenedCount(gm)
    local m,reason=Service.Get(gm)
    if not m then return nil,reason or 'SERVICE_NOT_READY' end
    return m:GetOpenedCount()
end

function Service.CancelPlayer(gm,pc,reason)
    local m,detail=Service.Get(gm)
    if not m then return false,detail or 'SERVICE_NOT_READY' end
    if not valid(pc) then return false,'INVALID_PLAYER' end
    local key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    local id=m.players[key]
    if not id then return true end
    local d=m.desks[id]
    if not d then return false,'UNKNOWN_DESK' end
    local ok,result=m:CancelSearch(id,d.version,d.interaction,reason or 'PLAYER_CANCELLED')
    m:FlushEvents()
    return ok,result
end

function Service.ResetOpenedCount(gm)
    local m,reason=Service.Get(gm)
    if not m then return false,reason or 'SERVICE_NOT_READY' end
    local previous=m:GetOpenedCount()
    local ok=m:ResetOpenedCount()
    if ok and next(m.desks) then publishProgress(gm) end
    log(string.format('Count reset from=%d to=%d epoch=%d',previous,m:GetOpenedCount(),m.CounterEpoch))
    return ok
end

function Service.ResetDesk(gm,actor)
    local m,reason=Service.Get(gm)
    if not m then return false,reason or 'SERVICE_NOT_READY' end
    local ok,detail=m:ResetDesk(actor)
    m:FlushEvents()
    return ok,detail
end

function Service.ResetAllDesks(gm)
    local m,reason=Service.Get(gm)
    if not m then return false,reason or 'SERVICE_NOT_READY' end
    local ok,detail=m:ResetAllDesks()
    m:FlushEvents()
    return ok,detail
end

function Service.ShowProgressHint(gm,text)
    local m,reason=Service.Get(gm)
    if not m then return false,reason end
    if not next(m.desks) then return false,'CLASSROOM_UNAVAILABLE' end
    if type(text)~='string' or text=='' then return false,'INVALID_PROGRESS_HINT' end
    local now=DeskClock.ServerNow(gm)
    if not now then return false,'CLOCK_UNAVAILABLE' end
    return publishProgress(gm,text,now+Config.ClassroomProgress.HintSeconds)
end

function Service.ApplyCapturePenalty(gm)
    local m,reason=Service.Get(gm)
    if not m then return false,reason end
    local state=UGCGameSystem.GetGameState()
    if m.ClassroomCompleted or not next(m.desks) or (valid(state) and state.ClassAirWallsRemoved) then return true end
    local settings=Config.ClassroomProgress
    local before=m:GetOpenedCount()
    local after=math.max(0,before-settings.CaptureLoss)
    assert(m:SetOpenedCount(after),'invalid classroom progress after capture')
    local hinted,detail=Service.ShowProgressHint(gm,settings.CaptureHint)
    if not hinted then
        log('ERROR: capture progress hint unavailable: '..tostring(detail))
        publishProgress(gm)
    end
    local reset,failed=Service.ResetAllDesks(gm)
    if not reset then
        for _,desk in ipairs(failed) do
            log('ERROR: capture shuffle desk='..tostring(desk.DeskId)..' reason='..tostring(desk.Reason))
        end
        return false,'DESK_SHUFFLE_FAILED'
    end
    log(string.format('Capture shuffled desks, progress %d -> %d',before,after))
    return true
end

function Service.Unregister(gm,actor)
    local m,reason=Service.Get(gm)
    if not m then return false,reason or 'SERVICE_NOT_READY' end
    local ok,detail=m:Unregister(actor)
    m:FlushEvents()
    return ok,detail
end

return Service
