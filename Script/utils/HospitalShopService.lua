-- 仅由服务器控制器调用；价格、次数和发货均不信任客户端。
local HospitalShopService = {}
local DisplayLoadout = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DisplayWeaponLoadout")
local Display = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DisplayCommodity")
local RandomShop = UGCGameSystem.UGCRequire("Script.utils.HospitalShopRandom")
local Delivery = UGCGameSystem.UGCRequire("Script.utils.HospitalShopDelivery")
local Stock = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseShopStock")
local Team = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseTeamPolicy")
local Catalog = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseCatalog")
local SfxConfig = UGCGameSystem.UGCRequire("Script.Gameplay.SFX.SfxConfig")
local Sfx = UGCGameSystem.UGCRequire("Script.Gameplay.SFX.SfxService")

local function Valid(Object)
    return Object ~= nil and KismetSystemLibrary.IsValid(Object)
end

local function IsInteger(Value, Minimum)
    return type(Value) == "number" and Value == Value and Value < math.huge
        and Value >= Minimum and Value == math.floor(Value)
end

-- 将账本余额写入玩家状态，供该玩家的常驻 HUD 读取。
local function PublishFunds(State, Funds)
    if not Valid(State) or State.SchoolGold == Funds then return end
    State.SchoolGold = Funds
    State:ForceNetUpdate()
end

-- 在权威账本扣款、加奖或退款，并同步显示用余额。
local function ChangeFunds(Key, Record, Delta)
    Record.Funds = Record.Funds + Delta
    PublishFunds(UGCGameSystem.GetPlayerStateByPlayerKey(Key), Record.Funds)
end

-- 取得玩家本局唯一的金币账本。防守重启与商店切换均不会重新发放初始金币。
local function PlayerRecord(GM, Key)
    GM.ShopPlayers = GM.ShopPlayers or {}
    local Record = GM.ShopPlayers[Key]
    if not Record then
        Record = { BoughtCounts = {}, Funds = Catalog.StartingGold }
        GM.ShopPlayers[Key] = Record
    end
    return Record
end

-- 玩家登录或玩家状态就绪时重发账本余额，重连延用本局记录。
function HospitalShopService.SyncSchoolFunds(GM, Key, State)
    if not (Valid(GM) and GM:HasAuthority() and IsInteger(Key, 0) and Valid(State)) then return end
    PublishFunds(State, PlayerRecord(GM, Key).Funds)
end

-- 检查或扣除常驻金币。封窗与常驻商店、展示点共享同一笔个人余额。
-- 只有板槽已通过最终校验时才传 Spend=true，期间无需打开商店。
function HospitalShopService.UseSchoolFunds(GM, Key, Cost, Spend)
    assert(Valid(GM) and GM:HasAuthority() and IsInteger(Key, 0), 'INVALID_SCHOOL_FUNDS_OWNER')
    assert(IsInteger(Cost, 1), 'INVALID_SCHOOL_FUNDS_COST')
    local Record = PlayerRecord(GM, Key)
    if Record.bBusy then return false, 'FUNDS_BUSY' end
    if Record.Fault then return false, 'FUNDS_UNAVAILABLE' end
    if Record.Funds < Cost then return false, 'INSUFFICIENT_FUNDS' end
    if Spend then ChangeFunds(Key, Record, -Cost) end
    return true
end

-- 将已结算的击杀赏金加到常驻金币。发货失败的退款仍在同一余额上加回原扣款。
function HospitalShopService.CreditSchoolFunds(GM, Key, Amount)
    assert(Valid(GM) and GM:HasAuthority() and IsInteger(Key, 0), 'INVALID_SCHOOL_FUNDS_OWNER')
    assert(IsInteger(Amount, 1), 'INVALID_SCHOOL_FUNDS_CREDIT')
    local Record = PlayerRecord(GM, Key)
    ChangeFunds(Key, Record, Amount)
end

local function EnsureRound(PC)
    if PC.bHospitalShopBuying then return end
    PC.HospitalShopPlayerRecord = nil
    PC.HospitalShopTransactionFault = nil
    PC.HospitalCommodityBoughtCount = {}
    local Point = PC.DefenseShopPoint
    local GM = UGCGameSystem.GetGameMode()
    if not Valid(GM) or not Valid(Point) or not Point.Enabled then return end
    local Config = Catalog.Shops[Point.ShopConfigId]
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if not Config or type(Key) ~= "number" or Key < 0 or not UGCPlayerStateSystem.IsAlive(Key) then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not Valid(Pawn) or not Valid(Point.InteractionPoint) then return end
    if not Catalog.CanUseShop(Point, Pawn) then return end

    local Run, RoundID, Wave
    if Config.StandaloneLevel then
        if UGCGameSystem.GetCurrentLevel(Point, true) ~= Config.StandaloneLevel
            or UGCGameSystem.GetCurrentLevel(Pawn, true) ~= Config.StandaloneLevel then return end
        RoundID, Wave = Config.StandaloneLevel .. ":SpawnShop", 1
    else
        local Service = GM.ZombieDefenseService
        if not Service or Service.Closed then return end
        local Encounter = Catalog.EncounterFor(Point)
        Run = Service.Runs[Encounter]
        if not Run or not Service.Registry:ValidateForStart(Encounter) then return end
        local State = Run.Session.State
        if Run.Error or Run.Session.Error or
            (State ~= "Preparing" and State ~= "Fighting" and State ~= "Resting") then return end
        local Registered = false
        for _, Actor in ipairs(Service.Registry:GetPoints(Encounter, "Shop") or {}) do
            if Actor == Point then Registered = true; break end
        end
        if not Registered or not Team.CanShop(GM, Encounter, Key) then return end
        RoundID, Wave = Run.Session.InstanceId, math.max(1, Run.Session.WaveIndex)
    end

    local Record = PlayerRecord(GM, Key)
    -- 防守商店的限购与特供随本轮结束而清除，金币、交易锁和请求去重始终属于玩家。
    local Offers = Record
    if Run then
        Run.ShopOffers = Run.ShopOffers or {}
        Offers = Run.ShopOffers[Key]
        if not Offers then
            Offers = { BoughtCounts = {} }
            Run.ShopOffers[Key] = Offers
        end
    end
    PC.HospitalShopPlayerRecord = Record
    PC.HospitalShopTransactionFault = Record.Fault
    PC.HospitalCommodityBoughtCount = Offers.BoughtCounts
    PC.HospitalShopLastRequestID = math.max(PC.HospitalShopLastRequestID or 0, Record.LastRequestID or 0)
    return { HospitalShopRoundID = RoundID, Day = Wave, Pawn = Pawn, Offers = Offers }
end

function HospitalShopService.Open(PC, Point)
    if PC.bHospitalShopBuying or not Valid(Point) then return end
    local World = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseWorldPoints")
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(World.Classes.Shop))
    if not Class or not UE.IsA(Point, Class) then return end
    local Previous = PC.DefenseShopPoint
    PC.DefenseShopPoint = Point
    if EnsureRound(PC) then
        UnrealNetwork.CallUnrealRPC(PC, PC, "ClientOpenDefenseShop")
    else
        PC.DefenseShopPoint = Previous
        UnrealNetwork.CallUnrealRPC(PC, PC, "ClientDefenseShopDenied", Point)
    end
end

local function SetTransactionFault(PC, Fault)
    PC.HospitalShopTransactionFault = Fault
    PC.HospitalShopPlayerRecord.Fault = Fault
end

local function CopyCounts(Source)
    local Result = {}
    for ID, Count in pairs(Source or {}) do Result[tostring(ID)] = Count end
    return Result
end

local SnapshotFields = { "CommodityID", "ItemID", "ItemNum", "ItemType", "Tag", "Name", "Price",
    "MaxCommodityCount", "Description", "OriginalPrice" }

local function CaptureOffer(ID, Context)
    if Context.Offers[ID] ~= nil then return Context.Offers[ID] end
    local Row = Context.ByID[ID]
    if not Row or not RandomShop.IsPurchasable(Row) then return nil end
    local Data = {}
    for _, Field in ipairs(SnapshotFields) do Data[Field] = Row[Field] end
    Data.Tag = RandomShop.CopyTags(Row.Tag)
    local OK, Plan = pcall(Delivery.BuildPlan, Data, Context.Packages)
    if not OK then
        Context.Offers[ID] = false
        ugcprint("[HospitalShop] invalid delivery id=" .. tostring(ID) .. " error=" .. tostring(Plan))
        return nil
    end
    Data.DeliveryPlan = Plan
    Context.Offers[ID] = Data
    return Data
end

local function BuildOffers(Record, Pool, Previous, Context)
    local Lock = Record.RandomLock
    local IDs = RandomShop.Draw(Pool, Previous, nil, Lock and Lock.Data.CommodityID, Lock and Lock.Slot)
    local Offers = {}
    for Index, ID in ipairs(IDs) do
        local Data = Lock and Index == Lock.Slot and Delivery.Copy(Lock.Data) or (ID > 0 and CaptureOffer(ID, Context))
        Offers[Index] = Data or false
        if not Data then IDs[Index] = 0 end
    end
    return IDs, Offers
end

local function ReadEffectivePool(Day)
    local Context = Stock.Context()
    local Pool = RandomShop.BuildPool(Context.Rows, Day, Context.PoolRows)
    -- 不让无效发货配置进入可收费刷新的候选池。
    for Index = #Pool, 1, -1 do
        if not CaptureOffer(Pool[Index], Context) then
            for _, Report in ipairs(Pool.Report) do if Report.CommodityID == Pool[Index] then Report.Reason = "物品或礼包配置无效" end end
            table.remove(Pool, Index)
        end
    end
    return Pool, Context
end

local function EnsureDaily(PC, Manager)
    local Record = Manager.Offers
    -- 准备期并入第一波，开波时无需重复刷新。
    local Day = math.max(1, math.floor(Manager.Day or 0))
    local Pool, Context = ReadEffectivePool(Day)
    local Daily = Record.RandomDaily
    if Daily and Daily.BoughtCounts then
        for ID, Count in pairs(Daily.BoughtCounts) do
            Record.BoughtCounts[ID] = math.max(Record.BoughtCounts[ID] or 0, Count)
        end
        Daily.BoughtCounts = nil
    end
    if not Daily or Daily.Day ~= Day then
        Record.RandomOfferSerial = (Record.RandomOfferSerial or 0) + 1
        local IDs, Offers = BuildOffers(Record, Pool, nil, Context)
        Daily = { Day = Day, IDs = IDs, Offers = Offers, RefreshUsed = 0,
            OfferVersion = Record.RandomOfferSerial }
        Record.RandomDaily = Daily
    else
        -- 兼容旧记录；次数统一存入整局字典，换夜绝不清空。
        if not Daily.Offers then
            Daily.IDs, Daily.Offers = BuildOffers(Record, Pool, Daily.IDs, Context)
            Record.RandomOfferSerial = (Record.RandomOfferSerial or 0) + 1
            Daily.OfferVersion = Record.RandomOfferSerial
        end
    end
    return Daily, Pool, Context
end

function HospitalShopService.SendState(PC)
    if PC.bHospitalShopBuying then return end
    local Manager = EnsureRound(PC)
    if PC.HospitalShopPlayerRecord and PC.HospitalShopPlayerRecord.bBusy then return end
    local RandomState = { Ready = false, CommodityIDs = {}, BoughtCounts = {},
        RefreshCost = RandomShop.RefreshCost, RefreshLimit = RandomShop.RefreshLimit, RefreshUsed = 0 }
    if Manager and Manager.HospitalShopRoundID and PC.HospitalShopPlayerRecord then
        local OK, Daily, Pool = pcall(EnsureDaily, PC, Manager)
        if OK then
            local IDs = {}
            for Index, ID in ipairs(Daily.IDs) do IDs[Index] = ID end
            local Offers = {}
            for Index, Data in ipairs(Daily.Offers) do
                local View = {}
                if Data then for _, Field in ipairs(SnapshotFields) do View[Field] = Data[Field] end end
                Offers[Index] = View
            end
            local Lock = Manager.Offers.RandomLock
            RandomState = { Ready = true, Day = Daily.Day, CommodityIDs = IDs, Offers = Offers,
                BoughtCounts = CopyCounts(PC.HospitalCommodityBoughtCount), OfferVersion = Daily.OfferVersion,
                LockedCommodityID = Lock and Lock.Data.CommodityID or 0, LockedSlot = Lock and Lock.Slot or 0,
                RefreshCost = RandomShop.RefreshCost, RefreshLimit = RandomShop.RefreshLimit,
                RefreshUsed = Daily.RefreshUsed, CanReplace = RandomShop.CanReplace(Pool, Daily.IDs, Lock and Lock.Data.CommodityID) }
        else
            ugcprint("[HospitalShop] random state failed=" .. tostring(Daily))
        end
    end
    PC.HospitalShopRevision = (PC.HospitalShopRevision or 0) + 1
    local Snapshot = {
        InfiniteFunds = Manager ~= nil and Manager.Pawn.EscapeXGMUnlimitedShop == true,
        RoundID = Manager and Manager.HospitalShopRoundID or "",
        GameDay = Manager and math.max(1, math.floor(Manager.Day or 0)) or 1,
        Revision = PC.HospitalShopRevision,
        Funds = PC.HospitalShopPlayerRecord and PC.HospitalShopPlayerRecord.Funds or 0,
        BoughtCounts = CopyCounts(PC.HospitalCommodityBoughtCount),
        RandomState = RandomState,
        LastProcessedID = PC.HospitalShopLastRequestID or 0,
        Ready = Manager ~= nil and Manager.HospitalShopRoundID ~= nil and PC.HospitalShopTransactionFault == nil,
        Fault = PC.HospitalShopTransactionFault ~= nil,
        Message = PC.DefenseShopMessage,
    }
    UnrealNetwork.CallUnrealRPC(PC, PC, "RPC_Client_HospitalShopState", Snapshot)
    PC.DefenseShopMessage = nil
end

-- 根据成交发货计划向购买者派发弹药（S_Ammo）或燃气燃料（S_Fuel）补充音效。
local function notifyDeliverySupplySfx(PC, Plan)
    if type(Plan) ~= "table" then return end
    local fuelId = SfxConfig.Monitor and SfxConfig.Monitor.FuelItemId or 831309001
    local hasAmmo, hasFuel = false, false
    local function inspectItem(itemId)
        if type(itemId) ~= "number" or itemId <= 0 then return end
        if itemId == fuelId then
            hasFuel = true
            return
        end
        local ok, isAmmo = pcall(UGCItemSystemV2.HasItemTagV2, itemId, "Item.Ammo")
        if ok and isAmmo then hasAmmo = true end
    end
    for _, entry in ipairs(Plan) do
        if type(entry) == "table" then
            inspectItem(entry.ItemID or entry.ItemId)
        end
    end
    if type(Plan.ReserveAmmo) == "number" and Plan.ReserveAmmo > 0 then hasAmmo = true end
    if hasFuel then Sfx.PlayForPlayer(PC, "S_Fuel") end
    if hasAmmo then Sfx.PlayForPlayer(PC, "S_Ammo") end
end

-- 扣款并发货。发货失败会撤销本次物品变动并退钱，无法撤销时锁定该余额帐本。
local function GivePaid(PC, Record, Pawn, Data, Plan, RequestID)
    local Cost = Pawn.EscapeXGMUnlimitedShop == true and 0 or Data.Price
    if Record.Funds < Cost then return "金币不足" end
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    local Before = Delivery.Snapshot(Pawn, Plan)
    local Transaction = { CommodityID = Data.CommodityID, Price = Cost, RequestID = RequestID,
        DeliveryPlan = Delivery.Copy(Plan), Before = Before }
    local function SetFault(Fault)
        Record.Fault = Fault
        if PC.HospitalShopPlayerRecord == Record then PC.HospitalShopTransactionFault = Fault end
    end
    ChangeFunds(Key, Record, -Cost)
    SetFault(Transaction)
    local Fulfillment = Plan.InitialClip ~= nil and DisplayLoadout or Delivery
    local AddedOK, Added = pcall(Fulfillment.Give, Pawn, Plan, Transaction)
    if AddedOK then
        SetFault(nil)
        notifyDeliverySupplySfx(PC, Plan)
        return "购买成功：" .. tostring(Data.Name), true, Transaction
    end
    local Restored, Error = pcall(Fulfillment.Rollback, Pawn, Before, Transaction)
    if Restored then
        ChangeFunds(Key, Record, Cost)
        SetFault(nil)
        ugcprint("[HospitalShop] delivery failed and refunded id=" .. tostring(Data.CommodityID) .. " result=" .. tostring(Added))
        return "物品未完整发放，已退款，请检查背包空间或商品配置"
    end
    ugcprint("[HospitalShop] TRANSACTION_FAULT id=" .. tostring(Data.CommodityID) .. " rollback=" .. tostring(Error))
    return "发货状态异常，请检查服务器日志"
end

local function ExecutePurchase(PC, Manager, ID, RoundID, Day, OfferVersion)
    if not Manager or not Manager.HospitalShopRoundID then return "商店暂不可用" end
    if RoundID ~= Manager.HospitalShopRoundID then return "本局信息已更新，请重新购买" end
    if PC.HospitalShopTransactionFault then return "发货状态异常，请检查服务器日志" end
    local Daily, _, Context = EnsureDaily(PC, Manager)
    -- 当前渠道目录同时拦截已锁定或已进入当日快照的旧商品。
    if not Context.ByID[ID] then return "商品不存在" end
    local Data
    for Index, OfferID in ipairs(Daily.IDs) do if OfferID == ID then Data = Daily.Offers[Index] end end
    Data = Data or CaptureOffer(ID, Context)
    if not Data then return Context.ByID[ID] and "商品或发货配置无效，请检查商品表与礼包表" or "商品不存在" end
    if not RandomShop.ValidTags(Data) then return "商品不存在" end
    if not RandomShop.IsPurchasable(Data) then
        return "商品配置无效"
    end
    local Counts = PC.HospitalCommodityBoughtCount
    if not RandomShop.HasTag(Data, 0) and RandomShop.HasTag(Data, 1) then
        if Day ~= Daily.Day or OfferVersion ~= Daily.OfferVersion then return "特供商品已更新，请重新选择" end
        if not RandomShop.Contains(Daily.IDs, ID) then return "该商品不在当前特供中" end
    end
    local Bought = Counts[ID] or 0
    local Unlimited = Manager.Pawn.EscapeXGMUnlimitedShop == true
    if not Unlimited and Data.MaxCommodityCount > 0 and Bought >= Data.MaxCommodityCount then return "该商品已售罄" end
    local Cost = Unlimited and 0 or Data.Price
    local Record = PC.HospitalShopPlayerRecord
    if Record.Funds < Cost then return "金币不足" end

    local Valid, Plan = pcall(function() return Data.DeliveryPlan or Delivery.BuildPlan(Data, Context.Packages) end)
    if not Valid then
        ugcprint("[HospitalShop] invalid commodity id=" .. tostring(ID) .. " error=" .. tostring(Plan))
        return "商品发货配置无效，请检查物品类型与发货表"
    end
    local Message, Success = GivePaid(PC, Record, Manager.Pawn, Data, Plan, PC.HospitalShopLastRequestID)
    if Success then
        if not Unlimited then Counts[ID] = Bought + 1 end
        local Lock = Manager.Offers.RandomLock
        if Lock and Lock.Data.CommodityID == ID then Manager.Offers.RandomLock = nil end
        ugcprint(string.format("[HospitalShop] bought id=%d request=%d round=%s cost=%d count=%d",
            ID, PC.HospitalShopLastRequestID, RoundID, Cost, Counts[ID] or 0))
    end
    return Message, Success
end

local function RunAction(PC, RequestID, Callback)
    if PC.bHospitalShopBuying then return end
    local Context = EnsureRound(PC)
    local Record = PC.HospitalShopPlayerRecord
    if not Record then
        PC.DefenseShopMessage = "商店暂不可用，请靠近商店后重试"
        HospitalShopService.SendState(PC)
        return
    end
    if Record.bBusy then return end
    if not IsInteger(RequestID, 1) or RequestID > 2147483647 then
        HospitalShopService.SendState(PC)
        return
    end
    if RequestID <= (PC.HospitalShopLastRequestID or 0) then
        HospitalShopService.SendState(PC)
        return
    end
    -- 请求序号跨局递增，重放旧包也不能在新一局再次发货。
    PC.HospitalShopLastRequestID = RequestID
    Record.LastRequestID, Record.bBusy = RequestID, true
    PC.bHospitalShopBuying = true
    local OK, Message, Success = pcall(Callback, Context)
    PC.bHospitalShopBuying = false
    Record.bBusy = false
    if not OK then
        ugcprint("[HospitalShop] purchase error=" .. tostring(Message))
        Message = PC.HospitalShopTransactionFault and "发货状态异常，请检查服务器日志" or "商店操作失败，请稍后重试"
        Success = false
    end
    if Success == true then
        Sfx.PlayForPlayer(PC, "S_Buy")
    else
        Sfx.PlayForPlayer(PC, "S_Fail")
    end
    ugcprint("[HospitalShop] result request=" .. tostring(RequestID) .. " message=" .. tostring(Message))
    PC.DefenseShopMessage = Message
    HospitalShopService.SendState(PC)
end

function HospitalShopService.Buy(PC, ID, RequestID, RoundID, Day, OfferVersion)
    RunAction(PC, RequestID, function(Manager)
        if not IsInteger(ID, 1) then return "商品编号无效" end
        return ExecutePurchase(PC, Manager, ID, RoundID, Day, OfferVersion)
    end)
end

function HospitalShopService.Refresh(PC, RequestID, RoundID, Day, OfferVersion)
    RunAction(PC, RequestID, function(Manager)
        if not Manager or not Manager.HospitalShopRoundID then return "商店暂不可用" end
        if RoundID ~= Manager.HospitalShopRoundID then return "本局信息已更新" end
        if PC.HospitalShopTransactionFault then return "发货状态异常，请检查服务器日志" end
        local Daily, Pool, Context = EnsureDaily(PC, Manager)
        if Day ~= Daily.Day or OfferVersion ~= Daily.OfferVersion then return "特供商品已更新，请重试" end
        local Unlimited = Manager.Pawn.EscapeXGMUnlimitedShop == true
        if not Unlimited and RandomShop.RefreshLimit > 0 and Daily.RefreshUsed >= RandomShop.RefreshLimit then return "本波刷新次数已用完" end
        local Lock = Manager.Offers.RandomLock
        if not RandomShop.CanReplace(Pool, Daily.IDs, Lock and Lock.Data.CommodityID) then return "暂无可替换的特供商品" end
        local Record = PC.HospitalShopPlayerRecord
        local Cost = Unlimited and 0 or RandomShop.RefreshCost
        if Record.Funds < Cost then return "金币不足" end
        local IDs, Offers = BuildOffers(Manager.Offers, Pool, Daily.IDs, Context)
        if RandomShop.SameSet(IDs, Daily.IDs) then return "暂无可替换的特供商品" end
        ChangeFunds(UGCGameSystem.GetPlayerKeyByPlayerController(PC), Record, -Cost)
        SetTransactionFault(PC, { Action = "Refresh", Price = Cost, RequestID = RequestID })
        Daily.IDs = IDs
        Daily.Offers = Offers
        if not Unlimited then Daily.RefreshUsed = Daily.RefreshUsed + 1 end
        Manager.Offers.RandomOfferSerial = Manager.Offers.RandomOfferSerial + 1
        Daily.OfferVersion = Manager.Offers.RandomOfferSerial
        SetTransactionFault(PC, nil)
        ugcprint(string.format("[HospitalShop] refresh day=%d used=%d cost=%d", Daily.Day, Daily.RefreshUsed, Cost))
        return "特供商品已刷新", true
    end)
end

function HospitalShopService.Lock(PC, ID, RequestID, RoundID, Day, OfferVersion)
    RunAction(PC, RequestID, function(Manager)
        if not Manager or not Manager.HospitalShopRoundID then return "商店暂不可用" end
        if RoundID ~= Manager.HospitalShopRoundID then return "本局信息已更新" end
        if PC.HospitalShopTransactionFault then return "发货状态异常，请检查服务器日志" end
        if not IsInteger(ID, 1) then return "商品编号无效" end
        local Daily = EnsureDaily(PC, Manager)
        if Day ~= Daily.Day or OfferVersion ~= Daily.OfferVersion then return "特供商品已更新，请重试" end
        local Record, Slot = Manager.Offers
        for Index, Value in ipairs(Daily.IDs) do if Value == ID then Slot = Index end end
        if not Slot then return "该商品不在当前特供中" end
        if Record.RandomLock and Record.RandomLock.Data.CommodityID == ID then
            Record.RandomLock = nil
        else
            if Record.RandomLock then return "最多锁定一件商品，请先解锁" end
            local Data = Daily.Offers[Slot]
            if not Manager.Pawn.EscapeXGMUnlimitedShop and Data.MaxCommodityCount > 0
            and (Record.BoughtCounts[ID] or 0) >= Data.MaxCommodityCount then return "已售罄商品不能锁定" end
            Record.RandomLock = { Slot = Slot, Data = Delivery.Copy(Data) }
        end
        Record.RandomOfferSerial = Record.RandomOfferSerial + 1
        Daily.OfferVersion = Record.RandomOfferSerial
        return Record.RandomLock and "商品已锁定，跨波与刷新保留" or "商品已解锁", true
    end)
end

-- 仅信任服务端地图实例和商品表。点位锁跨玩家，余额锁与普通商店共用。
function HospitalShopService.BuyDisplay(PC, Point, RequestID)
    if not IsInteger(RequestID, 1) or RequestID > 2147483647
        or RequestID <= (PC.DisplayShopLastRequestID or 0) then return end
    PC.DisplayShopLastRequestID = RequestID
    local function Reply(Message, Success)
        UnrealNetwork.CallUnrealRPC(PC, PC, "ClientDisplayCommodityResult", RequestID, Message, Success == true)
    end
    if PC.bHospitalShopBuying then Reply("交易处理中"); return end
    local GM = UGCGameSystem.GetGameMode()
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not Valid(GM) or not IsInteger(Key, 0) or not UGCPlayerStateSystem.IsAlive(Key)
        or not Display.IsPoint(Point) or not Display.IsReachable(PC, Point, Pawn) then
        Reply("展示点不可购买")
        return
    end
    local Remaining = Point.RemainingSales
    if Remaining ~= -1 and not IsInteger(Remaining, 1) then Reply("已售罄"); return end
    local Record = PlayerRecord(GM, Key)
    if Point.DisplaySaleBusy or Record.bBusy then Reply("交易处理中"); return end
    if Record.Fault then Reply("发货状态异常，请检查服务器日志"); return end

    Point.DisplaySaleBusy, Record.bBusy = true, true
    local OK, Message, Success, Transaction = pcall(function()
        local Data = Stock.DisplayRow(Point.CommodityID)
        if not Data then return "商品不存在" end
        local Plan = DisplayLoadout.BuildPlan(Data)
        return GivePaid(PC, Record, Pawn, Data, Plan, RequestID)
    end)
    if OK and Success and Remaining > 0 then Point.RemainingSales = Remaining - 1 end
    Point.DisplaySaleBusy, Record.bBusy = false, false
    if not OK then
        ugcprint("[DisplayCommodity] purchase error request=" .. tostring(RequestID) .. " error=" .. tostring(Message))
        Reply("商店操作失败，请查看日志")
        return
    end
    -- 持枪是成交后的动作，切换失败时仍保留已发放的套装和成交结果。
    if Success and Transaction.WeaponInstanceID then
        local Equipped, Error = pcall(DisplayLoadout.EquipIfUnarmed, PC, Pawn, Transaction)
        if not Equipped then
            ugcprint("[DisplayCommodity] auto-equip failed request=" .. tostring(RequestID) .. " error=" .. tostring(Error))
        end
    end
    Reply(Message, Success)
    if Point.RemainingSales == 0 then Point:K2_DestroyActor() end
end

return HospitalShopService
