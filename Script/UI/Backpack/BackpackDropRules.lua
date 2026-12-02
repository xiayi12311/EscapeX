-- 背包相关拖拽的公共部分：落位规则、引擎拖拽组件封装、丢到场景
-- 面板（WBP_BackPackPanel）和道具栏格子（WBP_HospitalPropBarItem）共用
-- 2026-11-10：坐标换算/自建拖影已删除——起拖与落点改由引擎拖拽组件判定（手机触摸同样适用）
local Drop = {}


---按物品 ID 从背包里补齐 DefineID（道具栏来源的拖拽数据不带 DefineID）
---@param PlayerController UObject
---@param InData table
---@return table|nil {Type, TypeSpecificID, InstanceID}
function Drop.ResolveDefine(PlayerController, InData)
    if InData == nil then
        return nil
    end
    if InData.DefineID ~= nil then
        return InData.DefineID
    end
    if InData.ItemID == nil then
        return nil
    end
    for _, DefineID in ipairs(UGCBackpackSystemV2.GetAllItemDefineIDsV2(PlayerController) or {}) do
        if DefineID.TypeSpecificID == InData.ItemID then
            return {
                Type = DefineID.Type,
                TypeSpecificID = DefineID.TypeSpecificID,
                InstanceID = DefineID.InstanceID,
            }
        end
    end
    return nil
end

---引擎是否允许丢弃这个物品实例
---UI 以引擎为准：默认取物编「是否可丢弃」，背包组件覆写了 CanDropItemV2 时以覆写结果为准
---接口异常时按不可丢处理（宁可不丢，也不发一个必然被拒的请求）
---@param PlayerController UObject|nil
---@param Define table|nil {Type, TypeSpecificID, InstanceID}
---@return boolean
function Drop.IsEngineDroppable(PlayerController, Define)
    if PlayerController == nil or Define == nil then
        return false
    end
    local Ok, Droppable = pcall(function()
        return UGCBackpackSystemV2.CanDropItemV2(PlayerController, Define, 1)
    end)
    if not Ok or type(Droppable) ~= "number" then
        return false
    end
    return Droppable > 0
end

---当前拖拽的物品现在能不能丢（引擎口径，拖影禁用态与丢弃请求共用这一个判定）
---@param InData table|nil 拖拽数据
---@return boolean
function Drop.CanEngineDrop(InData)
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return false
    end
    local Define = Drop.ResolveDefine(PlayerController, InData)
    -- 引擎背包里找不到这个实例（例如藏书页的静态数据）→ 引擎没法丢它
    return Drop.IsEngineDroppable(PlayerController, Define)
end

---拖拽数据里的物品配置ID（道具栏的条目可能只带 ItemID，背包格子带 DefineID）
---@param InData table|nil
---@return number|nil
function Drop.GetItemID(InData)
    if InData == nil then
        return nil
    end
    local ItemID = tonumber(InData.ItemID)
    if ItemID ~= nil and ItemID > 0 then
        return ItemID
    end
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return nil
    end
    local Define = Drop.ResolveDefine(PlayerController, InData)
    if Define == nil then
        return nil
    end
    return tonumber(Define.TypeSpecificID)
end

---该拖拽数据能否放进道具栏（按 HospitalConfig.PropBarExcludedTags 判定，默认只排除子弹）
---@param InData table|nil
---@return boolean
function Drop.CanEnterPropBar(InData)
    if InData == nil then
        return false
    end
    local ItemID = Drop.GetItemID(InData)
    if ItemID == nil then
        return false
    end
    local Ok, Weapons = pcall(UGCGameSystem.UGCRequire, 'Script.utils.HospitalWeaponBar')
    if not Ok or Weapons == nil or Weapons.CanEnterPropBar == nil then
        ugcprint('[BackpackDrop] 拖拽许可判定失败（HospitalWeaponBar 不可用）：' .. tostring(Weapons))
        return false
    end
    local OkCall, bRet = pcall(Weapons.CanEnterPropBar, ItemID)
    if not OkCall then
        ugcprint('[BackpackDrop] CanEnterPropBar 异常：' .. tostring(bRet))
        return false
    end
    return bRet == true
end

---某个物品能否放进道具栏（按 HospitalConfig.PropBarExcludedTags 判定，默认排除子弹）
---@param InItemID number|nil
---@return boolean
function Drop.ItemCanEnterPropBarByID(InItemID)
    if InItemID == nil then
        return false
    end
    local Ok, Weapons = pcall(UGCGameSystem.UGCRequire, 'Script.utils.HospitalWeaponBar')
    if not Ok or Weapons == nil or Weapons.CanEnterPropBar == nil then
        ugcprint('[BackpackDrop] 拖拽许可判定失败（HospitalWeaponBar 不可用）：' .. tostring(Weapons))
        return false
    end
    local OkCall, bRet = pcall(Weapons.CanEnterPropBar, InItemID)
    if not OkCall then
        ugcprint('[BackpackDrop] CanEnterPropBar 异常：' .. tostring(bRet))
        return false
    end
    return bRet == true
end

---某个物品能否放进背包（按 HospitalConfig.BackpackExcludedTags 判定，药品只能待在道具栏）
---@param InItemID number|nil
---@return boolean
function Drop.ItemCanEnterBackpack(InItemID)
    if InItemID == nil then
        return false
    end
    local Ok, Weapons = pcall(UGCGameSystem.UGCRequire, 'Script.utils.HospitalWeaponBar')
    if not Ok or Weapons == nil or Weapons.CanEnterBackpack == nil then
        ugcprint('[BackpackDrop] 拖拽许可判定失败（HospitalWeaponBar 不可用）：' .. tostring(Weapons))
        return false
    end
    local OkCall, bRet = pcall(Weapons.CanEnterBackpack, InItemID)
    if not OkCall then
        ugcprint('[BackpackDrop] CanEnterBackpack 异常：' .. tostring(bRet))
        return false
    end
    return bRet == true
end

---该拖拽数据能否放进背包
---@param InData table|nil
---@return boolean
function Drop.CanEnterBackpack(InData)
    if InData == nil then
        return false
    end
    return Drop.ItemCanEnterBackpack(Drop.GetItemID(InData))
end

---落点格子里已有的物品 ID（空格/拿不到返回 nil）
---@param InCell table|nil
---@return number|nil
function Drop.GetTargetItemID(InCell)
    if InCell == nil then
        return nil
    end
    local Data = InCell.ItemData
    if type(Data) == "table" and tonumber(Data.ItemID) ~= nil then
        return tonumber(Data.ItemID)
    end
    return tonumber(InCell.ItemID)
end

--------------------------------------------------------------------
-- 落位规则（唯一口径，别再在别处另立判据）
--
-- 输入维度（缺一不可）：
--   A 起点容器      'Backpack' | 'Bar'
--   A 起点物品标签  能否进「落点容器」（HospitalConfig.PropBarExcludedTags / BackpackExcludedTags）
--   B 落点容器      'Backpack' | 'Bar' | 'Scene'
--   B 落点是否为空
--   B 落点物品标签  能否进「起点容器」（被顶出去时不能落到非法的地方）
--
-- 规则表：
--   1) 落点类型 None（指针在面板空白处、没有格子）        → Reject
--   2) 落点类型 Scene（拖出面板/道具栏）= 丢弃            → 只看引擎 CanDropItemV2，能丢才 DropToScene
--   3) A、B 同容器（背包↔背包、道具栏↔道具栏）           → 只重排显示顺序，实体不跨界，**不查标签**
--   4) A、B 跨容器                                        → 先过 4.1，再按 4.2 决定动作：
--        4.1 起点物品必须能进 B 容器，否则 Reject
--        4.2 落点非空时要看「B 那件会被推到哪里」——两个方向不对称，因为两者语义不同：
--            道具栏是**槽位**（要登记名单），背包格只是**显示位**（实体都在引擎背包里）
--        背包 → 道具栏：落点那件会被顶回背包 → 它必须有资格进背包，否则 Reject（不能把药品顶出去）
--                      能过就交换：武器 EquipToBar、其它 PutItemToBar
--        道具栏 → 背包：落点那件只有"也能进道具栏的武器"才带得进去 → 只有这种情况交换（SwapBarWithBag）
--                      其它（空格 / 弹药等进不了道具栏的东西）→ 不交换，只把起点收进背包（UnequipToBag）
--
-- 落地动作（Actor 决定调哪个服务端 RPC）：
--   ReorderBackpack / ReorderBar   纯 UI 重排，无网络往返
--   EquipToBar      背包武器 → 道具栏格（RPC_Server_EquipBackpackSlot，带 SwapKey）
--   PutItemToBar    背包非武器 → 道具栏格（RPC_Server_PutItemToPropBarSlot，带 SwapKey）；
--                   放置成功后默认手持落点格（服务端执行：收枪 + 设手持，与点选该格一致）
--   SwapBarWithBag  道具栏 → 背包武器格（RPC_Server_EquipBackpackSlot，Target=落点武器、SwapKey=拖的这件）
--   UnequipToBag    道具栏 → 背包（RPC_Server_UnEquipBackpackSlot）
--                   手持件收进背包的统一规则（服务端执行）：落点格的东西能上手就由
--                   SwapBarWithBag 交换路径接手换进来的武器；落点格没有可手持的东西
--                   （空格、弹药等）时切换空手，不再自动接手道具栏第一格
--   DropToScene     丢弃（RPC_Server_DropBackpackItem）
--   Reject          拒绝，附原因（拖影显示「禁」，松手什么都不做）
-- 拖影是否显示「禁」也来自这里：Action == 'Reject' 即禁，不许另写一套外观判定
--------------------------------------------------------------------

---物品是否“武器”（能装到武器槽）：落位动作要靠它区分装备/放入
---@param InItemID number|nil
---@return boolean
function Drop.IsWeaponItem(InItemID)
    if type(InItemID) ~= "number" or InItemID <= 0 then
        return false
    end
    local Ok, Weapons = pcall(UGCGameSystem.UGCRequire, 'Script.utils.HospitalWeaponBar')
    if not Ok or Weapons == nil or Weapons.GetSlot == nil then
        return false
    end
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return false
    end
    local OkCall, Slot = pcall(Weapons.GetSlot, PlayerController, InItemID)
    return OkCall and Slot ~= nil
end

---落点格子里那件物品的实例键（交换时给服务端用）；空格返回 nil
---@param InTargetCell table|nil
---@return string|nil
function Drop.GetTargetKey(InTargetCell)
    if InTargetCell == nil then
        return nil
    end
    local Data = InTargetCell.ItemData
    local Define = (type(Data) == "table") and Data.DefineID or nil
    if Define == nil then
        return nil
    end
    local Ok, Weapons = pcall(UGCGameSystem.UGCRequire, 'Script.utils.HospitalWeaponBar')
    if not Ok or Weapons == nil or Weapons.Key == nil then
        return nil
    end
    local OkCall, Key = pcall(Weapons.Key, Define)
    return OkCall and Key or nil
end

---格子属于哪个容器
---@param InCell table|nil
---@return string 'BarSlot' | 'BackpackCell' | 'None'
function Drop.GetCellContainer(InCell)
    if InCell == nil then
        return 'None'
    end
    if InCell.bIsInventorySlot == true then
        return 'BarSlot'
    end
    return 'BackpackCell'
end

---落位决策：按上面那张规则表算出「该做什么」，不做任何实际改动
---拖影（禁/可用）、松手拦截、真正落位，三处都只认这一个结果
---@param InData table|nil 拖拽数据
---@param InTargetKind string 'Scene' | 'BarSlot' | 'BackpackCell' | 'None'
---@param InTargetCell table|nil 落点格子
---@return table {Action = string, SwapKey = string|nil, Reason = string|nil}
function Drop.ResolveDropAction(InData, InTargetKind, InTargetCell)
    local function Reject(Reason)
        return { Action = 'Reject', Reason = Reason }
    end

    if InData == nil then
        return Reject('没有拖动数据')
    end
    if InTargetKind == nil or InTargetKind == 'None' then
        return Reject('没有落点')
    end

    -- 2) 场景：能不能丢完全交给引擎，不在客户端另立规则
    if InTargetKind == 'Scene' then
        if Drop.CanEngineDrop(InData) then
            return { Action = 'DropToScene' }
        end
        return Reject('引擎判定该物品不可丢弃')
    end

    local Source = InData.Source
    local SourceItemID = Drop.GetItemID(InData)
    if SourceItemID == nil then
        return Reject('拿不到物品标识')
    end

    local TargetItemID = Drop.GetTargetItemID(InTargetCell)
    local bTargetEmpty = (TargetItemID == nil)
    local TargetKey = Drop.GetTargetKey(InTargetCell)

    -- 3) 同容器：只重排，实体不跨界，不查标签
    if InTargetKind == 'BarSlot' and Source == 'Bar' then
        return { Action = 'ReorderBar' }
    end
    if InTargetKind == 'BackpackCell' and Source == 'Backpack' then
        return { Action = 'ReorderBackpack' }
    end

    -- 4.1) 起点物品必须能进落点容器
    if InTargetKind == 'BarSlot' then
        if not Drop.CanEnterPropBar(InData) then
            return Reject('该物品不能进道具栏')
        end
    elseif InTargetKind == 'BackpackCell' then
        if not Drop.CanEnterBackpack(InData) then
            return Reject('该物品只能待在道具栏')
        end
    else
        return Reject('未知落点类型 ' .. tostring(InTargetKind))
    end

    -- 4.2) 背包 → 道具栏：落点那件会被顶回背包，它必须有资格进背包。
    --      反方向不在这里拦：背包格只是显示位，落点那件（如弹药）带不进道具栏时不交换即可，
    --      不该把「把武器收回背包」这件事一并否掉
    if not bTargetEmpty and InTargetKind == 'BarSlot' then
        if not Drop.ItemCanEnterBackpack(TargetItemID) then
            return Reject('落点物品只能待在道具栏，不能被顶掉')
        end
    end

    -- 动作：背包 → 道具栏
    if InTargetKind == 'BarSlot' then
        if Drop.IsWeaponItem(SourceItemID) then
            return { Action = 'EquipToBar', SwapKey = TargetKey }
        end
        return { Action = 'PutItemToBar', SwapKey = TargetKey }
    end

    -- 动作：道具栏 → 背包
    -- 落点那件要能被带进道具栏才谈得上交换；否则（空格/弹药/只进背包的东西）只把起点收进背包
    if not bTargetEmpty
        and Drop.IsWeaponItem(TargetItemID)
        and Drop.ItemCanEnterPropBarByID(TargetItemID) then
        return { Action = 'SwapBarWithBag', SwapKey = nil }
    end
    return { Action = 'UnequipToBag' }
end

---当前拖拽数据能否落到指定类型的落点（= 决策结果不是 Reject）
---@param InData table|nil 拖拽数据
---@param InTargetKind string 'Scene' | 'BarSlot' | 'BackpackCell' | 'None'
---@param InTargetCell table|nil 落点格子
---@return boolean
function Drop.CanDropTo(InData, InTargetKind, InTargetCell)
    return Drop.ResolveDropAction(InData, InTargetKind, InTargetCell).Action ~= 'Reject'
end

return Drop
