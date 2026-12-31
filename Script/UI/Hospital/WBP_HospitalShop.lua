---@class WBP_HospitalShop_C:UUserWidget
---@field Btn_Exit UButton
---@field Image_0 UImage
---@field Img_Backdrop UImage
---@field Img_Body UImage
---@field Img_Frame UImage
---@field Img_Header UImage
---@field Img_Logo UImage
---@field Img_Wallet UImage
---@field SZ_Device USafeZone
---@field Text_Funds UTextBlock
---@field CommodityItemClass UClass
--Edit Below--
---@class WBP_HospitalShop_C:UUserWidget
local Shop = {}
local Page = UGCGameSystem.UGCRequire("Script.UI.Hospital.HospitalShopPage")
local Sfx = UGCGameSystem.UGCRequire("Script.Gameplay.SFX.SfxService")

function Shop:Construct()
    if not self.bButtonsBound then
        self.Btn_Exit.OnPressed:Add(self.OnBtnExitClicked, self)
        local ExitSlot = WidgetLayoutLibrary.SlotAsCanvasSlot(self.Btn_Exit)
        if ExitSlot then ExitSlot:SetZOrder(20) end
        self.bButtonsBound = true
    end
    -- Cross-project merges can strip nested UserWidgets from the parent canvas.
    self.PermanentPage = self.PermanentPage or self:GetWidgetFromName("PermanentPage")
        or Page.AttachWidget(self, "CP_Shop", "WBP_HospitalShopPermanent", 28, 198, 1544, 690)
    self.PermanentPage:InitPage()
    self.PermanentPage:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
    self.ActivePage = self.PermanentPage
end

function Shop:OnOpen()
    self:OnClose()
    self.bOpened = true
    self:OnFundsChanged(nil)
    self.ActivePage = self.PermanentPage
    self.PermanentPage:OnOpen()
end

function Shop:OnFundsChanged(Funds)
    self:GetWidgetFromName("Text_Funds"):SetText(Funds ~= nil and ("金币 " .. tostring(Funds)) or "金币 --")
end

function Shop:OnBtnExitClicked()
    Sfx.PlayLocal(UGCGameSystem.GetLocalPlayerController(), "S_Tap")
    UGCGameSystem.UGCRequire("Script.Gameplay.ZombieDefense.DefenseShopPresentation").Close()
end

function Shop:OnClose()
    local OpenPage = self.bOpened and self.ActivePage
    self.bOpened = false
    if OpenPage then OpenPage:OnClose() end
end

function Shop:Destruct() self:OnClose() end
return Shop
