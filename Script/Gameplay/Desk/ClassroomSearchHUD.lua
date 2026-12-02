local DeskClock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local HUD={}
local current
local boundPost
local widgetPath='Asset/UI/WBP_ClassroomSearchHUD.WBP_ClassroomSearchHUD_C'
local settings=Config.ClassroomProgress
local goal=settings.Goal
local refreshSeconds=0.02

local function valid(obj)
    return obj~=nil and KismetSystemLibrary.IsValid(obj)
end

local function updateProgress(c)
    local state=UGCGameSystem.GetGameState()
    local progress=valid(state) and state.ClassroomSearchProgress
    local bound=valid(boundPost)
    local visible=(bound or (progress and progress.Active and progress.Started and not progress.Completed
        and not state.ClassAirWallsRemoved)) and not valid(c.pc.StartSequencePlayer)
    if visible~=c.visible then
        c.progressPanel:SetVisibility(visible and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
        c.visible=visible
    end
    if not visible then return end

    local count=progress and math.min(progress.Count,goal) or 0
    if c.count~=count then
        c.count=count
        c.counter:SetText(string.format('%d / %d',count,goal))
        for i,segment in ipairs(c.segments) do
            segment:SetRenderOpacity(i<=count and 1 or 0)
        end
    end

    local hint=c.defaultHint
    local opacity=1
    if bound then
        hint=settings.BoundHint
    elseif progress and progress.HintUntil then
        local now=DeskClock.ApproxServerNow(c.pc)
        if now and now<progress.HintUntil then
            local remaining=progress.HintUntil-now
            hint=progress.Hint
            opacity=math.max(0,math.min(1,remaining/settings.HintFadeSeconds,
                (settings.HintSeconds-remaining)/settings.HintFadeSeconds))
        end
    end
    if opacity~=c.hintOpacity then
        c.hint:SetRenderOpacity(opacity)
        c.hintOpacity=opacity
    end
    if hint~=c.hintText then
        c.hint:SetText(hint)
        c.hintText=hint
    end
end

local function updateCompletion(c)
    local completion=c.pc.ClassroomSearchCompletion
    if not completion or c.completionEnded then return end
    local now=KismetSystemLibrary.GetGameTimeInSeconds(c.pc)
    completion.StartedAt=completion.StartedAt or now
    local elapsed=now-completion.StartedAt
    local duration=settings.CompletionDisplaySeconds
    if elapsed>=duration then
        c.completionEnded=true
        c.completionPanel:SetVisibility(ESlateVisibility.Collapsed)
        return
    end

    if not c.completionVisible then
        c.completionVisible=true
        c.completionPanel:SetRenderOpacity(0)
        c.completionPanel:SetVisibility(ESlateVisibility.HitTestInvisible)
    end
    local fade=math.min(settings.CompletionFadeSeconds,duration/2)
    local opacity=fade>0 and math.min(1,elapsed/fade,(duration-elapsed)/fade) or 1
    c.completionPanel:SetRenderOpacity(math.max(0,opacity))
    if completion.HasKey and not c.keyShown then
        c.keyShown=true
        c.keyText:SetVisibility(ESlateVisibility.HitTestInvisible)
        local path=UGCItemSystemV2.GetItemIconTextureV2(settings.CompletionKeyItemId)
        if path then
            UGCObjectUtility.AsyncLoadObjectBySoftPath(path,function(texture)
                if current~=c or c.completionEnded or not valid(c.keyIcon) or not valid(texture) then return end
                c.keyIcon:SetBrushFromTexture(texture,false)
                c.keyIcon:SetVisibility(ESlateVisibility.HitTestInvisible)
            end,nil)
        end
    end
end

local function update(c)
    updateProgress(c)
    updateCompletion(c)
end

function HUD.SetBoundPost(post,bound)
    if bound then boundPost=post elseif boundPost==post then boundPost=nil end
end

function HUD.Complete(pc,hasKey)
    if pc.ClassroomSearchCompletion then return end
    pc.ClassroomSearchCompletion={HasKey=hasKey==true or pc.ClassroomSearchKeyReceived==true}
    if current and current.pc==pc and valid(current.widget) then update(current) end
end

function HUD.ItemReceived(pc,itemId)
    if itemId~=settings.CompletionKeyItemId then return end
    pc.ClassroomSearchKeyReceived=true
    if pc.ClassroomSearchCompletion then pc.ClassroomSearchCompletion.HasKey=true end
end

function HUD.Begin(pc)
    if pc~=UGCGameSystem.GetLocalPlayerController() then return end
    HUD.End()
    local c={pc=pc,segments={}}
    current=c
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(widgetPath),function(widget)
        if current~=c then
            if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        if not valid(widget) then
            ugcprint('[ClassroomSearchHUD] failed to create classroom widget')
            HUD.End(pc)
            return
        end
        c.widget=widget
        ugcprint('[ClassroomSearchHUD] Created')
        widget:AddToViewport(15)
        ugcprint('[ClassroomSearchHUD] Attached')
        c.counter=widget:GetWidgetFromName('ProgressCount')
        c.hint=widget:GetWidgetFromName('ProgressHint')
        c.progressPanel=widget:GetWidgetFromName('PanelLayout')
        c.completionPanel=widget:GetWidgetFromName('CompletionPanel')
        c.keyText=widget:GetWidgetFromName('CompletionKeyText')
        c.keyIcon=widget:GetWidgetFromName('CompletionKeyIcon')
        local row=widget:GetWidgetFromName('SegmentRow')
        if valid(row) and row:GetChildrenCount()==goal then
            for i=1,goal do
                c.segments[i]=widget:GetWidgetFromName(string.format('SegmentFill_%02d',i))
                if not valid(c.segments[i]) then break end
            end
        end
        if not (valid(c.counter) and valid(c.hint) and valid(c.progressPanel) and #c.segments==goal
            and valid(c.segments[goal]) and valid(c.completionPanel) and valid(c.keyText) and valid(c.keyIcon)) then
            ugcprint('[ClassroomSearchHUD] missing progress controls or segment count mismatch')
            HUD.End(pc)
            return
        end
        ugcprint('[ClassroomSearchHUD] Progress controls bound')
        c.defaultHint=c.hint:GetText()
        c.hintText=c.defaultHint
        c.visible=false
        c.progressPanel:SetVisibility(ESlateVisibility.Collapsed)
        c.completionPanel:SetVisibility(ESlateVisibility.Collapsed)
        widget:SetVisibility(ESlateVisibility.HitTestInvisible)
        update(c)
        c.timer=UGCTimerUtility.CreateLuaTimer(refreshSeconds,function() update(c) end,true,'EscapeX.ClassroomSearchHUD')
    end)
end

function HUD.End(pc)
    local c=current
    if not c or (pc and pc~=c.pc) then return end
    current=nil
    if c.timer then UGCTimerUtility.RemoveLuaTimer(c.timer) end
    if valid(c.widget) then UGCWidgetUtility.DestroyWidget(c.widget) end
end

return HUD
