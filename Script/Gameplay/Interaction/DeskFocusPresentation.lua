-- Local focus and interaction display. The desk service remains authoritative: this file
-- only decides what the local player is aiming at, and draws server-owned state.
local FocusState=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.FocusState')
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.InteractionConfig')
local DeskClock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local M={}
local current=nil
local holdSequence=0
local occupiedPosts=setmetatable({},{__mode="k"})
-- Ownership: the player controller lives for the whole local session while pawns come and
-- go, so a controller-side watch loop decides when the layer runs. Hooking the pawn's
-- ReceiveBeginPlay alone was measured to fail (PIE 2026-10-27: the first pawn started a
-- session, the replacement pawn never did, and the old pawn's EndPlay tore the layer down
-- silently, killing the ring 39s into the session).
local watched=nil
local monitorTimer=nil
local LOG='[DeskFocus]'
local function valid(o) return o~=nil and KismetSystemLibrary.IsValid(o) end
local function log(text) ugcprint(LOG..' '..tostring(text)) end
local function cancelHold(c)
    local hold=c.hold
    if not hold then return end
    c.hold=nil
    if valid(c.controller) and valid(hold.actor) then
        if hold.rescueId then
            UnrealNetwork.CallUnrealRPC(c.controller,c.controller,'ServerCancelRescue',hold.actor,hold.rescueId,hold.sequence)
        else
            UnrealNetwork.CallUnrealRPC(c.controller,c.controller,'ServerCancelDeskSearch',hold.actor,hold.sequence)
        end
    end
end
local function outline(actor,on)
    if valid(actor) then
        UGCGameSystem.DrawOutline(actor,on,Config.OutlineThickness,Config.OutlineColor)
    end
end

-- A camera that is not ready is normal for the first frames after a pawn spawns; it is
-- not an error and must not be treated as "no target".
local function cameraRay(c)
    local pc=c.controller
    if not valid(pc) or not valid(pc.PlayerCameraManager) then return nil end
    local cam=pc.PlayerCameraManager:GetCameraLocation()
    local size=WidgetLayoutLibrary.GetViewportSize(pc)
    if not size then return nil end
    local ok,_,dir=GameplayStatics.DeprojectScreenToWorld(pc,{X=size.X/2,Y=size.Y/2})
    if not (ok and dir) then return nil end
    return cam,{X=cam.X+dir.X*Config.TraceDistance,Y=cam.Y+dir.Y*Config.TraceDistance,Z=cam.Z+dir.Z*Config.TraceDistance}
end

local function selectDesk(c)
    local gameState=UGCGameSystem.GetGameState()
    if valid(gameState) and gameState.ClassroomSearchProgress and gameState.ClassroomSearchProgress.Completed then return nil end
    local cam,endpos=cameraRay(c)
    if not cam then return nil end
    local pc=c.controller
    local hits={}
    local hit=KismetSystemLibrary.LineTraceMultiForObjects(pc,cam,endpos,{0,1},false,{c.pawn},0,
        hits,true,{R=1,G=0,B=0,A=1},{R=0,G=1,B=0,A=1},0.1)
    if not hit then return nil end
    for _,entry in ipairs(hits) do
        local actor=entry.Actor and entry.Actor:Get()
        if valid(actor) then
            -- the first blocking hit decides it: a wall or a prop in front also counts
            if not UE.IsA(actor,c.deskClass) then return nil end
            local s=actor.DeskState
            if actor.DeskRequireStanding and c.pawn.PoseState~=ESTEPoseState.Stand
                and c.pawn.PoseState~=ESTEPoseState.Sprint
                and c.pawn.PoseState~=ESTEPoseState.Crouch then return nil end
            if s and (s.State=='Closed' or (c.hold and c.hold.actor==actor
                and s.State=='Searching' and s.SearchingPlayerId==c.key)) and valid(actor.SearchArea) then
                local a=actor.SearchArea:K2_GetComponentLocation()
                local b=c.pawn:K2_GetActorLocation()
                local dx,dy,dz=a.X-b.X,a.Y-b.Y,a.Z-b.Z
                local radius=math.min(actor.DeskInteractRadius or 180,actor.SearchArea:GetScaledSphereRadius())
                if dx*dx+dy*dy+dz*dz<=radius*radius then return actor end
            end
            return nil
        end
    end
    return nil
end

-- 救援沿用柱位的距离判定和课桌按钮；目标是队友，不投射中心点。
function M.PostChanged(post,state)
    occupiedPosts[post]=(state and state.State=='Imprisoned') and state or nil
    local c=current
    local h=c and c.hold
    if h and h.actor==post and h.rescueId then
        if not state or state.State~='Imprisoned' or state.SessionId~=h.rescueId then
            c.hold=nil
        elseif state.RescuerKey==c.key then
            h.confirmed=true
        elseif h.confirmed then
            cancelHold(c)
        end
    end
end

local function nearbyPrisoner(c)
    local nearest,best
    local pos=c.pawn:K2_GetActorLocation()
    for post,s in pairs(occupiedPosts) do
        if valid(post) and valid(post.BindPoint) then
            if s.PlayerKey==c.key then return nil end
            if not s.RescuerKey or s.RescuerKey==c.key then
                local a=post.BindPoint:K2_GetComponentLocation()
                local d=(a.X-pos.X)^2+(a.Y-pos.Y)^2+(a.Z-pos.Z)^2
                if d<=post.RescueRadius^2 and (not best or d<best) then
                    nearest,best=post,d
                end
            end
        end
    end
    return nearest
end

local function prepareWidget(c)
    local ok,err=pcall(function()
        UGCWidgetUtility.CreateWidgetAsync(Config.WidgetClassPath,function(widget)
            if current~=c then
                if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
                return
            end
            if not valid(widget) then
                log('async widget creation failed, interaction UI disabled')
                return
            end
            c.widget=widget
            widget:SetVisibility(ESlateVisibility.Collapsed)
            widget:AddToViewport(20)
            widget:SetRequestHandler(function()
                if c.rescueTarget and not c.hold then
                    local post=c.rescueTarget
                    local s=occupiedPosts[post]
                    if s and valid(post) and not s.RescuerKey then
                        holdSequence=holdSequence+1
                        c.hold={actor=post,rescueId=s.SessionId,sequence=holdSequence,
                            started=UGCGameSystem.GetTimeSeconds(c.controller),duration=s.RescueDuration}
                        UnrealNetwork.CallUnrealRPC(c.controller,c.controller,'ServerHoldRescue',post,s.SessionId,holdSequence)
                    end
                    return
                end
                local actor=c.state.focus
                if not c.hold and c.state:CanRequest() and valid(actor) then
                    holdSequence=holdSequence+1
                    c.hold={actor=actor,sequence=holdSequence,revision=actor.DeskState.Revision or 0, started=DeskClock.ApproxServerNow(c.pawn), duration=actor.DeskSearchDuration}
                    log('requesting search through controller RPC')
                    UnrealNetwork.CallUnrealRPC(c.controller,c.controller,'ServerRequestDeskSearch',actor,holdSequence)
                end
            end,function() cancelHold(c) end)
            log('interaction widget prepared asynchronously')
        end)
    end)
    if not ok then log('async widget preparation failed: '..tostring(err)) end
end

local function updateProgress(c)
    local display=c.display
    local s=display.DeskState
    local hold=c.hold
    if hold and hold.actor~=display then hold=nil end
    local active=c.state.active==display and s and s.State=='Searching' and s.SearchingPlayerId==c.key
    local started=active and s.SearchStartTime or (hold and hold.started)
    local duration=active and started and s.SearchEndTime and (s.SearchEndTime-started)
        or (hold and hold.duration)
    if not started or not duration or duration<=0 then
        c.progress=nil
        c.widget:SetProgress(nil)
        return
    end
    local now=DeskClock.ApproxServerNow(c.pawn)
    if not now then return end
    local raw=math.max(0,math.min(1,(now-started)/duration))
    local session=active and (tostring(s.InteractionId)..'/'..tostring(s.ResetVersion)) or nil
    local p=c.progress
    if not p or p.actor~=display
        or (session and p.session and p.session~=session)
        or (not session and (p.session or p.hold~=hold)) then
        p={actor=display,hold=hold,visible=raw}
        c.progress=p
    end
    if session and not p.session then
        p.session=session
        -- 以确认到达时已经画出的进度为起点，把剩余填充映射到服务端的剩余时长。
        if hold and p.hold==hold and raw<1 then
            p.confirmedAt=raw
            p.visibleAtConfirmation=p.visible
        end
    end
    if p.confirmedAt then
        local remainingRatio=math.max(0,(raw-p.confirmedAt)/(1-p.confirmedAt))
        raw=p.visibleAtConfirmation+(1-p.visibleAtConfirmation)*remainingRatio
    end
    -- 服务器时钟偏移校正时，读条只向前走。
    p.visible=math.max(p.visible,raw)
    c.widget:SetProgress(p.visible)
end

function M.UpdateAnchor()
    local c=current
    if not c or not valid(c.widget) then return end
    if c.rescueTarget then
        local h=c.hold
        local elapsed=h and h.rescueId and (UGCGameSystem.GetTimeSeconds(c.controller)-h.started)
        c.widget:SetProgress(elapsed and math.min(1,elapsed/h.duration) or nil)
        return
    end
    if not valid(c.display) then
        c.progress=nil
        c.widget:SetProgress(nil)
        return
    end
    updateProgress(c)
    local anchor=c.display.InteractionAnchor
    if not valid(anchor) then
        if not c.anchorWarned then log('interaction anchor missing'); c.anchorWarned=true end
        c.widget:SetVisibility(ESlateVisibility.Collapsed)
        return
    end
    local projected=c.widget:SetWorldAnchor(c.controller,anchor:K2_GetComponentLocation())
    c.widget:SetVisibility(projected and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Collapsed)
end

function M.Update()
    local c=current
    if not c or not valid(c.pawn) or not valid(c.controller) then return end
    c.notReady=(c.notReady or 0)+1
    if not valid(c.controller.PlayerCameraManager) then
        if c.notReady<Config.ReadyRetryTicks then return end
        -- never ready: stop instead of erroring forever, and say so
        log(string.format('local camera unavailable after %d ticks; stopping focus loop',c.notReady))
        M.End()
        return
    end
    c.notReady=0
    local rescue=nearbyPrisoner(c)
    if c.hold and c.hold.rescueId and rescue~=c.hold.actor then cancelHold(c) end
    if c.hold and not c.hold.rescueId then rescue=nil end
    local widget=c.widget
    if valid(widget) and c.rescueTarget~=rescue then
        widget.CP_CurrentActor:SetVisibility(rescue and ESlateVisibility.Collapsed or ESlateVisibility.SelfHitTestInvisible)
        widget.WBP_Interact_Left:Configure(widget,rescue and '解救队友' or '搜索')
        widget:SetProgress(nil)
        widget:ResetWorldAnchor()
        c.rescueTarget=rescue
    end
    if rescue and valid(widget) then
        if c.state.focus then outline(c.state.focus,false); c.state:SetFocus(nil) end
        c.display=nil
        widget:SetButtonVisible(true)
        widget:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
        M.UpdateAnchor()
        return
    end
    local target=selectDesk(c)
    if c.hold and target~=c.hold.actor then cancelHold(c) end
    if target~=c.state.focus then
        outline(c.state.focus,false)
        c.state:SetFocus(target)
        outline(target,true)
    end
    local display=c.state:DisplayTarget()
    if display~=c.display then
        c.display=display
        if valid(c.widget) then c.widget:ResetWorldAnchor() end
    end
    if not valid(display) or not valid(display.SearchArea) then
        if display then M.DeskRemoved(display) end
        if valid(c.widget) then c.widget:SetVisibility(ESlateVisibility.Collapsed) end
        return
    end
    local widget=c.widget
    if not valid(widget) then return end
    local s=display.DeskState
    local active=c.state.active==display and s and s.State=='Searching' and s.SearchingPlayerId==c.key
    widget:SetButtonVisible(c.hold~=nil or (not active and c.state:CanRequest()))
    M.UpdateAnchor()
end

function M.Begin(pawn)
    local pc=UGCGameSystem.GetLocalPlayerController()
    if not valid(pc) or UGCGameSystem.GetLocalPlayerPawn()~=pawn then return false end
    if current then M.End() end
    local key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    local cls=UE.LoadClass(Config.DeskClassPath)
    if cls==nil then
        log('desk class unavailable, focus layer not started')
        return false
    end
    local c={pawn=pawn,controller=pc,key=key,deskClass=cls,state=FocusState.new(key),notReady=0}
    current=c
    prepareWidget(c)
    for _,desk in pairs(UGCActorComponentUtility.GetAllActorsOfClass(pawn,cls)) do
        if valid(desk) then c.state:ApplyDeskState(desk,desk.DeskState) end
    end
    c.timer=UGCTimerUtility.CreateLuaTimer(Config.DetectInterval,function() M.Update() end,true)
    c.anchorTimer=UGCTimerUtility.CreateLuaTimer(Config.PositionInterval,function() M.UpdateAnchor() end,true,'EscapeX.DeskFocus.Anchor')
    -- lifecycle evidence: without this a healthy run is indistinguishable from a layer
    -- that was never started, because every other log here is a failure path
    log('focus session started key='..tostring(key))
    return true
end

function M.DeskChanged(actor,state)
    if not current then return end
    current.state:ApplyDeskState(actor,state)
    if current.hold and current.hold.actor==actor and state then
        if state.State=='Opening' or state.State=='Opened' then
            current.hold=nil
        elseif state.State=='Closed' and (state.Revision or 0)>current.hold.revision then
            cancelHold(current)
        end
    end
    -- without this the OnRep -> focus-layer hop is invisible in a native run: every other
    -- log here is a failure path
    log('desk state reached focus layer: '..tostring(KismetSystemLibrary.GetObjectName(actor))
        ..' state='..tostring(state and state.State)..' rev='..tostring(state and state.Revision))
end

function M.RequestRejected(sequence,reason)
    local c=current
    if c and c.hold and c.hold.sequence==sequence then
        c.hold=nil
        if valid(c.widget) then c.widget:SetProgress(nil) end
        log('search rejected: '..tostring(reason))
    end
end

function M.DeskRemoved(actor)
    if current then
        if current.hold and current.hold.actor==actor then cancelHold(current) end
        if current.state.focus==actor then outline(actor,false) end
        current.state:Remove(actor)
    end
end

function M.End()
    local c=current
    if not c then return end
    cancelHold(c)
    if c.timer then UGCTimerUtility.RemoveLuaTimer(c.timer) end
    if c.anchorTimer then UGCTimerUtility.RemoveLuaTimer(c.anchorTimer) end
    outline(c.state.focus,false)
    if valid(c.widget) then c.widget:RemoveFromParent() end
    if watched==c.pawn then watched=nil end
    current=nil
    log('focus session stopped')
end

-- Started from the local player controller. Every tick it re-reads which pawn is ours and
-- treats a change as the only lifecycle event that matters: respawn, re-possess and pawn
-- destruction all show up here, so no ordering between pawn BeginPlay/EndPlay is trusted.
function M.Monitor()
    local pc=UGCGameSystem.GetLocalPlayerController()
    if not valid(pc) then return false end
    if monitorTimer then return false end
    monitorTimer=UGCTimerUtility.CreateLuaTimer(Config.MonitorInterval,function()
        local localPawn=UGCGameSystem.GetLocalPlayerPawn()
        if localPawn==watched then return end
        if watched then M.End() end
        if valid(localPawn) then
            watched=localPawn
            M.Begin(localPawn)
        else
            log('local pawn unavailable; focus layer idle')
        end
    end,true,'EscapeX.DeskFocus.Monitor')
    log('focus monitor armed')
    return true
end

function M.StopMonitor()
    if monitorTimer then
        UGCTimerUtility.RemoveLuaTimer(monitorTimer)
        monitorTimer=nil
    end
    M.End()
end

return M
