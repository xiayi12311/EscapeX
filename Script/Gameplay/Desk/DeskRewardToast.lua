-- 位置、布局及美术在 WBP_DeskRewardToast 内调整。
local Toast={
    WidgetPath='Asset/UI/WBP_DeskRewardToast.WBP_DeskRewardToast_C',
    DisplaySeconds=2.8,
    Layer=35,
}
local function valid(object) return object~=nil and KismetSystemLibrary.IsValid(object) end

local function showNext(pc,view)
    if view.Entry or not valid(view.Widget) or #view.Queue==0 then return end
    local widget=view.Widget
    local entry=table.remove(view.Queue,1)
    view.Entry=entry
    local name=UGCItemSystemV2.GetItemNameV2(entry.ItemId)
    if not name or name=='' then
        name=tostring(entry.ItemId)
        ugcprint('[DeskSearch] Reward name missing for item '..name)
    end
    widget.RewardLabel:SetText(string.format('获得：%s ×%d',name,entry.Count))
    widget.RewardIcon:SetVisibility(ESlateVisibility.Hidden)
    widget:SetVisibility(ESlateVisibility.HitTestInvisible)
    local path=UGCItemSystemV2.GetItemIconTextureV2(entry.ItemId)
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
    else
        ugcprint('[DeskSearch] Reward icon path missing for item '..tostring(entry.ItemId))
    end

    view.Timer=UGCTimerUtility.CreateLuaTimer(Toast.DisplaySeconds,function()
        view.Timer=nil
        if not valid(pc) or pc.DeskRewardToast~=view or not valid(widget) then return end
        view.Entry=nil
        widget:SetVisibility(ESlateVisibility.Collapsed)
        showNext(pc,view)
    end,false,'EscapeX.DeskReward.Toast')
end

function Toast.Receive(pc,itemId,count)
    local view=pc.DeskRewardToast
    if not view then
        view={Queue={}}
        pc.DeskRewardToast=view
    end
    view.Queue[#view.Queue+1]={ItemId=itemId,Count=count}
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

function Toast.End(pc)
    local view=pc.DeskRewardToast
    if not view then return end
    pc.DeskRewardToast=nil
    if view.Timer then UGCTimerUtility.RemoveLuaTimer(view.Timer) end
    if valid(view.Widget) then UGCWidgetUtility.DestroyWidget(view.Widget) end
end
return Toast

