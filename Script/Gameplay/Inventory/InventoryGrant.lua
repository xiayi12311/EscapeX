local Grant = {}
local Weapons = UGCGameSystem.UGCRequire("Script.utils.HospitalWeaponBar")

---背包里是否已有这个物品的未满堆叠（能并进去就不会占新格子）
---背包满时子弹这类靠合并堆叠仍可以进，不能一律拦掉
---@param PlayerController PlayerController @玩家控制器
---@param InItemID number @物品配置ID
---@return boolean
function Grant:HasStackRoom(PlayerController, InItemID)
    if PlayerController == nil then
        return false
    end
    local MaxPerStack = tonumber(UGCItemSystemV2.GetItemMaxNumberOfStacksV2(InItemID)) or 1
    for _, DefineID in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(PlayerController, InItemID) or {}) do
        local Count = tonumber(UGCBackpackSystemV2.GetItemCountByDefineIDV2(PlayerController, DefineID)) or 0
        if Count > 0 and Count < MaxPerStack then
            return true
        end
    end
    return false
end

---项目背包区是否已满
---引擎容量已经对齐成「项目背包格数」，且 GetCellItemCount 只统计背包格
---（道具栏槽位里的物品不占格子，实测：3 件进槽 cells=0、槽满 4 件后加 12 件 cells=11），
---所以这里直接用格子数与 MaxBackpackCount 比，不要再减非空槽数
---@param PlayerController PlayerController @玩家控制器
---@param PlayerState UGCPlayerState @玩家状态
---@return boolean
function Grant:IsBackpackAreaFull(PlayerController, PlayerState)
    if PlayerController == nil or PlayerState == nil then
        return false
    end
    local MaxBag = tonumber(PlayerState.MaxBackpackCount) or 0
    if MaxBag <= 0 then
        return false
    end
    local Used = tonumber(UGCBackpackSystemV2.GetCellItemCount(PlayerController)) or 0
    return Used >= MaxBag
end

---根据ItemID和数量向背包添加物品（统一入口：道具栏优先，满了进背包，背包也满则失败）
---@param InItemID number @物品配置ID
---@param InCount number @数量
---@return number @实际添加成功的数量（0 = 失败）
---@return FItemDefineID[]|nil @本次新建分堆的实例列表（引擎临时视图，须当场读取，不要跨帧保存）
---@param bShopDelivery boolean|nil @商店对本次发放负责校验落位和回滚
function Grant:AddYXItemByItemID(InItemID, InCount, bShopDelivery)
    if not UGCGameSystem.IsServer() then
        return 0
    end
    InCount = tonumber(InCount) or 1
    if type(InItemID) ~= "number" or InItemID <= 0 or InCount <= 0 then
        return 0
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return 0
    end
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    -- 预装件严格按实际背包空格判断，避免使用快捷栏的剩余额度。
    if self.DisplayLoadoutItemID == InItemID and self:IsBackpackAreaFull(PlayerController, PlayerState) then
        return 0
    end
    -- 只进道具栏的物品（InventoryConfig.BackpackExcludedTags）：道具栏装不下就提示并拒绝获得，不往背包塞
    if self:RejectIfBarCannotFit(PlayerController, PlayerState, InItemID, InCount) then
        return 0
    end
    -- 新堆容量按空槽数乘每堆上限。已有未满堆叠时交给引擎合并，再按实际落位处理。
    -- 业务上限仍是「8+4」，与引擎容量（8+4=12，含中转格）无关：GM 一次发 16 把时
    -- 这里只会把 12 把交给引擎，剩下 4 把直接走 DropOverflowToGround，第 13 把不会被提交。
    -- 直调 AddItemV2 的旁路不看这个上限，由 OnAddItemV2 的 TrimBackpackOverflow 兜底。
    local Accept = InCount
    -- 原生货币类物品不占背包格，不能按普通物品的剩余格数截断发放数量。
    local UsesBackpackCells = not UGCBackpackSystemV2.IsCurrency(PlayerController, InItemID)
    if UsesBackpackCells and not self:HasStackRoom(PlayerController, InItemID) then
        Accept = self:GetAcceptableCount(PlayerController, PlayerState, InItemID)
    end
    local ToAdd = math.min(InCount, math.max(0, Accept))
    -- 诊断：背包格已满、却靠道具栏空槽放出了额度时记一笔。
    -- 这两个分量（已用格 / 非空槽）在物品刚进槽或刚进背包时可能读到旧值，
    -- 会算出虚假额度，让不可堆叠物品一路把背包顶到引擎上限（2026-11-16 咖啡实测 12 件）。
    if UsesBackpackCells and ToAdd > 0 and PlayerState ~= nil then
        local BagUsed = tonumber(UGCBackpackSystemV2.GetCellItemCount(PlayerController)) or 0
        local MaxBag = tonumber(PlayerState.MaxBackpackCount) or 0
        if MaxBag > 0 and BagUsed >= MaxBag then
            ugcprint(string.format(
                "[BP_UGCBackpack:AddYXItemByItemID] 背包格已满、靠道具栏额度放行 ItemID=%s 请求=%s 配额=%s 已用格=%s/%s 非空槽=%s/%s",
                tostring(InItemID), tostring(InCount), tostring(Accept), tostring(BagUsed), tostring(MaxBag),
                tostring(Weapons.GetNonEmptySlotCount(PlayerController)), tostring(PlayerState.MaxPropBarCount)))
        end
    end

    -- AddItemV2 返回（数量, 新建分堆实例列表）两个值，必须显式分开接，
    -- 不能写成 tonumber(AddItemV2(...))：那会把实例列表当成 tonumber 的第 2 个参数而报错。
    -- 进道具栏由 OnAddItemV2 回调完成（每个新建实例回调一次，直接带 DefineID）
    local Added, NewInstances = 0, nil
    if ToAdd > 0 then
        if bShopDelivery then
            -- OnAddItemV2 可以在原生添加过程中触发。商店自行校验落位，不注册延迟掉落。
            local Previous = self.ShopDeliveryItemID
            self.ShopDeliveryItemID = InItemID
            local Ok
            Ok, Added, NewInstances = pcall(UGCBackpackSystemV2.AddItemV2, PlayerController, InItemID, ToAdd)
            self.ShopDeliveryItemID = Previous
            if not Ok then error(Added, 0) end
        else
            Added, NewInstances = UGCBackpackSystemV2.AddItemV2(PlayerController, InItemID, ToAdd)
        end
        Added = tonumber(Added) or 0
    end

    -- 装不下的那部分：能丢就丢到地上，不能丢就丢弃（只记日志，不静默刷提示）
    local Rejected = InCount - Added
    if Rejected > 0 and not bShopDelivery then
        local Dropped = self:DropOverflowToGround(PlayerController, InItemID, Rejected)
        ugcprint(string.format("[BP_UGCBackpack:AddYXItemByItemID] 超出容量 ItemID=%s 请求=%s 收下=%s 溢出=%s 落地=%s",
            tostring(InItemID), tostring(InCount), tostring(Added), tostring(Rejected), tostring(Dropped)))
        if Dropped > 0 then
            PlayerController:RPC_Client_PopupTip("背包已满，" .. tostring(Dropped) .. " 个已丢在地上")
        elseif Added <= 0 then
            PlayerController:RPC_Client_PopupTip("背包已满，放不下了")
        end
    end

    if Added <= 0 then
        ugcprint("[BP_UGCBackpack:AddYXItemByItemID] 添加失败（背包已满）ItemID="..tostring(InItemID))
        return 0
    end

    return Added, NewInstances
end

---以物品数量返回新堆容量。每个可用的背包格或道具栏槽可容纳一整堆。
---格子数只含背包格（道具栏槽位不占格），所以背包剩余直接是 MaxBackpackCount - 已用格数
---@param PlayerController PlayerController
---@param PlayerState UGCPlayerState
---@param InItemID number
---@return number
function Grant:GetAcceptableCount(PlayerController, PlayerState, InItemID)
    local MaxBag = tonumber(PlayerState.MaxBackpackCount) or 0
    local MaxBar = tonumber(PlayerState.MaxPropBarCount) or 0
    if MaxBag <= 0 then
        return 0
    end
    local BagUsed = tonumber(UGCBackpackSystemV2.GetCellItemCount(PlayerController)) or 0
    local BagRoom = math.max(0, MaxBag - BagUsed)
    local BarRoom = 0
    if self:IsPropBarEligible(InItemID) then
        local BarCells = Weapons.GetNonEmptySlotCount(PlayerController)
        BarRoom = math.max(0, MaxBar - BarCells)
    end
    local MaxPerStack = math.max(1, tonumber(UGCItemSystemV2.GetItemMaxNumberOfStacksV2(InItemID)) or 1)
    return (BagRoom + BarRoom) * MaxPerStack
end

---把装不下的那部分丢到地上：可丢弃才丢，武器这类不可堆叠的一个一个生成，可堆叠的一堆落地
---@param PlayerController PlayerController
---@param InItemID number
---@param InCount number
---@return number @实际生成的拾取物数量
function Grant:DropOverflowToGround(PlayerController, InItemID, InCount)
    if InCount <= 0 then
        return 0
    end
    if UGCItemSystemV2.ItemCanDropV2(InItemID) ~= true then
        ugcprint("[BP_UGCBackpack:DropOverflowToGround] 物品不可丢弃，直接销毁 ItemID=" .. tostring(InItemID)
            .. " count=" .. tostring(InCount))
        return 0
    end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
    if Pawn == nil or not UE.IsValid(Pawn) then
        return 0
    end
    local OkLoc, Location = pcall(function() return Pawn:K2_GetActorLocation() end)
    if not OkLoc or Location == nil then
        return 0
    end

    -- 落地高度：优先用 VectorHelper.GetGroundHeight。该函数已扩到 WorldStatic + WorldDynamic，
    -- 返回玩家脚下那层地板（实测 250.16，胶囊底 252.31）。
    -- 不能用胶囊中心（会悬在腰上、与胶囊重叠导致反复自动拾取）；旧版 GetGroundHeight 只打
    -- WorldStatic，命中下方结构层 200.87，会把拾取物埋进地板约 44 单位（「掉到地下」）。
    local DropZ = nil
    local OkGround, GroundZ = pcall(function()
        return VectorHelper.GetGroundHeight(Location)
    end)
    if OkGround and tonumber(GroundZ) ~= nil and tonumber(GroundZ) > 0 then
        DropZ = tonumber(GroundZ) + 5
    end
    if DropZ == nil then
        -- 射线没命中时退回玩家胶囊底部，至少不会悬在腰上 / 埋进地板
        local Half = 88
        local OkCapsule, Capsule = pcall(function() return Pawn.CapsuleComponent end)
        if OkCapsule and Capsule ~= nil then
            local OkHalf, HalfHeight = pcall(function() return Capsule:GetScaledCapsuleHalfHeight() end)
            if OkHalf and tonumber(HalfHeight) ~= nil and tonumber(HalfHeight) > 0 then
                Half = tonumber(HalfHeight)
            end
        end
        DropZ = Location.Z - Half + 5
    end
    local DropLocation = Location
    local OkVec, FootLoc = pcall(function()
        return UGCMathUtility.MakeVector(Location.X, Location.Y, DropZ)
    end)
    if OkVec and FootLoc ~= nil then
        DropLocation = FootLoc
    end

    -- 服务端直接生成的落地物不会触发自动拾取（2026-11-13 实测：生成在胶囊中心后
    -- 1.5s 内背包数量不变），所以这里不需要额外禁捡，否则反而会挡住玩家捡自己掉出来的东西

    local MaxStack = 1
    local OkStack, StackNum = pcall(function() return UGCItemSystemV2.GetItemMaxNumberOfStacksV2(InItemID) end)
    if OkStack and tonumber(StackNum) ~= nil and tonumber(StackNum) > 1 then
        MaxStack = math.floor(tonumber(StackNum))
    end

    local Dropped = 0
    if MaxStack > 1 then
        -- 可堆叠：按堆叠上限分批落地（子弹一栈 140，一次传更大会被引擎截断）
        local Remain = InCount
        while Remain > 0 do
            local Chunk = math.min(Remain, MaxStack)
            local OkSpawn = pcall(function()
                UGCItemSystemV2.SpawnPickupWrapper(DropLocation, InItemID, Chunk, nil)
            end)
            if not OkSpawn then
                break
            end
            Dropped = Dropped + Chunk
            Remain = Remain - Chunk
        end
    else
        -- 不可堆叠（武器等）：一个实例一个拾取物
        for _ = 1, InCount do
            local OkSpawn = pcall(function()
                UGCItemSystemV2.SpawnPickupWrapper(DropLocation, InItemID, 1, nil)
            end)
            if not OkSpawn then
                break
            end
            Dropped = Dropped + 1
        end
    end
    return Dropped
end

---根据DefineID向背包添加物品（实例级添加，规则同 AddYXItemByItemID）
---@param InDefineID FItemDefineID @物品实例ID（必须是 UGCItemSystemV2.GetItemDefineID 产出的全新实例）
---@param InCount number @数量
---@return number @实际添加成功的数量
function Grant:AddYXItemByDefineID(InDefineID, InCount)
    if not UGCGameSystem.IsServer() then
        return 0
    end
    if InDefineID == nil then
        return 0
    end
    InCount = tonumber(InCount) or 1
    local ItemID = InDefineID.TypeSpecificID
    if type(ItemID) ~= "number" or ItemID <= 0 or InCount <= 0 then
        return 0
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return 0
    end
    local PlayerState = UGCBackpackSystemV2.GetPlayerStateByBackpackComponent(self)
    -- 只进道具栏的物品（InventoryConfig.BackpackExcludedTags）：道具栏装不下就提示并拒绝获得，不往背包塞
    if self:RejectIfBarCannotFit(PlayerController, PlayerState, ItemID, InCount) then
        return 0
    end
    local bEligible = self:IsPropBarEligible(ItemID)
    local bBarHasRoom = bEligible and Weapons.CanFitBar(PlayerController, PlayerState)

    if not bBarHasRoom
        and not self:HasStackRoom(PlayerController, ItemID)
        and self:IsBackpackAreaFull(PlayerController, PlayerState) then
        ugcprint("[BP_UGCBackpack:AddYXItemByDefineID] 背包已满 ItemID="..tostring(ItemID))
        PlayerController:RPC_Client_PopupTip("背包已满，先清理一下吧")
        return 0
    end

    local Added = tonumber(UGCBackpackSystemV2.AddItemByDefineIDV2(PlayerController, InDefineID, InCount)) or 0
    if Added <= 0 then
        ugcprint("[BP_UGCBackpack:AddYXItemByDefineID] 添加失败（背包已满）ItemID="..tostring(ItemID))
        PlayerController:RPC_Client_PopupTip("背包已满，放不下了")
        return 0
    end

    -- 进道具栏由 OnAddItemV2 回调完成，这里不再重复装槽
    return Added
end

return Grant
