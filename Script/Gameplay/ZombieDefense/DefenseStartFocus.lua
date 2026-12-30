-- Reuses the crate's shared widget shell; no changes to crate grip or hold logic.
local UI = UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullConfig').Interaction
local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local Start = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseStartInteraction')
local World = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWorldPoints')
local Display = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DisplayCommodity')
local Stock = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseShopStock')
local M = {}
local current
local ShopView = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseShopPresentation")
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local function valid(o) return o ~= nil and KismetSystemLibrary.IsValid(o) end
local function clear(c)
    if valid(c.target) then UGCGameSystem.DrawOutline(c.target, false, UI.OutlineThickness, UI.OutlineColor) end
    c.target = nil
end
local function target(c, pawn)
    local pc = c.pc
    if not valid(pc.PlayerCameraManager) then return nil end
    local camera = pc.PlayerCameraManager:GetCameraLocation()
    local size = WidgetLayoutLibrary.GetViewportSize(pc)
    if not size then return nil end
    local ok, _, dir = GameplayStatics.DeprojectScreenToWorld(pc, {X=size.X/2, Y=size.Y/2})
    if not ok or not dir then return nil end
    local reach = math.max(Start.Config.Range, Display.MaxRange)
    local finish = {X=camera.X+dir.X*reach, Y=camera.Y+dir.Y*reach, Z=camera.Z+dir.Z*reach}
    local hits = {}
    KismetSystemLibrary.LineTraceMultiForObjects(pc, camera, finish, {0,1}, false,
        {pawn}, 0, hits, true, {R=1,G=0,B=0,A=1}, {R=0,G=1,B=0,A=1}, 0.1)
    for _, hit in ipairs(hits) do
        local actor = hit.Actor and hit.Actor:Get()
        if valid(actor) then
            if Display.IsPoint(actor) then
                if Display.InRange(actor, pawn) and actor.RemainingSales ~= 0 then return actor, true end
                return nil
            end
            if UE.IsA(actor, c.class) and actor.Enabled == true and Start.InRange(actor,pawn) then
                -- 启动点在启动后不再显示常规交互按钮，仅当存在本人可领取的喷射器资格时保留聚焦。
                if actor.DefenseStarted == true then
                    local rewardRun = Start.RewardRunId(actor, pawn, c.key)
                    if rewardRun and rewardRun ~= c.claimedReward then return actor end
                    return nil
                end
                return actor
            end
            return nil
        end
    end
end
-- 在近处瞄准悬浮模型时也能显示拾取按钮。模型自身没有碰撞，避免挡住子弹。
local function nearbyReward(c, pawn)
    for _, point in pairs(c.starts or {}) do
        if Start.RewardRunId(point, pawn, c.key)
            and c.widget:SetWorldAnchor(c.pc, point.FlamethrowerDisplay:K2_GetComponentLocation()) then
            return point
        end
    end
end

-- Shop points are scene-component markers, so a collision trace cannot select them.
local function nearbyShop(c, pawn)
    local origin = pawn:K2_GetActorLocation()
    local best, bestDistance
    for _, point in pairs(c.shops or {}) do
        if valid(point) and point.Enabled and valid(point.InteractionPoint) then
            local config = Catalog.Shops[point.ShopConfigId]
            if config then
                local at = point.InteractionPoint:K2_GetComponentLocation()
                local distance = (origin.X-at.X)^2 + (origin.Y-at.Y)^2 + (origin.Z-at.Z)^2
                if Catalog.CanUseShop(point, pawn) and (not bestDistance or distance < bestDistance)
                    and c.widget:SetWorldAnchor(c.pc, at) then
                    best, bestDistance = point, distance
                end
            end
        end
    end
    return best
end

-- 背包和常驻商店打开时让出屏幕及交互键，避免高层级购买面板截获输入。
local function modalOpen(c)
    local backpack = c.pc.BackPackPanelInstance
    return ShopView.IsOpen() or (valid(backpack) and backpack:IsVisible())
end

-- 展示购买只从右侧按钮发送。价格、余额和发货由服务器重新读取。
local function buyDisplay(c)
    local point = c.target
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    if current ~= c or modalOpen(c) or c.displayPending or not c.displayRow or not valid(point)
        or not Display.InRange(point,pawn) or point.RemainingSales < -1 or point.RemainingSales == 0 then return end
    local request = (c.pc.DisplayCommoditySequence or 0) + 1
    c.pc.DisplayCommoditySequence = request
    c.displayPending = {Request = request, Point = point}
    c.displayMessage = nil
    UnrealNetwork.CallUnrealRPC(c.pc,c.pc,'ServerBuyDisplayCommodity',point,request)
end

-- 延迟创建面板，在同一局中复用控件，异步完成后以最新准星目标为准。
local function updateDisplay(c, pawn)
    if not c.displayRow then
        if valid(c.displayWidget) then c.displayWidget:SetDisplayActive(false) end
        return
    end
    if not c.displayWidget then
        if c.loadingDisplay then return end
        c.loadingDisplay = true
        UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(Display.WidgetPath), function(widget)
            if current ~= c then
                if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
                return
            end
            if not valid(widget) then ugcprint('[DisplayCommodity] purchase widget unavailable'); return end
            UGCWidgetUtility.AddToSlot(widget, Display.MainUISlot, Display.SlotZOrder)
            if not UGCWidgetUtility.IsWidgetAddedToSlot(widget) then
                ugcprint('[DisplayCommodity] purchase widget could not mount in '..Display.MainUISlot)
                UGCWidgetUtility.DestroyWidget(widget)
                return
            end
            c.displayWidget = widget
            widget:SetVisibility(ESlateVisibility.Collapsed)
            widget.BuyHandler = function() buyDisplay(c) end
        end)
        return
    end
    local widget = c.displayWidget
    if widget.LastCommodity ~= c.displayRow then
        widget.LastCommodity = c.displayRow
        widget:SetCommodity(c.displayRow)
    end
    local remaining = c.target.RemainingSales
    local price = pawn.EscapeXGMUnlimitedShop == true and 0 or c.displayRow.Price
    local busy = c.displayPending ~= nil
    if widget.LastRemaining ~= remaining or widget.LastPrice ~= price or widget.LastBusy ~= busy
        or widget.LastMessage ~= c.displayMessage then
        widget.LastRemaining, widget.LastPrice, widget.LastBusy, widget.LastMessage = remaining,price,busy,c.displayMessage
        widget:SetPurchaseState(remaining,price,busy,c.displayMessage)
    end
    widget:SetDisplayActive(true)
    widget:UpdateCommodityNameLayout()
end

-- 仅消费正在等待的请求结果，售罄销毁时仍保留成功反馈。
function M.DisplayResult(request, message, success)
    local c = current
    if not c or not c.displayPending or c.displayPending.Request ~= request then return end
    local point = c.displayPending.Point
    c.displayPending = nil
    if c.target == point and valid(point) then c.displayMessage = message end
    if success then
        -- 记录本机成功购买过的展示商品编号，供高亮引导关闭对应无限库存武器（如沙漠之鹰）的引导光效。
        if valid(point) and point.CommodityID then
            c.pc.PurchasedDisplayCommodities = c.pc.PurchasedDisplayCommodities or {}
            c.pc.PurchasedDisplayCommodities[point.CommodityID] = true
        end
        c.pc:ClientSchoolTip(message)
    end
end

function M.Update()
    local c = current
    if not c or not valid(c.widget) then return end
    if modalOpen(c) then
        c.widget:SetVisibility(ESlateVisibility.Collapsed)
        if valid(c.displayWidget) then c.displayWidget:SetDisplayActive(false) end
        return
    end
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    local point, shop, display
    if valid(pawn) then
        point, display = target(c, pawn)
        if not point then point = nearbyReward(c, pawn) end
        if not point then point = nearbyShop(c, pawn); shop = point ~= nil end
    end
    c.shop, c.display = shop, display
    if point ~= c.target then
        c.error, c.displayMessage = nil, nil
        c.displayRow = display and Stock.DisplayRow(point.CommodityID) or nil
        clear(c); c.target = point
        if valid(point) then UGCGameSystem.DrawOutline(point,true,UI.OutlineThickness,UI.OutlineColor) end
        c.widget:ResetWorldAnchor()
    end
    updateDisplay(c, pawn)
    -- 本地玩家首次聚焦尚未启动的保安室启动点时，仅本人播报一次“看到喷射器”台词。
    if valid(point) and not shop and not display and not point.DefenseStarted and not c.playedSawFlamethrowerVO then
        c.playedSawFlamethrowerVO = true
        VoiceOver.PlayLocal(c.pc, 'VO034')
    end
    local reward = valid(point) and not shop and not display and Start.RewardRunId(point, pawn, c.key)
    if reward == c.claimedReward then reward = nil end
    -- 启动后除本人可领取喷射器外，不显示任何交互按钮（充能提示已移至模型 3DUI）。
    local show = valid(point) and not display and (shop or reward ~= nil or point.DefenseStarted ~= true)
    c.reward = reward
    c.widget:SetButtonVisible(show)
    local projected = false
    if show then
        local label, anchor = nil, point.InteractionPoint
        if shop then
            label = c.error or '商店'
        elseif reward then
            label = c.rewardPending and '拾取中' or '拾取火焰喷射器'
            anchor = point.FlamethrowerDisplay
        else
            label = c.pending and Start.Config.PendingLabel
                or (c.error and ('启动失败: '..c.error) or Start.Config.Label)
        end
        c.widget.WBP_Interact_Left:Configure(c.widget,label)
        projected = c.widget:SetWorldAnchor(c.pc,anchor:K2_GetComponentLocation())
    end
    c.widget:SetVisibility(projected and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Collapsed)
end
function M.Result(sequence, ok, reason)
    local c = current
    if not c or c.pending ~= sequence then return end
    c.pending = nil
    c.error = not ok and tostring(reason) or nil
    if not ok then ugcprint('[ZombieStart] request rejected: '..tostring(reason)) end
end
-- 显示本人的服务端拾取结果。已成功的局次暂时隐藏提示，等待装置资格快照同步。
function M.RewardResult(sequence, ok, message)
    local c = current
    local pending = c and c.rewardPending
    if not pending or pending.Sequence ~= sequence then return end
    c.rewardPending = nil
    if ok then c.claimedReward = pending.RunId end
    c.pc:ClientSchoolTip(message)
    M.Update()
end

function M.ShopDenied(point)
    if current and current.shop and current.target == point then
        local config = Catalog.Shops[point.ShopConfigId]
        current.error = config and not config.StandaloneLevel and '请先启动守点' or '暂不可用'
    end
end

function M.Begin(pc)
    if pc ~= UGCGameSystem.GetLocalPlayerController() then return false end
    if current then M.End() end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(World.Classes.Start))
    if not class then ugcprint('[ZombieStart] start class unavailable');return false end
    local shopClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(World.Classes.Shop))
    local c = {pc=pc,class=class,shopClass=shopClass, key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)}
    current = c
    UGCWidgetUtility.CreateWidgetAsync(UI.WidgetClassPath,function(widget)
        if current ~= c then
            if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        if not valid(widget) then ugcprint('[ZombieStart] widget unavailable');return end
        c.widget = widget
        widget:HideProgressVisuals()
        widget:SetVisibility(ESlateVisibility.Collapsed)
        widget:AddToViewport(20)
        widget:SetRequestHandler(function()
            local point = c.target
            if current ~= c or ShopView.IsOpen() or c.display or not valid(point) then return end
            if c.shop then
                c.error = nil
                UnrealNetwork.CallUnrealRPC(pc,pc,'ServerOpenDefenseShop',point)
                return
            end
            if c.reward and not c.rewardPending then
                pc.ZombieRewardClientSequence = (pc.ZombieRewardClientSequence or 0) + 1
                local sequence = pc.ZombieRewardClientSequence
                c.rewardPending = {Sequence=sequence, RunId=c.reward}
                UnrealNetwork.CallUnrealRPC(pc, pc, 'ServerRequestZombieReward', point, c.reward, sequence)
                return
            end
            if c.pending or point.DefenseStarted then return end
            pc.ZombieStartClientSequence = (pc.ZombieStartClientSequence or 0)+1
            c.pending=pc.ZombieStartClientSequence
            UnrealNetwork.CallUnrealRPC(pc,pc,'ServerRequestZombieStart',point,c.pending)
        end,function()end)
        local function refreshPoints()
            c.starts = UGCActorComponentUtility.GetAllActorsOfClass(pc, c.class)
            if c.shopClass then c.shops = UGCActorComponentUtility.GetAllActorsOfClass(pc, c.shopClass) end
        end
        refreshPoints()
        c.shopTimer = UGCTimerUtility.CreateLuaTimer(1, refreshPoints, true)
        c.timer = UGCTimerUtility.CreateLuaTimer(UI.DetectInterval,M.Update,true)
    end)
    return true
end
function M.End(pc)
    local c = current
    if not c or (pc and pc ~= c.pc) then return end
    current = nil
    clear(c)
    if c.shopTimer then UGCTimerUtility.RemoveLuaTimer(c.shopTimer) end
    if c.timer then UGCTimerUtility.RemoveLuaTimer(c.timer) end
    if valid(c.widget) then UGCWidgetUtility.DestroyWidget(c.widget) end
    if valid(c.displayWidget) then
        UGCWidgetUtility.RemoveFromSlot(c.displayWidget)
        UGCWidgetUtility.DestroyWidget(c.displayWidget)
    end
end
return M
