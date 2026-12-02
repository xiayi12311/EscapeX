-- 客户端播放课桌动画并显示抽屉内容。
local P={}
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local DeskClock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local function valid(o) return o~=nil and KismetSystemLibrary.IsValid(o) end
-- Same server-time base as the focus ring. Do not invent or reuse a missing clock.
local clockWarned=false
local function now()
    local t=DeskClock.ApproxServerNow()
    if t==nil and not clockWarned then
        clockWarned=true
        ugcprint('[DeskSearch] presentation clock unavailable; awaiting valid time')
    elseif t~=nil then clockWarned=false end
    return t
end
local function stopTimer(a)
    if a.DeskVisualTimer then UGCTimerUtility.RemoveLuaTimer(a.DeskVisualTimer) end
    a.DeskVisualTimer=nil
end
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
local function closeUI(a)
    if valid(a.DeskProgressUI) then a.DeskProgressUI:RemoveFromParent() end
    a.DeskProgressUI=nil
end
local function stopSequence(a)
    local sequence=a.DeskOpenSequence
    if valid(sequence) and valid(sequence.SequencePlayer) then sequence:StopPlay() end
end

local function startSequence(a)
    local sequence=a.DeskOpenSequence
    assert(valid(sequence),'[DeskSearch] 缺少 DeskOpenSequence 组件')
    sequence:StartPlay(0,true)
    local player=sequence.SequencePlayer
    assert(valid(player) and player:GetLength()>0,'[DeskSearch] 课桌 AS 播放器或时间轴无效')
    return player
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

-- 内容物贴在抽屉内底，与 Drawer 一起移动。
local CONTENT_Y=-0.8
local CONTENT_FLOOR_Z=57.6
local function contentZ(a)
    return CONTENT_FLOOR_Z+(a.DeskContentHeight or 0.005)*50
end
local function ensureContentAttached(a)
    if not valid(a.DeskContent) or not valid(a.Drawer) then return false end
    -- DeskContent is presentation-only. Visibility changes do not disable physics,
    -- and the placeholder Cube otherwise contributes a 100cm BlockAll collision.
    a.DeskContent:SetCollisionEnabled(0)
    if a.DeskContent.AttachParent==a.Drawer then return true end
    local attached=a.DeskContent:K2_AttachToComponent(a.Drawer,'',2,2,2,false)
    if not attached then
        ugcprint('[DeskSearch] ERROR: DeskContent could not attach to Drawer')
        return false
    end
    return true
end
local function contentAt(a)
    a.DeskContent:K2_SetRelativeLocation({X=0,Y=CONTENT_Y,Z=contentZ(a)},false,{},true)
end
local function drawerAt(a,opened)
    if a.DeskDrawerOpened~=opened then
        seekDrawer(a,opened)
        a.DeskDrawerOpened=opened
    end
    if valid(a.DeskContent) then
        if ensureContentAttached(a) then
            contentAt(a)
            a.DeskContent:SetVisibility(opened and not a.DeskContentItemBacked,false)
        end
    end
end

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
    a.DeskVisualSignature=signature; a.DeskVisualVersion=version; a.DeskVisualRevision=s.Revision or 0
    local outcome=Config.Outcomes[s.FinalOutcomeId]
    a.DeskContentItemBacked=outcome and (outcome.ItemId~=nil or outcome.HideContent==true) or false
    if outcome and not a.DeskContentItemBacked and outcome.ContentScale and valid(a.DeskContent) then
        a.DeskContent:SetRelativeScale3D(outcome.ContentScale)
        a.DeskContentHeight=outcome.ContentScale.Z
    end
    if a.DeskContentItemBacked and valid(a.DeskContent) then
        a.DeskContent:SetVisibility(false,false)
    end
    closeUI(a)
    if s.State=='Opening' then ensureTimer(a) else stopTimer(a) end
    if s.State=='Closed' or s.State=='Searching' then
        drawerAt(a,false)
    elseif s.State=='Opening' then
        stopSequence(a)
        a.DeskDrawerOpened=nil
        local duration=s.OpenDuration or 1
        local elapsed=math.max(0,openingNow-(s.OpenStartTime or openingNow))
        if elapsed<duration then
            local player=startSequence(a)
            local length=player:GetLength()
            player:SetPlayRate(length/duration)
            player:JumpToPosition(player:GetPlaybackStartSeconds()+length*elapsed/duration)
        else
            drawerAt(a,true)
        end
    elseif s.State=='Opened' then
        drawerAt(a,true)
    end
end

function P.Update(a)
    local s=a.DeskState
    if not s then return end
    if (s.Revision or 0)<(a.DeskVisualRevision or 0) then return end
    P.Apply(a,s)
    if s.State=='Opening' then
        local currentTime=now()
        if currentTime==nil then return end
        local elapsed=currentTime-(s.OpenStartTime or currentTime)
        if elapsed>=(s.OpenDuration or 1) then
            -- 在等待 Opened 快照期间也保持抽屉开到最后一帧。
            drawerAt(a,true)
        elseif elapsed>=(s.RevealOffset or 0.8) then
            if valid(a.DeskContent) and not a.DeskContentItemBacked then
                contentAt(a)
                a.DeskContent:SetVisibility(true,false)
            end
        end
    end
end

function P.Begin(a)
    a.DeskVisualSignature=nil
    P.Apply(a,a.DeskState)
end

function P.End(a)
    stopTimer(a)
    closeUI(a); stopSequence(a)
end

return P
