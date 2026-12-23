-- 常驻商品页面的交互；资金由外层 WBP_HospitalShop 管理。
local HospitalShopData = UGCGameSystem.UGCRequire("Script.UI.Hospital.HospitalShopData")

local Stock = UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseShopStock")
local WBP_HospitalShop = { bInitDoOnce = false }

-- 独立子页面共用行为；控件和页面状态各自独立。
function WBP_HospitalShop.AttachWidget(Owner, PanelName, AssetName, X, Y, Width, Height)
    local Panel = assert(Owner:GetWidgetFromName(PanelName), "missing shop canvas " .. PanelName)
    local Path = "Asset/UI/Hospital/" .. AssetName .. "." .. AssetName .. "_C"
    local Class = assert(UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Path)), "missing shop class " .. AssetName)
    local Widget = assert(UserWidget.NewWidgetObjectBP(UGCGameSystem.GetLocalPlayerController(), Class),
        "could not create " .. AssetName)
    local Slot = assert(Panel:AddChildToCanvas(Widget), "could not attach " .. AssetName)
    Slot:SetPosition({X = X, Y = Y})
    Slot:SetSize({X = Width, Y = Height})
    return Widget
end

-- Leave the full button rectangle as the only hit target, including its label.
local function SetupPager(page, button, contentName, handler)
    local content = page:GetWidgetFromName(contentName)
    if content then content:SetVisibility(ESlateVisibility.HitTestInvisible) end
    local slot = WidgetLayoutLibrary.SlotAsCanvasSlot(button)
    if slot then slot:SetZOrder(10) end
    button:SetVisibility(ESlateVisibility.Visible)
    button.OnClicked:Add(handler, page)
end

function WBP_HospitalShop:Construct()
    if not self.bInitDoOnce then
        SetupPager(self, self.Btn_Previous, "CP_Btn_Previous", self.OnPreviousClicked)
        SetupPager(self, self.Btn_Next, "CP_Btn_Next", self.OnNextClicked)
        self.bInitDoOnce = true
    end
end

function WBP_HospitalShop:InitPage()
    self.bRandomShop = false
    self:CacheCards()
    self:ReloadCatalog()
    self:ResetView()
end

function WBP_HospitalShop:CacheCards()
    if self.Cards then return end
    local Cards = {}
    for Index = 1, 6 do
        Cards[Index] = self:GetWidgetFromName("ShopItem_" .. tostring(Index))
            or WBP_HospitalShop.AttachWidget(self, "CP_ProductGrid", "WBP_HospitalShopItem", 0, 0, 340, 228)
    end
    self.ShopDetailView = self:GetWidgetFromName("ShopDetail")
        or WBP_HospitalShop.AttachWidget(self, "CP_Page", "WBP_CommodityIntro", 1064, 0, 480, 648)
    self.Cards = Cards
end

function WBP_HospitalShop:ReloadCatalog()
    local Succeeded, Rows = pcall(Stock.Rows)
    if not Succeeded then
        ugcprint("[HospitalShop] 商品表读取失败：" .. tostring(Rows))
        Rows = {}
    end
    local Errors
    self.Catalog, Errors = HospitalShopData.BuildCatalog(Rows or {})
    for _, Error in ipairs(Errors) do
        ugcprint("[HospitalShop] " .. Error)
    end
end

function WBP_HospitalShop:OnOpen()
    if not self.Cards then self:CacheCards() end
    self:OnClose()
    self.bShopStateReceived = false
    self.DisplayFunds = nil
    self.ShopPlayerController = UGCGameSystem.GetLocalPlayerController()

    self:ReloadCatalog()
    self:ResetView()
    self:RefreshPurchaseState()
    self:RequestShopState()
    -- 仅同步状态，不重发购买；购买回包延迟时也保持防连点。
    self.ShopStateTimer = UGCTimerUtility.CreateLuaTimer(5, function()
        self:RequestShopState()
    end, true)
end

function WBP_HospitalShop:RequestShopState()
    local PC = self.ShopPlayerController
    if PC then UnrealNetwork.CallUnrealRPC(PC, PC, "RPC_Server_RequestHospitalShopState") end
end

function WBP_HospitalShop:OnShopStateUpdate(State)
    self.bShopStateReceived = true
    self.DisplayFunds = State.Funds
    self:RefreshPurchaseState()
end

function WBP_HospitalShop:GetPurchaseState(Data)
    local PC = self.ShopPlayerController
    local Snapshot = PC and PC.HospitalShopState
    local Ready = self.bShopStateReceived == true and Snapshot ~= nil
    local Counts = Ready and Snapshot.BoughtCounts or {}
    local Limit = Data and Data.PurchaseLimit or 0
    local Bought = Ready and Data and (Counts[tostring(Data.CommodityID)] or 0) or 0
    local Unlimited = Ready and Snapshot.InfiniteFunds == true
    local Remaining = Ready and not Unlimited and Limit > 0 and math.max(0, Limit - Bought) or nil
    local Price = Data and Data.Price
    local ItemID = Data and tonumber(Data.ItemID)
    local ItemNum = Data and tonumber(Data.ItemNum)
    local ConfigValid = Price ~= nil and Price >= 0 and Price == math.floor(Price)
        and ItemID ~= nil and ItemID > 0 and ItemID == math.floor(ItemID)
        and ItemNum ~= nil and ItemNum > 0 and ItemNum == math.floor(ItemNum)
    return {
        Funds = self.DisplayFunds,
        InfiniteFunds = Unlimited,
        RemainingPurchases = Remaining,
        bSoldOut = Remaining ~= nil and Remaining <= 0,
        bPending = PC ~= nil and PC.HospitalShopPendingPurchase ~= nil,
        bReady = Ready and Snapshot.Ready == true,
        bConfigValid = ConfigValid,
        bLocked = false,
        bCanLock = false,
        UnavailableText = Ready and (Snapshot.Fault and "发货状态异常" or "商店暂不可用") or "同步中…",
    }
end

function WBP_HospitalShop:BeginShopRequest(Kind)
    local PC = self.ShopPlayerController
    if not PC or PC.HospitalShopPendingPurchase then return end
    PC.HospitalShopNextRequestID = (PC.HospitalShopNextRequestID or 0) + 1
    PC.HospitalShopPendingPurchase = { RequestID = PC.HospitalShopNextRequestID,
        RoundID = PC.HospitalShopState.RoundID, Kind = Kind }
    return PC.HospitalShopNextRequestID
end

function WBP_HospitalShop:RefreshPurchaseState()
    for _, Card in ipairs(self.Cards or {}) do
        local State = self:GetPurchaseState(Card.CommodityData)
        Card:SetSoldOut(State.bSoldOut, State.RemainingPurchases)
        Card:SetLockState(State)
    end
    self.ShopDetailView:RefreshPurchaseState(self:GetPurchaseState(self.SelectedCommodityData))
end

function WBP_HospitalShop:OnBuyClicked()
    local Data = self.SelectedCommodityData
    local PC = self.ShopPlayerController
    local State = self:GetPurchaseState(Data)
    if not Data or not PC or not State.bReady or not State.bConfigValid or State.bPending
        or State.bSoldOut or (not State.InfiniteFunds and (State.Funds == nil or State.Funds < Data.Price)) then return end
    local Snapshot = PC.HospitalShopState
    local Random = Snapshot.RandomState or {}
    local RequestID = self:BeginShopRequest("Buy")
    if RequestID then
        UnrealNetwork.CallUnrealRPC(PC, PC, "RPC_Server_BuyCommodity", Data.CommodityID, RequestID,
            Snapshot.RoundID, Random.Day, Random.OfferVersion)
        self:RefreshPurchaseState()
    end
end

function WBP_HospitalShop:OnClose()
    if self.ShopStateTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ShopStateTimer)
        self.ShopStateTimer = nil
    end
end

function WBP_HospitalShop:Destruct()
    self:OnClose()
end

function WBP_HospitalShop:ResetView()
    self:RenderPage(1)
end

function WBP_HospitalShop:OnPreviousClicked()
    if (self.CurrentPage or 0) <= 1 then return end
    self:RenderPage(self.CurrentPage - 1)
end

function WBP_HospitalShop:OnNextClicked()
    if (self.CurrentPage or 0) >= (self.PageCount or 0) then return end
    self:RenderPage(self.CurrentPage + 1)
end

function WBP_HospitalShop:RenderPage(RequestedPage)
    local Goods = HospitalShopData.FilterCatalog(self.Catalog, 0)
    local PageGoods, Page, PageCount = HospitalShopData.GetPage(Goods, RequestedPage, 6)
    self.CurrentGoods = Goods
    self.PageGoods = PageGoods
    self.CurrentPage = Page
    self.PageCount = PageCount
    self.SelectedCommodityData = nil
    -- 以蓝图中的商品区高度分配两行，避免调整布局时还要同步改卡片高度。
    local RowGap = 8
    local Grid = assert(self:GetWidgetFromName("CP_ProductGrid"), "missing shop product grid")
    local CardHeight = (Grid.Slot:GetSize().Y - RowGap) / 2
    for Index, Card in ipairs(self.Cards or {}) do
        local Data = PageGoods[Index] or nil
        Card.Slot:SetPosition({ X = ((Index - 1) % 3) * 350, Y = Index <= 3 and 0 or CardHeight + RowGap })
        Card.Slot:SetSize({ X = 340, Y = CardHeight })
        Card:InitUI(Data, self, self:GetPurchaseState(Data))
        Card:SetCardHeight(CardHeight)
        Card:SetVisibility(Data and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Hidden)
    end
    self.Btn_Previous:SetIsEnabled(Page > 1)
    self.Btn_Next:SetIsEnabled(Page > 0 and Page < PageCount)
    self:GetWidgetFromName("Text_Page"):SetText(tostring(Page) .. " / " .. tostring(PageCount))
    local Count = #Goods
    local Footer = Count > 0 and ("共 " .. tostring(Count) .. " 件 · 每页 6 件") or "暂无商品"
    self:GetWidgetFromName("Text_Footer"):SetText(Footer)
    local First
    for Index, Data in ipairs(PageGoods) do if Data and not First then First = Index end end
    if First then self:OnCommoditySelected(PageGoods[First], self.Cards[First])
    else self.ShopDetailView:InitUI(nil, self:GetPurchaseState(nil), self) end
    ugcprint(string.format("[HospitalShop] shop=Permanent page=%d/%d total=%d visible=%d",
        Page, PageCount, Count, #PageGoods))
end

function WBP_HospitalShop:OnCommoditySelected(Data, SelectedCard)
    self.SelectedCommodityData = Data
    for _, Card in ipairs(self.Cards or {}) do
        Card:SetSelected(Card == SelectedCard)
    end
    self.ShopDetailView:InitUI(Data, self:GetPurchaseState(Data), self)
    ugcprint("[HospitalShop] selected=" .. tostring(Data.CommodityID))
end

function WBP_HospitalShop:OnLockClicked(Data)
    if not Data then return end
    local State = self:GetPurchaseState(Data)
    if not State.bCanLock then return end
    local PC = self.ShopPlayerController
    local Snapshot = PC.HospitalShopState
    local Random = Snapshot.RandomState
    local RequestID = self:BeginShopRequest("Lock")
    if RequestID then
        UnrealNetwork.CallUnrealRPC(PC, PC, "RPC_Server_LockHospitalShop", Data.CommodityID, RequestID,
            Snapshot.RoundID, Random.Day, Random.OfferVersion)
        self:RefreshPurchaseState()
    end
end

return WBP_HospitalShop
