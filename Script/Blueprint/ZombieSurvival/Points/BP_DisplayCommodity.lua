---@class BP_DisplayCommodity_C:AActor
-- 许可沿用所属项目。展示点持有模型和局内库存，商品定义只在商品表中维护。
local BP_DisplayCommodity = {RemainingSales = -2}

-- 初始化查询形状和服务端库存。-2 表示客户端还未收到库存快照。
function BP_DisplayCommodity:ReceiveBeginPlay()
    BP_DisplayCommodity.SuperClass.ReceiveBeginPlay(self)
    self.DisplayMesh1:SetCollisionEnabled(0)
    self.DisplayMesh2:SetCollisionEnabled(0)
    self.DisplayMesh3:SetCollisionEnabled(0)
    local area = self.InteractionPoint
    area:SetCollisionObjectType(1)
    area:SetCollisionResponseToAllChannels(0)
    area:SetCollisionResponseToChannel(3, 2)
    area:SetCollisionEnabled(1)
    if self:HasAuthority() then
        if self.CommodityID <= 0 or self.SaleCount < -1 or self.InteractionRange <= 0 then
            ugcprint('[DisplayCommodity] invalid placement: '..KismetSystemLibrary.GetObjectName(self))
            return
        end
        self.RemainingSales = self.SaleCount
        if self.RemainingSales == 0 then self:K2_DestroyActor() end
    end
end

-- 仅同步服务端售卖余量。蓝图默认值和实例参数跟随关卡加载。
function BP_DisplayCommodity:GetReplicatedProperties()
    return "RemainingSales"
end

return BP_DisplayCommodity
