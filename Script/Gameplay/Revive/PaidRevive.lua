-- 许可沿用 EscapeX 项目。管理服务器死亡会话和官方复活凭证的购买、使用回执。
local M = {}
-- 默认编号仅用于新建商品；蓝图可覆盖编号、开关及等待时间。
local Defaults = {ReviveProductId=9000000, ReviveItemId=1001, ReviveChoiceSeconds=30,
    ReviveTradeSeconds=90, ReviveSpawnSeconds=5}
-- 复活到队友身边的采样半径与导航投影配置（厘米），避免卡墙或与队友胶囊体重叠。
local TeammateRespawnConfig = {
    Radii = {130, 180, 90},
    Directions = 8,
    CapsuleHalfHeightOffset = 92,
    ProjectionExtent = {X = 120, Y = 120, Z = 260},
    SnapTolerance = 150,
}
-- 单次费用固定，禁止配置或折扣改变实际售价。
local Price = 10

-- 读取蓝图配置；nil 表示使用项目设计默认值。
local function config(gm, name)
    local value = gm[name]
    if value ~= nil then return value end
    return Defaults[name]
end

-- 返回可用于 RPC 的引擎对象是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 通知本地界面；只有服务器记录的会话才能改变显示。
local function send(session, phase, message)
    if valid(session.Controller) then
        UnrealNetwork.CallUnrealRPC(session.Controller, session.Controller, 'ClientPaidReviveState',
            session.Id, phase, session.Deadline, Price, message or '')
    end
end

-- 结束当前死亡选择。未完成的官方交易仍保留关联，不能被下一次死亡复用。
local function finish(gm, session, phase, message)
    local state = gm.PaidReviveState
    if not state or state.Sessions[session.Key] ~= session then return end
    state.Sessions[session.Key] = nil
    if session.Timer then UGCTimerUtility.RemoveLuaTimer(session.Timer); session.Timer = nil end
    send(session, phase, message)
    if phase ~= 'Revived' and phase ~= 'Reset' then gm:OnPaidReviveAbandoned(session.Key) end
end

-- 在指定阶段设置单次服务器超时；旧计时器不能结束更新后的状态。
local function arm(gm, session, phase, seconds)
    if session.Timer then UGCTimerUtility.RemoveLuaTimer(session.Timer) end
    session.Phase = phase
    session.Timer = UGCTimerUtility.CreateLuaTimer(seconds, function()
        if not valid(gm) or not gm.PaidReviveState
            or gm.PaidReviveState.Sessions[session.Key] ~= session or session.Phase ~= phase then return end
        session.Timer = nil
        if phase ~= 'Choice' then
            ugcprint('[PaidRevive] 回执超时 phase='..phase..' player='..session.Key..' session='..session.Id)
        end
        finish(gm, session, 'Closed', phase == 'Choice' and '' or '复活处理超时，请留意账户凭证')
    end, false)
end

-- 验证官方商品只收 10 绿洲币并发放一张凭证；售卖场景由官方商品表约束，运行时商品接口不返回 StoreId。
local function productReady(state)
    local manager = UGCGamePartSystem.GetGamePartGlobalActor('CommodityOperationManager')
    if not valid(manager) then return false end
    local product = manager:GetProductData(state.ProductId)
    return product and product.ItemID == state.ItemId and product.ItemNum == 1
        and product.CurrencyType == ECurrencyType.OasisCoin and product.ProductType == EProductType.Item
        and product.AvailableForSale == EAvailableForSale.PermanentSale
        and product.SellingPrice == Price and product.Discount == 0
        and UGCCommoditySystem.GetSellingPriceAfterDiscount(state.ProductId) == Price
end

-- 读取官方账户凭证数量；不以客户端缓存或购买请求的返回值作为到账依据。
local function hasCredit(key, itemId)
    for _, item in pairs(UGCCommoditySystem.GetUGCCommodityList(key) or {}) do
        if item.CommodityID == itemId and item.Count > 0 then return true end
    end
    return false
end

-- 请求消耗一张官方凭证。回执前禁止弃权及再次消费，避免同一死亡被重复扣物。
local function consume(gm, state, session)
    state.Trades[session.UID] = session
    arm(gm, session, 'Using', config(gm, 'ReviveTradeSeconds'))
    send(session, 'Using', '正在确认复活凭证')
    UGCCommoditySystem.UseUGCCommodity2(session.Controller, state.ItemId, nil, nil, 1, false)
end

-- 恢复选择状态；仅使用原 30 秒剩余时间，不因失败反复延长。
local function retry(gm, session, message)
    local remaining = session.Deadline - UGCGameSystem.GetServerTimeSec()
    if remaining <= 0 then finish(gm, session, 'Closed', message); return end
    arm(gm, session, 'Choice', remaining)
    send(session, 'Choice', message)
end

-- 接收官方购买回执。只关联原死亡；迟到购买已经归入平台账户，不额外消费。
local function onBought(gm, succeeded, key, itemId, count, uid, productId)
    local state = gm.PaidReviveState
    if not state or productId ~= state.ProductId then return end
    local session = state.Trades[uid]
    if not session or session.Key ~= key or session.Phase ~= 'Buying' then return end
    state.Trades[uid] = nil
    if state.Sessions[key] ~= session then return end
    if not succeeded or itemId ~= state.ItemId or count ~= 1 then
        retry(gm, session, '购买未完成'); return
    end
    if UGCPlayerStateSystem.IsAlive(key) or not valid(session.Controller) then
        finish(gm, session, 'Closed', '已购凭证已保留'); return
    end
    consume(gm, state, session)
end

-- 在线查找距离死亡位置最近的存活队友，并在其周围导航网格采样安全落脚点；无可用队友时返回 nil 走原地兜底。
local function resolveTeammateRespawnLocation(gm, victimKey, deathLocation)
    local bestPawn, bestKey, bestDistSq = nil, nil, nil
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local k = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(k) == 'number' and k >= 0 and k ~= victimKey
                and not UGCPlayerStateSystem.IsExit(k) and UGCPlayerStateSystem.IsAlive(k) then
                local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
                if valid(pawn) and UGCGenericCharacterSystem.IsAlive(pawn) then
                    local pos = pawn:K2_GetActorLocation()
                    local distSq = 0
                    if deathLocation and pos then
                        local dx, dy, dz = pos.X - deathLocation.X, pos.Y - deathLocation.Y, pos.Z - deathLocation.Z
                        distSq = dx * dx + dy * dy + dz * dz
                    end
                    if not bestPawn or distSq < bestDistSq or (distSq == bestDistSq and k < bestKey) then
                        bestPawn, bestKey, bestDistSq = pawn, k, distSq
                    end
                end
            end
        end
    end
    if not valid(bestPawn) then return nil, nil end

    local matePos = bestPawn:K2_GetActorLocation()
    if not matePos then return nil, nil end
    local ext = TeammateRespawnConfig.ProjectionExtent
    local zOff = TeammateRespawnConfig.CapsuleHalfHeightOffset
    local dirs = TeammateRespawnConfig.Directions
    for _, radius in ipairs(TeammateRespawnConfig.Radii) do
        for i = 0, dirs - 1 do
            local angle = (i / dirs) * math.pi * 2
            local candidate = {
                X = matePos.X + math.cos(angle) * radius,
                Y = matePos.Y + math.sin(angle) * radius,
                Z = matePos.Z,
            }
            local okNav, projected = UGCNavigationSystem.ProjectPointToNavigation(gm, candidate, ext)
            if okNav and projected then
                return {X = projected.X, Y = projected.Y, Z = projected.Z + zOff}, bestKey
            end
        end
    end
    -- 周围采样均未命中导航网格时尝试直接投影队友当前位置，仍失败则回退原地复活。
    local okSelf, projectedSelf = UGCNavigationSystem.ProjectPointToNavigation(gm, matePos, ext)
    if okSelf and projectedSelf then
        return {X = projectedSelf.X, Y = projectedSelf.Y, Z = projectedSelf.Z + zOff}, bestKey
    end
    return nil, nil
end

-- 为指定玩家计算并设置本次复活目标：优先存活队友身边，无存活队友时回落原地复活。
function M.PrepareRespawnLocation(gm, key, deathLocation)
    local targetLoc, mateKey = resolveTeammateRespawnLocation(gm, key, deathLocation)
    local methodSpot = EUGCPlayerRespawnPointSelectionMethod and EUGCPlayerRespawnPointSelectionMethod.RespawnOnTheSpot or 0
    local methodDesignated = EUGCPlayerRespawnPointSelectionMethod and EUGCPlayerRespawnPointSelectionMethod.DesignatedRespawnLocation or 1
    local state = gm.PaidReviveState
    if state then
        state.PendingRespawnLocation = state.PendingRespawnLocation or {}
        state.PendingRespawnLocation[key] = targetLoc
    end
    if targetLoc then
        UGCPlayerPawnSystem.SetDefaultPlayerRespawnPointSelectionMethod(methodDesignated, targetLoc)
        ugcprint(string.format('[PaidRevive] Reviving player=%d near teammate=%d at=(%.1f,%.1f,%.1f)',
            key, mateKey, targetLoc.X, targetLoc.Y, targetLoc.Z))
    else
        UGCPlayerPawnSystem.SetDefaultPlayerRespawnPointSelectionMethod(methodSpot, {X=0,Y=0,Z=0})
        ugcprint(string.format('[PaidRevive] No living teammate available; fallback on-the-spot player=%d', key))
    end
    return targetLoc, mateKey
end

-- 接收官方使用回执。优先复活至存活队友身边，无存活队友或落点无效时兜底原地复活。
local function onUsed(gm, succeeded, key, itemId, count, uid)
    local state = gm.PaidReviveState
    if not state or itemId ~= state.ItemId then return end
    local session = state.Trades[uid]
    if not session or session.Key ~= key or session.Phase ~= 'Using' then return end
    state.Trades[uid] = nil
    if state.Sessions[key] ~= session or not valid(session.Controller) or UGCPlayerStateSystem.IsAlive(key) then
        if succeeded then ugcprint('[PaidRevive] 凭证已扣除但死亡会话已失效 player='..key..' session='..session.Id) end
        return
    end
    if not succeeded or count ~= 1 then retry(gm, session, '凭证扣除未确认'); return end
    M.PrepareRespawnLocation(gm, key, session.DeathLocation)
    arm(gm, session, 'Spawning', config(gm, 'ReviveSpawnSeconds'))
    send(session, 'Spawning', '正在复活')
    UGCPlayerPawnSystem.RespawnPlayer(key, 0, false, 0.01)
end

-- 初始化服务端。未开通或缺少官方接口时不挂起淘汰流程。
function M.Setup(gm)
    if not gm:HasAuthority() or gm.PaidReviveEnabled ~= true then return end
    local method = EUGCPlayerRespawnPointSelectionMethod and EUGCPlayerRespawnPointSelectionMethod.RespawnOnTheSpot
    if method == nil or not UGCCommoditySystem or not UGCGamePartSystem
        or not UGCCommoditySystem.BuyUGCCommodityResultDelegate or not UGCCommoditySystem.UseUGCCommodityResultDelegate then
        ugcprint('[PaidRevive] 缺少官方商业化回执或原地复活枚举'); return
    end
    gm.PaidReviveState = {ProductId=config(gm, 'ReviveProductId'), ItemId=config(gm, 'ReviveItemId'),
        NextId=0, Sessions={}, Trades={}}
    UGCPlayerPawnSystem.SetDefaultPlayerRespawnPointSelectionMethod(method, {X=0,Y=0,Z=0})
    UGCCommoditySystem.BuyUGCCommodityResultDelegate:Add(onBought, gm)
    UGCCommoditySystem.UseUGCCommodityResultDelegate:Add(onUsed, gm)
end

-- 创建单次死亡会话。应在守点名册判断团灭前调用。
function M.Offer(gm, key, controller, pawn)
    local state = gm.PaidReviveState
    if not state or key < 0 then return false end
    if state.Sessions[key] then return true end
    controller = valid(controller) and controller or UGCGameSystem.GetPlayerControllerByPlayerKey(key)
    if not valid(controller) or not valid(pawn) then return false end
    local uid = UGCGameSystem.GetUIDByPlayerKey(key)
    if not uid or uid <= 0 or state.Trades[uid] then return false end
    if not productReady(state) then
        ugcprint('[PaidRevive] 复活商品未配置或币种、售价、关联物品不符合规则 product='..state.ProductId)
        return false
    end
    state.NextId = state.NextId + 1
    local duration = config(gm, 'ReviveChoiceSeconds')
    local deathPos = pawn:K2_GetActorLocation()
    local session = {Id=state.NextId, Key=key, UID=uid, Controller=controller,
        DeathLocation = deathPos and {X=deathPos.X, Y=deathPos.Y, Z=deathPos.Z} or nil,
        Deadline=UGCGameSystem.GetServerTimeSec() + duration}
    state.Sessions[key] = session
    arm(gm, session, 'Choice', duration)
    send(session, 'Choice')
    return true
end

-- 接受当前死亡会话的操作。购买尝试编号只用于核对取消或弹窗打开失败。
function M.Choose(gm, controller, sessionId, action, buyAttempt)
    local state = gm and gm:HasAuthority() and gm.PaidReviveState
    if not state then return end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(controller)
    local session = key and state.Sessions[key]
    if not session or session.Controller ~= controller or session.Id ~= sessionId then return end
    if action == 'CancelBuy' or action == 'BuyUnavailable' then
        -- 只释放当前购买尝试。迟到的取消不能结束后续尝试或正在扣除凭证的交易。
        if session.Phase ~= 'Buying' or session.BuyAttempt ~= buyAttempt or state.Trades[session.UID] ~= session then return end
        state.Trades[session.UID] = nil
        retry(gm, session, action == 'CancelBuy' and '已取消购买' or '购买界面暂不可用')
        return
    end
    if session.Phase ~= 'Choice' then return end
    if action == 'GiveUp' or session.Deadline <= UGCGameSystem.GetServerTimeSec() then
        finish(gm, session, 'Closed'); return
    end
    if action ~= 'Buy' or UGCPlayerStateSystem.IsAlive(key) then return end
    if hasCredit(key, state.ItemId) then consume(gm, state, session); return end
    if not productReady(state) then retry(gm, session, '复活商品暂不可用'); return end
    local balance = UGCCommoditySystem.GetTicket(key)
    if type(balance) ~= 'number' then retry(gm, session, '无法读取官方绿洲币余额'); return end
    if balance < Price then retry(gm, session, '绿洲币余额不足'); return end
    session.BuyAttempt = (session.BuyAttempt or 0) + 1
    state.Trades[session.UID] = session
    arm(gm, session, 'Buying', config(gm, 'ReviveTradeSeconds'))
    UnrealNetwork.CallUnrealRPC(controller, controller, 'ClientPaidReviveBuy', session.Id, state.ProductId, Price,
        session.BuyAttempt)
end

-- 判断此玩家是否还有资格阻止当前守点结算。
function M.IsPending(gm, key)
    return gm.PaidReviveState ~= nil and gm.PaidReviveState.Sessions[key] ~= nil
end

-- 读取原生复活确认，返回是否为已消耗凭证的复活；若规划了队友身边落点则校准确保落位精准。
function M.OnRespawn(gm, key, respawnedController)
    local state = gm.PaidReviveState
    local targetLoc = state and state.PendingRespawnLocation and state.PendingRespawnLocation[key]
    if state and state.PendingRespawnLocation then
        state.PendingRespawnLocation[key] = nil
    end
    -- 复活完成后立刻把全局默认复活方式恢复为原地复活，避免旧的指定坐标残留影响其他路径。
    local methodSpot = EUGCPlayerRespawnPointSelectionMethod and EUGCPlayerRespawnPointSelectionMethod.RespawnOnTheSpot or 0
    UGCPlayerPawnSystem.SetDefaultPlayerRespawnPointSelectionMethod(methodSpot, {X=0,Y=0,Z=0})
    if targetLoc then
        local function snapToTeammate()
            local pc = valid(respawnedController) and respawnedController or UGCGameSystem.GetPlayerControllerByPlayerKey(key)
            local pawn = valid(pc) and UGCGameSystem.GetPlayerPawnByPlayerController(pc) or UGCGameSystem.GetPlayerPawnByPlayerKey(key)
            if not valid(pawn) then return false end
            local pos = pawn:K2_GetActorLocation()
            local tol = TeammateRespawnConfig.SnapTolerance
            if not pos or ((pos.X - targetLoc.X)^2 + (pos.Y - targetLoc.Y)^2 + (pos.Z - targetLoc.Z)^2) > tol^2 then
                pcall(function() pawn:K2_SetActorLocation(targetLoc, false, {}, true) end)
            end
            return true
        end
        if not snapToTeammate() then
            UGCTimerUtility.CreateLuaTimer(0.15, snapToTeammate, false, 'EscapeX.PaidRevive.Snap.' .. tostring(key))
        end
    end
    local session = state and state.Sessions[key]
    if not session then return false end
    local paid = session.Phase == 'Spawning'
    finish(gm, session, 'Revived')
    return paid
end

-- 关闭离线会话。不消耗之后才到账的购买凭证。
function M.OnExit(gm, key)
    local state = gm.PaidReviveState
    local session = state and state.Sessions[key]
    if session then finish(gm, session, 'Closed') end
end

-- 结局触发时取消指定玩家的付费复活选择，不扣费也不触发旧遭遇判负。
function M.CancelForEnding(gm, key)
    local state = gm and gm.PaidReviveState
    local session = state and state.Sessions[key]
    if session then
        finish(gm, session, 'Reset', '')
    end
end

-- GM 重置前释放守点会话，不触发被主动重置的旧遭遇判负。
function M.CancelEncounter(gm, team)
    local state = gm.PaidReviveState
    if not state then return end
    for key, session in pairs(state.Sessions) do
        if team.Assigned(gm, key) then
            finish(gm, session, 'Reset', '守点已重置，未使用的凭证会保留')
        end
    end
end

-- 解除交易委托及计时器；不在游戏销毁期间触发新的守点结算。
function M.Shutdown(gm)
    local state = gm.PaidReviveState
    if not state then return end
    gm.PaidReviveState = nil
    UGCCommoditySystem.BuyUGCCommodityResultDelegate:Remove(onBought, gm)
    UGCCommoditySystem.UseUGCCommodityResultDelegate:Remove(onUsed, gm)
    for _, session in pairs(state.Sessions) do
        if session.Timer then UGCTimerUtility.RemoveLuaTimer(session.Timer) end
    end
end

return M
