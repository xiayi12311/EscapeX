--- 丢弃后的「自动拾取冷却」——纯数据层
---
--- 需求：
---   丢出一个物品后，30s 内不再自动拾取「相同 ItemID」的物品；
---   如果 30s 内自己又获得了该 ItemID 的物品，提前解除限制。
---
--- 分工（重要）：
---   真正拦自动拾取的不是本模块，而是 `UGCGameState:OnAutoPickupItem`——
---   引擎在决定要不要自动捡某个物品时会回调这个客户端委托，返回
---   `{bAutoPick=false, bOverride=true}` 即可拒绝。
---   本模块只负责维护「哪些 ItemID 还在冷却中」，供那个委托查询。
---
--- 实现要点：
---   1. 到期用一次性 LuaTimer 解除，不做定时轮询（值只有「到期」这一个确定事件）；
---   2. 提前解除由背包组件的 `ItemAddDelegateV2` 触发（见 UGCGameState）；
---   3. 冷却只做在客户端：自动拾取是客户端行为，委托也只在客户端生效。
---
--- 用法：
---   local Guard = UGCGameSystem.UGCRequire('Script.utils.AutoPickGuard')
---   Guard.Block(ItemID)             -- 默认 30s
---   Guard.Block(ItemID, 60)         -- 自定义时长
---   Guard.IsBlocked(ItemID)         -- 供 OnAutoPickupItem 查询
---   Guard.Release(ItemID)           -- 提前解除

local Guard = {}

---默认冷却时长（秒）
local DEFAULT_DURATION = 30

---ItemID -> { Seq = 序号 }（Seq 用来识别同一条限制的到期定时器）
local Blocks = {}
---自增序号：同一 ItemID 反复 Block 时用来识别「哪一次」的到期定时器
local Seq = 0

local function Log(Fmt, ...)
    local Ok, Text = pcall(string.format, Fmt, ...)
    ugcprint("[AutoPickGuard] " .. (Ok and Text or tostring(Fmt)))
end

---开始禁止自动拾取某个 ItemID
---@param ItemID number
---@param Duration number|nil 冷却秒数，默认 30
function Guard.Block(ItemID, Duration)
    if ItemID == nil then
        return
    end

    local Seconds = tonumber(Duration) or DEFAULT_DURATION
    if Seconds <= 0 then
        return
    end

    Seq = Seq + 1
    local MySeq = Seq
    Blocks[ItemID] = { Seq = MySeq }

    -- 到期解除：一次性定时器，只在真正到期时触发
    UGCTimerUtility.CreateLuaTimer(Seconds, function()
        local Entry = Blocks[ItemID]
        -- 期间被重新 Block 过，说明这是上一轮的定时器，忽略
        if Entry == nil or Entry.Seq ~= MySeq then
            return
        end
        Blocks[ItemID] = nil
        Log(string.format("ItemID=%s 冷却到期，恢复自动拾取", tostring(ItemID)))
    end, false, "AutoPickGuard_" .. tostring(ItemID) .. "_" .. tostring(MySeq))

    Log(string.format("ItemID=%s 禁止自动拾取 %ss", tostring(ItemID), tostring(Seconds)))
end

---某个 ItemID 当前是否处于禁捡状态
---@param ItemID number|nil
---@return boolean
function Guard.IsBlocked(ItemID)
    return ItemID ~= nil and Blocks[ItemID] ~= nil
end

---提前解除某个 ItemID 的限制
---@param ItemID number|nil
function Guard.Release(ItemID)
    if ItemID == nil or Blocks[ItemID] == nil then
        return
    end
    Blocks[ItemID] = nil
    Log(string.format("ItemID=%s 已获得，提前解除禁捡", tostring(ItemID)))
end

return Guard
