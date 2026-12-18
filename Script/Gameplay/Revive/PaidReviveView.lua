-- 许可沿用 EscapeX 项目。维护本地死亡选择面板和官方购买弹窗入口。
local M = {}
-- 使用独立的模态层，避免死亡面板被基础 HUD 覆盖。
local WidgetPath = 'Asset/UI/Revive/WBP_PlayerReviveChoice.WBP_PlayerReviveChoice_C'
local Layer = 10120

-- 判断异步创建的控件或控制器是否仍由引擎持有。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 清除控件和计时器，保留最近的会话号以拒绝迟到消息。
function M.Close(controller)
    local view = controller.PaidReviveView
    controller.PaidReviveView = nil
    if not view then return end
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
    if phase == 'Closed' or phase == 'Revived' then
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
    view.Phase, view.Deadline, view.Price, view.Message = phase, deadline, price, message
    if view.Loading then refresh(controller, view); return end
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

-- 仅按服务端授权打开一次官方确认；客户端不向服务端声明支付成功。
function M.Buy(controller, id, productId, price)
    if controller ~= UGCGameSystem.GetLocalPlayerController() then return end
    local view = controller.PaidReviveView
    if not view or view.Id ~= id then return end
    view.Phase, view.Message = 'Buying', '等待官方支付结果'
    refresh(controller, view)
    if UGCCommoditySystem.GetSellingPriceAfterDiscount(productId) ~= price then
        ugcprint('[PaidRevive] 客户端商品售价校验失败 product='..productId); return
    end
    UGCCommoditySystem.BuyUGCCommodity('EscapeXPaidRevive', '原地复活', '', '购买一张原地复活凭证', 1, price)
end

return M
