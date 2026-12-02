-- 位置、布局及美术在 WBP_DeskRewardToast 内调整。
local Toast={
    WidgetPath='Asset/UI/WBP_DeskRewardToast.WBP_DeskRewardToast_C',
    DisplaySeconds=2.8,
    FadeSeconds=0.2,
    RefreshSeconds=0.025,
    Layer=35,
}
local function valid(object) return object~=nil and KismetSystemLibrary.IsValid(object) end

local function showNext(pc,view)
    if view.Entry or not valid(view.Widget) or #view.Queue==0 then return end
    local widget=view.Widget
    local entry=table.remove(view.Queue,1)
    view.Entry=entry
    local text=entry.Text
    if entry.ItemId then
        local name=UGCItemSystemV2.GetItemNameV2(entry.ItemId)
        if not name or name=='' then
            name=tostring(entry.ItemId)
            ugcprint('[DeskSearch] Reward name missing for item '..name)
        end
        text=string.format('获得：%s ×%d',name,entry.Count)
    end
    widget.RewardLabel:SetText(text)
    widget:SetRenderOpacity(0)
    widget.RewardIcon:SetVisibility(ESlateVisibility.Hidden)
    widget:SetVisibility(ESlateVisibility.HitTestInvisible)
    local path=entry.ItemId and UGCItemSystemV2.GetItemIconTextureV2(entry.ItemId)
    if path then
        UGCObjectUtility.AsyncLoadObjectBySoftPath(path,function(texture)
            if not valid(pc) or pc.DeskRewardToast~=view or view.Entry~=entry or not valid(widget) then return end
            if valid(texture) then
                widget.RewardIcon:SetBrushFromTexture(texture,false)
                widget.RewardIcon:SetVisibility(ESlateVisibility.HitTestInvisible)
            else
                ugcprint('[DeskSearch] Reward icon could not load for item '..tostring(entry.ItemId))
            end
        end,nil)
    elseif entry.ItemId then
        ugcprint('[DeskSearch] Reward icon path missing for item '..tostring(entry.ItemId))
    end

    local started=UGCGameSystem.GetTimeSeconds(pc)
    view.Timer=UGCTimerUtility.CreateLuaTimer(Toast.RefreshSeconds,function()
        if not valid(pc) or pc.DeskRewardToast~=view or not valid(widget) then
            UGCTimerUtility.RemoveLuaTimer(view.Timer)
            view.Timer=nil
            return
        end
        local elapsed=UGCGameSystem.GetTimeSeconds(pc)-started
        local left=Toast.DisplaySeconds-elapsed
        if left>0 then
            widget:SetRenderOpacity(math.max(0,math.min(1,elapsed/Toast.FadeSeconds,left/Toast.FadeSeconds)))
            return
        end
        UGCTimerUtility.RemoveLuaTimer(view.Timer)
        view.Timer=nil
        view.Entry=nil
        widget:SetVisibility(ESlateVisibility.Collapsed)
        showNext(pc,view)
    end,true)
end

local function enqueue(pc,entry)
    local view=pc.DeskRewardToast
    if not view then
        view={Queue={}}
        pc.DeskRewardToast=view
    end
    view.Queue[#view.Queue+1]=entry
    if valid(view.Widget) then
        showNext(pc,view)
    elseif not view.Loading then
        view.Loading=true
        UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(Toast.WidgetPath),function(widget)
            if not valid(pc) or pc.DeskRewardToast~=view then
                if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
                return
            end
            view.Loading=false
            if not valid(widget) then
                ugcprint('[DeskSearch] Reward toast widget could not load')
                return
            end
            view.Widget=widget
            widget:SetVisibility(ESlateVisibility.Collapsed)
            widget:AddToViewport(Toast.Layer)
            showNext(pc,view)
        end)
    end
end

function Toast.Receive(pc,itemId,count)
    enqueue(pc,{ItemId=itemId,Count=count})
end

function Toast.Text(pc,text)
    enqueue(pc,{Text=text})
end

function Toast.End(pc)
    local view=pc.DeskRewardToast
    if not view then return end
    pc.DeskRewardToast=nil
    if view.Timer then UGCTimerUtility.RemoveLuaTimer(view.Timer) end
    if valid(view.Widget) then UGCWidgetUtility.DestroyWidget(view.Widget) end
end
return Toast

