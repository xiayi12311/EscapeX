-- 通用本地 HUD 模块。玩家控制器调用 Begin/End，玩法可更新阶段、阶段提示倒计时或推送消息。
-- 既有提示的排版和数字样式由 GlobalHUD 的 UMG 资产控制。
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local HUD = {}
local Config = {
    MainWidget = 'Asset/UI/GlobalHUD/WBP_GlobalGameHUD.WBP_GlobalGameHUD_C',
    ItemWidget = 'Asset/UI/GlobalHUD/WBP_ItemNotice.WBP_ItemNotice_C',
    -- 高于道具栏(16)与交互提示(20)，低于全屏模态面板(10000+)，确保过场和常规态提示与字幕层级稳定。
    Layer = 50,
    TickSeconds = 0.025,
    FadeSeconds = 0.2,
    ImportantSeconds = 2,
    TextSeconds = 2.8,
    ItemSeconds = 2.8,
    MaxVisibleItems = 4,
}
local views = setmetatable({}, {__mode='k'})

-- 判断一个 Lua 引用是否仍是有效的 UE 对象。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 获取本地会话。允许 Begin 前到达的复制事件先写进队列。
local function viewFor(pc)
    if not valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController() then return nil end
    local view = views[pc]
    if not view then
        view = {pc=pc, stages={}, important={Queue={}}, text={Queue={}}, pendingItems={}, items={}}
        views[pc] = view
    end
    return view
end

-- 用剩余秒数临时覆盖当前阶段的提示。传 nil 只清除来自同一对象的倒计时。
function HUD.SetStageHintCountdown(pc, source, session, seconds, suffix)
    if seconds == nil then
        local view = pc and views[pc]
        if view and view.stageCountdown and view.stageCountdown.Source == source then
            view.stageCountdown = nil
        end
        return
    end
    local view = viewFor(pc)
    if not view then return end
    local deadline = UGCGameSystem.GetTimeSeconds(pc)+seconds
    local current = view.stageCountdown
    -- 同一次囚禁的后续复制可能经历更长的网络延迟，避免倒计时跳回较大的值。
    if current and current.Source == source and current.Session == session then
        current.Deadline = math.min(current.Deadline, deadline)
    else
        view.stageCountdown = {Source=source, Session=session, Deadline=deadline, Suffix=suffix}
    end
end

-- 发送中央重要提示，标题和说明独立排版。
function HUD.Important(pc, title, body, seconds)
    local view = viewFor(pc)
    if view then
        local queue = view.important.Queue
        queue[#queue+1] = {Title=title, Body=body or '', Seconds=seconds or Config.ImportantSeconds}
    end
end

-- 发送顶部通用纯文字提示（配音与过场字幕复用此通道）。
-- 参数 immediate 为 true 时立即打断当前通用提示并置顶显示，用于与配音同步的字幕。
function HUD.Text(pc, text, seconds, immediate)
    local view = viewFor(pc)
    if view and type(text)=='string' and text~='' then
        local queue = view.text.Queue
        local entry = {Title=text, Seconds=seconds or Config.TextSeconds}
        if immediate then
            view.text.Active = nil
            table.insert(queue, 1, entry)
        else
            queue[#queue+1] = entry
        end
    end
end

-- 发送获得提示。正式物品提供软路径，已读入配置的图标可直接传贴图。
function HUD.Item(pc, name, count, iconPath, iconTexture)
    local view = viewFor(pc)
    if view then
        local queue = view.pendingItems
        queue[#queue+1] = {Name=name, Count=count, IconPath=iconPath, IconTexture=iconTexture}
        Sfx.PlayLocal(pc, 'S_Pickup')
    end
end

-- 获取淡入、停留和淡出的当前透明度。
local function opacity(entry, now)
    local elapsed = now-entry.StartedAt
    local fade = math.min(Config.FadeSeconds,entry.Seconds/2)
    return math.max(0,math.min(1,elapsed/fade,(entry.Seconds-elapsed)/fade))
end

-- 更新固定的屏幕区域，只在当前展示结束后再取队首。
local function updateMessage(channel, now)
    local entry = channel.Active
    if entry and now >= entry.StartedAt+entry.Seconds then
        channel.Active = nil
        channel.Panel:SetVisibility(ESlateVisibility.Collapsed)
    end
    if not channel.Active and #channel.Queue>0 then
        entry = table.remove(channel.Queue,1)
        entry.StartedAt = now
        channel.Active = entry
        channel.Title:SetText(entry.Title)
        if channel.Body then
            channel.Body:SetText(entry.Body)
            channel.Body:SetVisibility(entry.Body~='' and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
        end
        channel.Panel:SetRenderOpacity(0)
        channel.Panel:SetVisibility(ESlateVisibility.HitTestInvisible)
    end
    if channel.Active then channel.Panel:SetRenderOpacity(opacity(channel.Active,now)) end
end

-- 更新已有的提示文字。倒计时结束后直接取当前阶段的提示，包括期间收到的阶段更新。
local function updateStageHint(view, stage, now)
    local hint = (stage.Hint or ''):gsub('&','&amp;'):gsub('<','&lt;'):gsub('>','&gt;')
    local countdown = view.stageCountdown
    if not stage.TitleOnly and countdown and now < countdown.Deadline then
        hint = string.format('<CountdownNumber>%d</>%s', math.ceil(countdown.Deadline-now), countdown.Suffix)
    end
    if stage.TitleOnly or stage.HideHint then hint = '' end
    if hint == view.lastStageHint then return end
    view.lastStageHint = hint
    view.controls.ProgressHint:SetText(hint)
    view.controls.ProgressHint:SetVisibility(hint~='' and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end

-- 将权威快照映射到进度条内的归一化锚点。nil 表示其他阶段没有标记，需收起标记层。
local function updateStageMarkers(view, fractions, reached)
    local controls=view.controls
    local layer=controls.StageMarkerLayer
    if not valid(layer) then
        if fractions and not view.missingMarkerLayer then
            ugcprint('[GlobalHUD] Missing StageMarkerLayer')
            view.missingMarkerLayer=true
        end
        return
    end
    if fractions==view.markerFractions and reached==view.reachedMarkers then return end
    view.markerFractions,view.reachedMarkers=fractions,reached
    layer:SetVisibility(fractions and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    if not fractions then return end
    local pending=assert(controls.StageMarkerPendingStyle, '[GlobalHUD] Missing StageMarkerPendingStyle')
    local confirmed=assert(controls.StageMarkerReachedStyle, '[GlobalHUD] Missing StageMarkerReachedStyle')
    for index=0,layer:GetChildrenCount()-1 do layer:GetChildAt(index):SetVisibility(ESlateVisibility.Collapsed) end
    local index=0
    for coordinate in string.gmatch(fractions, '[^,]+') do
        local marker=assert(layer:GetChildAt(index), '[GlobalHUD] Missing marker slot '..(index+1))
        local ratio=assert(tonumber(coordinate), '[GlobalHUD] Invalid marker coordinate '..coordinate)
        local anchors=marker.Slot:GetAnchors()
        marker.Slot:SetAnchors({Minimum={X=ratio,Y=anchors.Minimum.Y},Maximum={X=ratio,Y=anchors.Maximum.Y}})
        local isReached=math.floor(reached / 2 ^ index) % 2 == 1
        marker:SetBrush((isReached and confirmed or pending):GetBrush())
        marker:SetVisibility(ESlateVisibility.HitTestInvisible)
        index=index+1
    end
end

-- 应用当前优先级最高的阶段。计数和进度条只在阶段内容更新时重画。
local function updateStage(view, now)
    local stage, stageKey
    for key, candidate in pairs(view.stages) do
        if not stage or candidate.Priority>stage.Priority or (candidate.Priority==stage.Priority and key<stageKey) then
            stage,stageKey=candidate,key
        end
    end
    if stage and stage.Hidden then stage=nil end
    if stage then updateStageHint(view,stage,now) end
    if stage==view.lastStage then return end
    view.lastStage=stage
    local w=view.controls
    w.PanelLayout:SetVisibility(stage and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    local showMarkers=stage and not stage.TitleOnly and stage.Percent~=nil
    updateStageMarkers(view,showMarkers and stage.MarkerFractions or nil,showMarkers and stage.ReachedMarkers or nil)
    if not stage then return end
    -- 新目标标题变化时播报目标更新音（S_Task），在惊吓避让窗口内保持静音。
    if type(stage.Title) == 'string' and stage.Title ~= '' and stage.Title ~= view.lastAnnouncedStageTitle then
        view.lastAnnouncedStageTitle = stage.Title
        if not Sfx.IsInHorrorWindow(view.pc) then
            Sfx.PlayLocal(view.pc, 'S_Task')
        end
    end
    w.Title:SetText(stage.Title)
    w.CountText:SetText(stage.CountText or '')
    local countVisibility=(stage.TitleOnly or stage.HideCount) and ESlateVisibility.Collapsed or ESlateVisibility.HitTestInvisible
    w.CountText_Wrapper:SetVisibility(countVisibility)
    if valid(w.HeaderDivider) then w.HeaderDivider:SetVisibility(countVisibility) end
    local value=not stage.TitleOnly and stage.Percent or nil
    w.StageProgress:SetVisibility(value~=nil and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    if value~=nil then
        w.StageProgress:SetPercent(math.max(0,math.min(1,value)))
        w.StageProgress:SetFillColorAndOpacity(stage.Color or view.defaultFill)
    end
end

-- 注册、更新或清除一个玩法的阶段。播放过场前可立即应用当前优先级最高的阶段。
function HUD.SetStage(pc, key, stage, immediate)
    local view = viewFor(pc)
    if not view then return end
    view.stages[key] = stage
    if immediate and view.controls then updateStage(view,UGCGameSystem.GetTimeSeconds(pc)) end
end

-- 应用账户显示。余额为 nil 时折叠控件，零余额仍正常显示。
local function updateGold(view)
    local controls=view.controls
    if not controls then return end
    if view.gold~=nil then controls.GoldBalance:SetText('金币  '..tostring(view.gold)) end
    controls.GoldPanel:SetVisibility(view.gold~=nil and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end

-- 更新本地玩家的复制余额。异步创建 HUD 时会应用缓存的最后一个值。
function HUD.SetGold(pc, gold)
    local view=viewFor(pc)
    if not view or view.gold==gold then return end
    local prevGold = view.gold
    view.gold=gold
    updateGold(view)
    -- 仅在已有基线余额后的正向入账时播放金币音效（S_Coin 内置 1s 合并限频），避免解锁初始余额误播。
    if type(prevGold) == 'number' and type(gold) == 'number' and gold > prevGold then
        Sfx.PlayLocal(pc, 'S_Coin')
    end
end

-- 创建一条无边框的物品 UMG。异步图标只更新仍在队列里的当前行。
local function addItem(view, entry, now)
    local row=UserWidget.NewWidgetObjectBP(view.pc,view.itemClass)
    if not valid(row) then ugcprint('[GlobalHUD] Cannot create item notification'); return end
    row:SetRenderOpacity(0)
    local slot=view.controls.ItemNotices:AddChildToVerticalBox(row)
    if not valid(slot) then
        ugcprint('[GlobalHUD] Cannot attach item row to VerticalBox')
        UGCWidgetUtility.DestroyWidget(row)
        return
    end
    local name=row:GetWidgetFromName('ItemName')
    local count=row:GetWidgetFromName('ItemCount')
    local icon=row:GetWidgetFromName('RewardIcon')
    if not (valid(name) and valid(count) and valid(icon)) then
        ugcprint('[GlobalHUD] Missing ItemName, ItemCount or RewardIcon')
        row:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(row)
        return
    end
    name:SetText(entry.Name)
    count:SetText('×'..tostring(entry.Count))
    icon:SetVisibility(ESlateVisibility.Hidden)
    local gap=view.controls.ItemSpacing.Slot:GetSize().Y
    slot:SetPadding({Left=0,Top=0,Right=0,Bottom=gap})
    entry.Row=row
    entry.StartedAt=now
    entry.Seconds=Config.ItemSeconds
    view.items[#view.items+1]=entry
    if valid(entry.IconTexture) then
        icon:SetBrushFromTexture(entry.IconTexture,false)
        icon:SetVisibility(ESlateVisibility.HitTestInvisible)
    elseif entry.IconPath then
        UGCObjectUtility.AsyncLoadObjectBySoftPath(entry.IconPath,function(texture)
            if views[view.pc]~=view or entry.Row~=row or not valid(icon) then return end
            if not valid(texture) then ugcprint('[GlobalHUD] Cannot load icon for '..entry.Name); return end
            icon:SetBrushFromTexture(texture,false)
            icon:SetVisibility(ESlateVisibility.HitTestInvisible)
        end,nil)
    end
end

-- 分别更新每条物品消息。满载时新消息等空出位置，以免截断淡出。
local function updateItems(view,now)
    for index=#view.items,1,-1 do
        local entry=view.items[index]
        if now>=entry.StartedAt+entry.Seconds then
            local row=entry.Row
            entry.Row=nil
            if valid(row) then
                row:RemoveFromParent()
                UGCWidgetUtility.DestroyWidget(row)
            end
            table.remove(view.items,index)
        else
            entry.Row:SetRenderOpacity(opacity(entry,now))
        end
    end
    if not view.itemClass then return end
    while #view.items<Config.MaxVisibleItems and #view.pendingItems>0 do
        addItem(view,table.remove(view.pendingItems,1),now)
    end
end

-- 初始化主界面并绑定四个区域，定时器只负责消息动效和已有控件更新。
function HUD.Begin(pc)
    local view=viewFor(pc)
    if not view or view.loading or view.widget then return end
    view.loading=true
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(Config.MainWidget),function(widget)
        if views[pc]~=view then
            if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        view.loading=false
        if not valid(widget) then ugcprint('[GlobalHUD] Cannot load main widget'); return end
        view.widget=widget
        widget:AddToViewport(Config.Layer)
        local w={}
        for _, name in ipairs({'PanelLayout','Title','CountText','CountText_Wrapper','ProgressHint','StageProgress',
            'CompletionPanel','CompletionTitle','CompletionBody','TextNotice','TextNoticeLabel','ItemNotices','ItemSpacing',
            'GoldPanel','GoldBalance'}) do
            w[name]=widget:GetWidgetFromName(name)
            if not valid(w[name]) then
                ugcprint('[GlobalHUD] Missing required widget '..name)
                HUD.End(pc)
                return
            end
        end
        -- 部分 HUD 皮肤移除了计数分隔线，保留该装饰的皮肤才需要控制它的显隐。
        w.HeaderDivider=widget:GetWidgetFromName('HeaderDivider')
        w.StageMarkerLayer=widget:GetWidgetFromName('StageMarkerLayer')
        w.StageMarkerPendingStyle=widget:GetWidgetFromName('StageMarkerPendingStyle')
        w.StageMarkerReachedStyle=widget:GetWidgetFromName('StageMarkerReachedStyle')
        view.controls=w
        updateGold(view)
        local fill=w.StageProgress.FillColorAndOpacity
        view.defaultFill={R=fill.R,G=fill.G,B=fill.B,A=fill.A}
        view.important.Panel,view.important.Title,view.important.Body=w.CompletionPanel,w.CompletionTitle,w.CompletionBody
        view.text.Panel,view.text.Title=w.TextNotice,w.TextNoticeLabel
        w.PanelLayout:SetVisibility(ESlateVisibility.Collapsed)
        w.CompletionPanel:SetVisibility(ESlateVisibility.Collapsed)
        w.TextNotice:SetVisibility(ESlateVisibility.Collapsed)
        view.itemClass=UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Config.ItemWidget))
        if not valid(view.itemClass) then view.itemClass=nil; ugcprint('[GlobalHUD] Cannot load item widget class') end
        -- ****** 同一个 HUD 实例只由本地控制器持有，离局时清除队列与动画。 ******
        view.timer=UGCTimerUtility.CreateLuaTimer(Config.TickSeconds,function()
            local now=UGCGameSystem.GetTimeSeconds(pc)
            updateStage(view,now)
            updateMessage(view.important,now)
            updateMessage(view.text,now)
            updateItems(view,now)
        end,true,'EscapeX.GlobalHUD')
    end)
end

-- 返回指定本地控制器已挂载的全局 HUD 根控件实例，未就绪时返回 nil。
function HUD.GetWidget(pc)
    local view = pc and views[pc] or nil
    return (view and valid(view.widget)) and view.widget or nil
end

-- 返回全局 HUD 中按名称缓存的子控件引用（如 PanelLayout / GoldPanel），用于过场精细抑制。
function HUD.GetSubWidget(pc, name)
    local view = pc and views[pc] or nil
    local ctrl = view and view.controls and view.controls[name] or nil
    return valid(ctrl) and ctrl or nil
end

-- 清理本地会话以及尚未完成的动效和回调所有权。
function HUD.End(pc)
    local view=views[pc]
    if not view then return end
    views[pc]=nil
    if view.timer then UGCTimerUtility.RemoveLuaTimer(view.timer) end
    for _, entry in ipairs(view.items) do
        if valid(entry.Row) then
            entry.Row:RemoveFromParent()
            UGCWidgetUtility.DestroyWidget(entry.Row)
        end
    end
    if valid(view.widget) then
        view.widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(view.widget)
    end
end

return HUD
