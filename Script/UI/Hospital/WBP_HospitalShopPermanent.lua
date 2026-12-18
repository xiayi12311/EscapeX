---@class WBP_HospitalShopPermanent_C:UUserWidget
---@field Btn_Next UButton
---@field Btn_Previous UButton
---@field ShopDetail WBP_CommodityIntro_C
---@field ShopItem_1 WBP_HospitalShopItem_C
---@field ShopItem_2 WBP_HospitalShopItem_C
---@field ShopItem_3 WBP_HospitalShopItem_C
---@field ShopItem_4 WBP_HospitalShopItem_C
---@field ShopItem_5 WBP_HospitalShopItem_C
---@field ShopItem_6 WBP_HospitalShopItem_C
---@field Text_Footer UTextBlock
---@field Text_Page UTextBlock
---@field CommodityItemClass UClass
--Edit Below--
-- 页面拥有各自控件和实例状态，共用已验证的商品交互逻辑。
local SharedPage = UGCGameSystem.UGCRequire("Script.UI.Hospital.HospitalShopPage")
local Page = {}
for Key, Value in pairs(SharedPage) do Page[Key] = Value end


return Page
