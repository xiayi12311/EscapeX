-- 客户端根据 BP_SearchableDesk 同步的状态播放开屉动画和空间音效，并展示随机物品。
-- Begin、Apply、Update、End 对接蓝图的状态复制和生命周期。
-- DeskOutcomeConfig 提供数据表模型和摆位，DeskClock 提供服务端时间。
local P={}
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local DeskClock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local Sfx=UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
-- 给正常网络延迟留出余量，避免恢复中途动画时补播起步声。
local OpenSoundMaxDelay = 0.25
-- 判断引擎对象是否仍然有效。
local function valid(o) return o~=nil and KismetSystemLibrary.IsValid(o) end
-- 当前客户端的共享缓存由在场课桌持有，最后一张课桌离场时释放。
local warmup
local activeDesks=0
local clockWarned=false

-- 取得这批课桌共享的模型与类引用，也支持早于 Begin 到达的状态复制。
local function getWarmup()
    if not warmup then warmup={meshes={},classes={}} end
    return warmup
end

-- 同一软路径只发一次请求，等待预加载的课桌共用完成回调。
local function loadMesh(cache,path,callback)
    if string.sub(path,1,1)~='/' then path=UGCGameSystem.GetUGCResourcesFullPath(path) end
    local entry=cache.meshes[path]
    if entry then
        if valid(entry.mesh) then
            callback(entry.mesh)
            return
        end
        if entry.waiters then
            entry.waiters[#entry.waiters+1]=callback
            return
        end
    end
    entry={waiters={callback}}
    cache.meshes[path]=entry
    local function onLoaded(mesh)
        if warmup~=cache or not entry.waiters then return end
        local waiters=entry.waiters
        entry.waiters=nil
        if valid(mesh) then
            entry.mesh=mesh
        else
            cache.meshes[path]=nil
            ugcprint('[DeskWarmup] ERROR: cannot load content mesh '..path)
        end
        for _,notify in ipairs(waiters) do notify(mesh) end
    end
    if UGCObjectUtility.AsyncLoadObject(path,onLoaded,nil)==false then onLoaded(nil) end
end

-- 一次启动一个请求，完成后延迟到后续帧再继续，避免多个首次加载集中在同一帧。
local function startWarmup(cache)
    if cache.started then return end
    cache.started=true
    local tasks={
        {class=UGCGameSystem.GetUGCResourcesFullPath(Config.SearchCompletionSkill.ClassPath)},
        -- 班主任通过组件硬引用控件，加载怪物类时会一并预热其箭头资源。
        {class=Config.TeacherClassPath},
    }
    local index=1
    local function scheduleNext()
        if warmup~=cache then return end
        local task=tasks[index]
        if not task then
            ugcprint('[DeskWarmup] client preload queue finished')
            return
        end
        index=index+1
        cache.timer=UGCTimerUtility.CreateLuaTimer(Config.ClientPreloadInterval,function()
            cache.timer=nil
            if warmup~=cache then return end
            if task.path then
                loadMesh(cache,task.path,scheduleNext)
                return
            end
            local done=false
            local function onLoaded(class)
                if warmup~=cache or done then return end
                done=true
                if valid(class) then
                    cache.classes[task.class]=class
                    ugcprint('[DeskWarmup] class preloaded '..task.class)
                else
                    ugcprint('[DeskWarmup] ERROR: cannot preload '..task.class)
                end
                scheduleNext()
            end
            if UGCObjectUtility.AsyncLoadClass(task.class,onLoaded,nil)==false then onLoaded(nil) end
        end,false)
    end
    cache.timer=UGCTimerUtility.CreateLuaTimer(Config.ClientPreloadInterval,function()
        cache.timer=nil
        if warmup~=cache then return end
        local rows=Config.GetContentRows()
        local seen={}
        for _,row in pairs(rows or {}) do
            local mesh=row.Mesh
            if type(row.Weight)=='number' and row.Weight>0 and mesh then
                if type(mesh)=='string' then
                    if not seen[mesh] then
                        tasks[#tasks+1]={path=mesh}
                        seen[mesh]=true
                    end
                elseif valid(mesh) then
                    -- GetTableData 已解析的硬引用也要持有到课桌离场。
                    cache.meshes[mesh]=mesh
                end
            end
        end
        if rows then ugcprint('[DeskWarmup] client content table prepared') end
        scheduleNext()
    end,false)
end
-- 与搜索交互共用服务端时间，时钟未就绪时等待下次更新。
local function now()
    local t=DeskClock.ApproxServerNow()
    if t==nil and not clockWarned then
        clockWarned=true
        ugcprint('[DeskSearch] presentation clock unavailable; awaiting valid time')
    elseif t~=nil then clockWarned=false end
    return t
end
-- 移除当前课桌的表现更新计时器。
local function stopTimer(a)
    if a.DeskVisualTimer then UGCTimerUtility.RemoveLuaTimer(a.DeskVisualTimer) end
    a.DeskVisualTimer=nil
end
-- 开屉和飞起期间共用同一个表现计时器。
local function ensureTimer(a)
    if a.DeskVisualTimer then return end
    a.DeskVisualTimer=UGCTimerUtility.CreateLuaTimer(0.05,function()
        if not valid(a) then return end
        local ok,err=pcall(P.Update,a)
        if not ok and not a.DeskVisualError then
            a.DeskVisualError=true; ugcprint('[DeskSearch] Presentation error: '..tostring(err))
        end
    end,true)
end
-- 清理当前课桌旧版读条界面。
local function closeUI(a)
    if valid(a.DeskProgressUI) then a.DeskProgressUI:RemoveFromParent() end
    a.DeskProgressUI=nil
end
-- 停止当前课桌的开屉序列。
local function stopSequence(a)
    local sequence=a.DeskOpenSequence
    if valid(sequence) and valid(sequence.SequencePlayer) then sequence:StopPlay() end
end

-- 启动序列并取得有效的播放器。
local function startSequence(a)
    local sequence=a.DeskOpenSequence
    assert(valid(sequence),'[DeskSearch] 缺少 DeskOpenSequence 组件')
    sequence:StartPlay(0,true)
    local player=sequence.SequencePlayer
    assert(valid(player) and player:GetLength()>0,'[DeskSearch] 课桌 AS 播放器或时间轴无效')
    return player
end

-- ******同一开屉事件只在收到新开启时播放一次，由新 S_Drawer 接管旧 DeskDrawerOpen 绑定。******
local function playOpenSound(a, eventId, elapsed)
    if not eventId or a.DeskOpenSoundEventId==eventId or elapsed>OpenSoundMaxDelay then return end
    if not valid(a.Drawer) then return end
    a.DeskOpenSoundEventId=eventId
    local location=a.Drawer:K2_GetComponentLocation()
    local rotation=a.Drawer:K2_GetComponentRotation()
    Sfx.PlayAtLocation(a, 'S_Drawer', location, rotation)
end

-- 原地采样开合姿态。序列采用保持状态，停止后保留最后求值的位置。
local function seekDrawer(a,opened)
    local sequence=a.DeskOpenSequence
    local player=valid(sequence) and sequence.SequencePlayer
    if not valid(player) then
        if not opened then return end
        player=startSequence(a)
    end
    local start=player:GetPlaybackStartSeconds()
    player:JumpToPosition(opened and player:GetPlaybackEndSeconds() or start)
    stopSequence(a)
end

-- ******每张课桌只记录一次 DeskContent 的初始位置，避免把上次的物品偏移再加一遍。******
local function initializeContentBase(a)
    if a.DeskContentBaseLocation then return a.DeskContentBaseLocation end
    local component = a.DeskContent
    local motion = a.DeskContentMotion
    if not valid(component) or not valid(motion) or not valid(a.Drawer)
        or component.AttachParent ~= motion or motion.AttachParent ~= a.Drawer then
        ugcprint('[DeskSearch] ERROR: expected Drawer > DeskContentMotion > DeskContent')
        return nil
    end
    component:SetCollisionEnabled(0)
    a.DeskContentMotionBase = motion:GetRelativeTransform()
    local location = component.RelativeLocation
    a.DeskContentBaseLocation = {X=location.X, Y=location.Y, Z=location.Z}
    return a.DeskContentBaseLocation
end

-- 隐藏展示物并归位；先隐藏再停序列，避免停播归位时闪回抽屉。
local function clearContentFlight(a)
    a.DeskContentFlightPending = nil
    a.DeskContentRevealed = nil
    if valid(a.DeskContent) then a.DeskContent:SetVisibility(false,false) end
    if not a.DeskContentFlightPlayer then return end
    a.DeskContentFlightPlayer = nil
    local sequence = a.DeskContentFlightSequence
    if valid(sequence) and valid(sequence.SequencePlayer) then sequence:StopPlay() end
    if valid(a.DeskContentMotion) and a.DeskContentMotionBase then
        a.DeskContentMotion:K2_SetRelativeTransform(a.DeskContentMotionBase,false,{},true)
    end
end

-- 消耗本次开屉的起飞资格。未加载完成的模型不在开屉结束后补播。
local function startContentFlight(a)
    if not a.DeskContentFlightPending then return end
    a.DeskContentFlightPending = nil
    a.DeskContentRevealed = nil
    if not a.DeskContentReady or not valid(a.DeskContent) then return end
    local sequence = a.DeskContentFlightSequence
    assert(valid(sequence),'[DeskSearch] 缺少 DeskContentFlightSequence 组件')
    sequence:StartPlay(0,true)
    local player = sequence.SequencePlayer
    assert(valid(player) and player:GetLength()>0,'[DeskSearch] 内容物 AS 播放器或时间轴无效')
    a.DeskContentFlightPlayer = player
    a.DeskContent:SetVisibility(true,false)
    ensureTimer(a)
end

-- 根据最终结果换模型并应用表内位姿，关桌时清空模型并归位。
local function prepareContent(a, s)
    local component = a.DeskContent
    if not valid(component) then
        ugcprint('[DeskSearch] ERROR: missing DeskContent component')
        return
    end
    -- 同一次开启从 Opening 进入 Opened 时复用设置；重置时清掉上次的模型。
    local id, version = s.FinalOutcomeId, s.ResetVersion or 0
    if a.DeskContentVersion == version and a.DeskContentId == id then return end
    a.DeskContentVersion, a.DeskContentId, a.DeskContentReady = version, id, false
    local request={}
    a.DeskContentRequest=request
    component:SetVisibility(false,false)
    component:SetStaticMesh(nil)
    local base = initializeContentBase(a)
    if not base then return end
    if not id then
        component:K2_SetRelativeLocation(base,false,{},true)
        return
    end
    local outcome = Config.GetOutcome(id)
    local row = outcome and outcome.ContentRow
    if not row then return end
    local function applyMesh(mesh)
        -- 复制重置或销毁先到时，旧请求不能把模型写回新一轮抽屉。
        if not valid(a) or a.DeskContentRequest~=request or not valid(component) then return end
        if not valid(mesh) then
            ugcprint('[DeskSearch] ERROR: DT_DeskContents missing Mesh for '..tostring(id))
            return
        end
        local offset = row.Offset
        component:K2_SetRelativeLocation({X=base.X+offset.X,Y=base.Y+offset.Y,Z=base.Z+offset.Z},false,{},true)
        component:K2_SetRelativeRotation(row.Rotation,false,{},true)
        component:SetRelativeScale3D(row.Scale)
        a.DeskContentReady = component:SetStaticMesh(mesh)
        if not a.DeskContentReady then
            ugcprint('[DeskSearch] ERROR: could not set Mesh for '..tostring(id))
        end
    end
    if type(row.Mesh)=='string' then loadMesh(getWarmup(),row.Mesh,applyMesh)
    else applyMesh(row.Mesh) end
end

-- 采样抽屉开合姿态。只有落到开屉末帧后，才允许播放独立的飞起序列。
local function drawerAt(a,opened)
    if a.DeskDrawerOpened~=opened then
        seekDrawer(a,opened)
        a.DeskDrawerOpened=opened
    end
    if opened then startContentFlight(a) end
end

-- 应用服务端新状态，拒绝落后于当前版本的快照。
function P.Apply(a,s)
    if not s then return end
    local version=s.ResetVersion or 0
    if a.DeskVisualVersion and version<a.DeskVisualVersion then return end
    if (s.Revision or 0)<(a.DeskVisualRevision or 0) then return end
    local signature=version..':'..tostring(s.InteractionId)..':'..tostring(s.State)
    if signature==a.DeskVisualSignature then return end
    local openingNow
    if s.State=='Opening' then
        openingNow=now()
        if openingNow==nil then ensureTimer(a); return end
    end
    local hadDeskSnapshot=(a.DeskVisualRevision or 0)>0
    if a.DeskVisualVersion~=version or s.State=='Closed' or s.State=='Searching' then
        clearContentFlight(a)
    end
    a.DeskVisualSignature=signature; a.DeskVisualVersion=version; a.DeskVisualRevision=s.Revision or 0
    prepareContent(a,s)
    closeUI(a)
    if s.State=='Opening' then ensureTimer(a) end
    if s.State=='Closed' or s.State=='Searching' then
        -- 抽屉由打开状态合上或班主任抓捕集体重置时播放 S_Shut（内置 0.25s 冷却合并集体关桌为一声）。
        if hadDeskSnapshot and a.DeskDrawerOpened == true and valid(a.Drawer) then
            Sfx.PlayAtLocation(a, 'S_Shut', a.Drawer:K2_GetComponentLocation(), a.Drawer:K2_GetComponentRotation())
        end
        drawerAt(a,false)
    elseif s.State=='Opening' then
        stopSequence(a)
        a.DeskDrawerOpened=nil
        local duration=s.OpenDuration or 1
        local elapsed=math.max(0,openingNow-(s.OpenStartTime or openingNow))
        if elapsed<duration then
            -- 首次看到已在开屉的课桌时只恢复抽屉姿态，不补播内容物。
            a.DeskContentFlightPending = hadDeskSnapshot and s.OpenEventId~=nil
            local player=startSequence(a)
            local length=player:GetLength()
            player:SetPlayRate(length/duration)
            player:JumpToPosition(player:GetPlaybackStartSeconds()+length*elapsed/duration)
            if hadDeskSnapshot then playOpenSound(a,s.OpenEventId,elapsed) end
        else
            drawerAt(a,true)
        end
    elseif s.State=='Opened' then
        drawerAt(a,true)
    end
    if s.State~='Opening' and not a.DeskContentFlightPlayer then stopTimer(a) end
end

-- 按服务端开启时间推动揭示，必要时直接采样结束帧。
function P.Update(a)
    local s=a.DeskState
    if not s then return end
    if (s.Revision or 0)<(a.DeskVisualRevision or 0) then return end
    P.Apply(a,s)
    local flightPlayer=a.DeskContentFlightPlayer
    if flightPlayer and (not valid(flightPlayer) or not flightPlayer:IsPlaying()) then
        clearContentFlight(a)
    end
    if s.State=='Opening' and not a.DeskDrawerOpened then
        local currentTime=now()
        if currentTime==nil then return end
        local elapsed=currentTime-(s.OpenStartTime or currentTime)
        if elapsed>=(s.OpenDuration or 1) then
            -- 在等待 Opened 快照期间也保持抽屉开到最后一帧。
            drawerAt(a,true)
        elseif a.DeskContentFlightPending and not a.DeskContentRevealed
            and elapsed>=(s.RevealOffset or 0.8) and a.DeskContentReady and valid(a.DeskContent) then
            a.DeskContentRevealed=true
            a.DeskContent:SetVisibility(true,false)
        end
    end
    if not a.DeskContentFlightPlayer and (s.State~='Opening' or a.DeskDrawerOpened) then
        stopTimer(a)
    end
end

-- 在首次应用状态前记录蓝图实例的内容物基准位置。
function P.Begin(a)
    if not a.DeskPresentationActive then
        a.DeskPresentationActive=true
        activeDesks=activeDesks+1
    end
    startWarmup(getWarmup())
    initializeContentBase(a)
    a.DeskVisualSignature=nil
    P.Apply(a,a.DeskState)
end

-- 课桌离开场景时停止计时器和序列。
function P.End(a)
    a.DeskContentRequest=nil
    if a.DeskPresentationActive then
        a.DeskPresentationActive=nil
        activeDesks=activeDesks-1
        if activeDesks==0 and warmup then
            if warmup.timer then UGCTimerUtility.RemoveLuaTimer(warmup.timer) end
            warmup=nil
        end
    end
    stopTimer(a)
    clearContentFlight(a)
    closeUI(a); stopSequence(a)
end

return P
