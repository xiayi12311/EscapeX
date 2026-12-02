local DeskClock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local HUD={}
local current
local widgetPath='Asset/UI/WBP_ClassroomSearchHUD.WBP_ClassroomSearchHUD_C'
local goal=Config.ClassroomProgress.Goal
local refreshSeconds=0.05

local function valid(obj)
    return obj~=nil and KismetSystemLibrary.IsValid(obj)
end

local function update(c)
    local state=UGCGameSystem.GetGameState()
    local progress=valid(state) and state.ClassroomSearchProgress
    local visible=progress and progress.Active and not state.ClassAirWallsRemoved
        and not valid(c.pc.StartSequencePlayer)
    if visible~=c.visible then
        c.widget:SetVisibility(visible and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
        c.visible=visible
    end
    if not visible then return end

    local count=math.min(progress.Count,goal)
    if c.count~=count then
        c.count=count
        c.counter:SetText(string.format('%d / %d',count,goal))
        for i,segment in ipairs(c.segments) do
            segment:SetRenderOpacity(i<=count and 1 or 0)
        end
    end

    local hint=c.defaultHint
    if progress.HintUntil then
        local now=DeskClock.ApproxServerNow(c.pc)
        if now and now<progress.HintUntil then hint=progress.Hint end
    end
    if hint~=c.hintText then
        c.hint:SetText(hint)
        c.hintText=hint
    end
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
        c.counter=widget:GetWidgetFromName('ProgressCount')
        c.hint=widget:GetWidgetFromName('ProgressHint')
        local row=widget:GetWidgetFromName('SegmentRow')
        if valid(row) and row:GetChildrenCount()==goal then
            for i=1,goal do
                c.segments[i]=widget:GetWidgetFromName(string.format('SegmentFill_%02d',i))
                if not valid(c.segments[i]) then break end
            end
        end
        if not (valid(c.counter) and valid(c.hint) and #c.segments==goal and valid(c.segments[goal])) then
            ugcprint('[ClassroomSearchHUD] missing progress controls or segment count mismatch')
            HUD.End(pc)
            return
        end
        c.defaultHint=c.hint:GetText()
        c.hintText=c.defaultHint
        c.visible=false
        widget:SetVisibility(ESlateVisibility.Collapsed)
        widget:AddToViewport(15)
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
