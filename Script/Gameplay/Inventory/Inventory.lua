local Inventory = {}
local Pack = UGCBackpackSystemV2

function Inventory.GetComponent(player)
    local component = Pack.GetBackpackComponentV2(player)
    if component and KismetSystemLibrary.IsValid(component) then return component end
end

function Inventory.Count(player, itemId)
    return Pack.GetItemCountV2(player, itemId) or 0
end

-- 奖励和发货保留未填入的数量，禁止组件把未发物品自动丢到地上。
function Inventory.Grant(player, itemId, count)
    local component = Inventory.GetComponent(player)
    if not component then return 0 end
    return component:AddYXItemByItemID(itemId, count, true)
end

function Inventory.Snapshot(player, itemId)
    local amounts = {}
    for _, define in ipairs(Pack.GetItemDefineIDsByIDV2(player, itemId)) do
        local count = Pack.GetItemCountByDefineIDV2(player, define)
        if count > 0 then amounts[define.InstanceID] = count end
    end
    return amounts
end

function Inventory.RemoveOne(player, itemId)
    for _, define in ipairs(Pack.GetItemDefineIDsByIDV2(player, itemId)) do
        if Pack.GetItemCountByDefineIDV2(player, define) > 0 then
            return Pack.RemoveItemByDefineIDV2(player, define, 1) == 1
        end
    end
    return false
end

-- 引擎的 DefineID 是临时视图。回滚时用实例编号重新定位，再即时调用。
function Inventory.RemoveInstance(player, itemId, instanceId, count)
    for _, define in ipairs(Pack.GetItemDefineIDsByIDV2(player, itemId)) do
        if define.InstanceID == instanceId then
            return Pack.RemoveItemByDefineIDV2(player, define, count) == count
        end
    end
    return false
end

return Inventory
