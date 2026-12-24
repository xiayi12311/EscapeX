-- 许可沿用 EscapeX 项目。维护本地死亡选择面板和官方购买弹窗入口。
local M = {}
-- 使用独立的模态层，避免死亡面板被基础 HUD 覆盖。
local WidgetPath = 'Asset/UI/Revive/WBP_PlayerReviveChoice.WBP_PlayerReviveChoice_C'
local Layer = 10120

-- 判断异步创建的控件或控制器是否仍由引擎持有。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 解除本次购买结果监听。弹窗异步回调据此识别已经失效的尝试。
local function clearPurchase(view)
    local purchase = view.Purchase
    view.Purchase = nil
    if purchase and purchase.OnResult and valid(purchase.Manager) then
        purchase.Manager.BuyProductResultDelegate:Remove(purchase.OnResult, purchase.Manager)
    end
end

-- 清除控件和计时器，保留最近的会话号以拒绝迟到消息。
function M.Close(controller)
    local view = controller.PaidReviveView
    controller.PaidReviveView = nil
    if not view then return end
    clearPurchase(view)
    if view.Timer then UGCTimerUtility.RemoveLuaTimer(view.Timer) end
    if valid(view.Widget) then
        view.Widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(view.Widget)
        UGCGameSystem.SetMouseCursorShowState(false)
    end
end

-- 将最新快照应用于已生成控件；异步期间到达的更新也不会丢失。
local function refresh(controller, view)
    if valid(view.Widget) then
        view.Widget:SetChoice(controller, view.Id, view.Phase, view.Deadline, view.Price, view.Message)
    end
end

-- 接收服务器阶段并按需创建 UMG；结束后旧异步响应不得恢复面板。
function M.Receive(controller, id, phase, deadline, price, message)
    if controller ~= UGCGameSystem.GetLocalPlayerController() then return end
    if id < (controller.LastPaidReviveId or 0) then return end
    controller.LastPaidReviveId = id
    if phase == 'Closed' or phase == 'Revived' or phase == 'Reset' then
        controller.ClosedPaidReviveId = id
        M.Close(controller)
        if message ~= '' then controller:ClientSchoolTip(message) end
        return
    end
    if controller.ClosedPaidReviveId == id then return end
    local view = controller.PaidReviveView
    if not view or view.Id ~= id then
        M.Close(controller)
        view = {Id=id}
        controller.PaidReviveView = view
    end
    clearPurchase(view)
    view.Phase, view.Deadline, view.Price, view.Message = phase, deadline, price, message
    if view.Loading then
        -- 官方弹窗退场后，复活面板还需要鼠标才能接受下一次选择。
        if phase == 'Choice' and valid(view.Widget) then UGCGameSystem.SetMouseCursorShowState(true) end
        refresh(controller, view)
        return
    end
    view.Loading = true
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(WidgetPath), function(widget)
        if not valid(controller) or controller.PaidReviveView ~= view then
            if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        if not valid(widget) then
            ugcprint('[PaidRevive] 缺少复活选择控件 '..WidgetPath)
            UnrealNetwork.CallUnrealRPC(controller, controller, 'ServerPaidReviveChoose', id, 'GiveUp')
            return
        end
        view.Widget = widget
        widget:AddToViewport(Layer)
        UGCGameSystem.SetMouseCursorShowState(true)
        refresh(controller, view)
        view.Timer = UGCTimerUtility.CreateLuaTimer(0.25, function() widget:Refresh() end, true)
    end)
end

-- 打开指定尝试的官方购买确认。客户端仅报告取消或弹窗不可用，交易成功由服务端回执确认。
function M.Buy(controller, id, productId, price, buyAttempt)
    if controller ~= UGCGameSystem.GetLocalPlayerController() then return end
    local view = controller.PaidReviveView
    if not view or view.Id ~= id or view.Phase ~= 'Choice' or buyAttempt <= (view.LastBuyAttempt or 0) then return end
    local purchase = {Manager=UGCGamePartSystem.GetGamePartGlobalActor('CommodityOperationManager')}
    view.Purchase, view.LastBuyAttempt = purchase, buyAttempt
    view.Phase, view.Message = 'Buying', '等待官方支付结果'
    refresh(controller, view)

    -- 只结束仍属当前面板的尝试，避免延迟回调改变新会话或导致重复提交。
    local function report(action)
        if not valid(controller) or controller.PaidReviveView ~= view or view.Purchase ~= purchase then return end
        clearPurchase(view)
        UnrealNetwork.CallUnrealRPC(controller, controller, 'ServerPaidReviveChoose', id, action, buyAttempt)
    end

    local manager = purchase.Manager
    if not valid(manager) or not manager.BuyProductResultDelegate
        or not EPurchaseValidationResult or EPurchaseValidationResult.Canceled == nil
        or UGCCommoditySystem.GetSellingPriceAfterDiscount(productId) ~= price then
        ugcprint('[PaidRevive] 客户端购买入口或商品售价校验失败 product='..productId)
        report('BuyUnavailable')
        return
    end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(controller)
    -- 关闭二次确认时只有商品管理器发布本地取消，服务器不会收到购买回执。
    local function onResult(_, result)
        if result and result.PlayerKey == key and result.ProductID == productId
            and result.Validation == EPurchaseValidationResult.Canceled then
            report('CancelBuy')
        end
    end
    purchase.OnResult = onResult
    manager.BuyProductResultDelegate:Add(onResult, manager)
    local future = manager:BuyProduct(productId, price, 1, false)
    -- Promise 只负责打开弹窗，取消与付款结果由各自的委托处理。
    local function onOpenFailed()
        ugcprint('[PaidRevive] 官方购买界面打开失败 product='..productId)
        report('BuyUnavailable')
    end
    if future then future:Else(onOpenFailed) else onOpenFailed() end
end

return M
