-- 本文件遵循 EscapeX 项目的授权约定。
-- 管理玩家死亡时关闭死亡盒子及跨死亡/复活的全物品快照继承（含背包格、道具栏槽位、弹药与弹匣数据）。
-- 实测和平精英引擎 C++ 死亡处理会在 Lua UGC_PlayerKilledEvent 触发前清空未装备背包物品与弹药，
-- 因此本模块在玩家存活期间持续维护轻量权威快照，死亡时冻结快照，复活后再补齐缺失物品与槽位。
local Keeper = {}
local Weapons = UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')

-- 存活快照采样间隔（秒）与复活后等待新 Pawn/背包初始化的重试参数。
local SNAPSHOT_POLL_SECONDS = 0.4
local RESTORE_RETRY_INTERVAL = 0.2
-- 专服实测收枪时原生武器的创建确认可能超过 1.6 秒，余量用于同步弹匣和恢复手持。
local RESTORE_MAX_ATTEMPTS = 20

-- 判断引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 浅拷贝物品自定义数据表，避免原始引擎视图跨帧或死亡后失效。
local function copyTable(src)
    if type(src) ~= 'table' then return nil end
    local out = {}
    for k, v in pairs(src) do
        out[k] = v
    end
    return out
end

-- 对已知有效 Pawn 直接关闭死亡盒生成。禁止将 Controller 传入本函数。
function Keeper.DisableDeadBoxForPawn(pawn)
    if not valid(pawn) then return false end
    local ok, err = pcall(UGCPlayerPawnSystem.SkipSpawnDeadTombBox, pawn, true)
    if not ok then
        ugcprint('[ReviveInventory] WARN: SkipSpawnDeadTombBox failed: ' .. tostring(err))
        return false
    end
    return true
end

-- 对玩家控制器当前或稍后生成的 Pawn 关闭死亡盒生成。
function Keeper.DisableDeadBoxForController(controller)
    if not valid(controller) then return false end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if valid(pawn) then
        return Keeper.DisableDeadBoxForPawn(pawn)
    end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(controller)
    if type(key) == 'number' and key >= 0 then
        UGCTimerUtility.CreateLuaTimer(0.5, function()
            if not valid(controller) then return end
            local latePawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
            if valid(latePawn) then
                Keeper.DisableDeadBoxForPawn(latePawn)
            end
        end, false, 'EscapeX.DisableDeadBox.' .. tostring(key))
    end
    return false
end

-- 采集单个存活玩家当前的完整 V2 背包与装备槽快照。
local function buildSnapshot(controller, pawn)
    if not valid(controller) or not valid(pawn) then return nil end
    local defines = UGCBackpackSystemV2.GetAllItemDefineIDsV2(controller) or {}
    local heldKey = Weapons.GetCurrentKey(pawn)
    local entries = {}
    local heldSlot = nil

    for _, define in ipairs(defines) do
        local itemId = define and tonumber(define.TypeSpecificID) or 0
        if itemId > 0 then
            local count = tonumber(UGCBackpackSystemV2.GetItemCountByDefineIDV2(controller, define)) or 0
            if count > 0 then
                local slotName = ''
                local okSlot, rawSlot = pcall(UGCBackpackSystemV2.GetItemEquippingSlot, controller, define)
                if okSlot and type(rawSlot) == 'string' then slotName = rawSlot end
                local okData, rawData = pcall(UGCItemSystemV2.LoadItemCustomData, define)
                local customData = (okData and type(rawData) == 'table') and copyTable(rawData) or nil
                local weaponKey = Weapons.Key(define)
                if heldKey and heldKey == weaponKey and slotName ~= '' then heldSlot = slotName end
                local equippedGun = Weapons.GetEquippedGun(pawn, slotName, weaponKey)
                if equippedGun then
                    local clip = equippedGun:GetCurrentBulletNumInClip()
                    if type(clip) == 'number' then
                        customData = customData or {}
                        customData.HospMagazine = math.max(0, math.floor(clip))
                    end
                end
                local maxStack = tonumber(UGCItemSystemV2.GetItemMaxNumberOfStacksV2(itemId)) or 1
                entries[#entries + 1] = {
                    ItemID = itemId,
                    Count = count,
                    SlotName = slotName,
                    InstanceKey = weaponKey,
                    CustomData = customData,
                    IsEquippedGun = equippedGun ~= nil,
                    Stackable = maxStack > 1,
                }
            end
        end
    end

    -- 补充记录玩家当前非武器手持道具槽位（来自 PlayerState.HospitalHandSelection）。
    if not heldSlot and valid(controller.PlayerState) then
        local hand = controller.PlayerState.HospitalHandSelection
        if type(hand) == 'table' and type(hand[2]) == 'string' and hand[2] ~= '' then
            heldSlot = hand[2]
        end
    end

    return {
        Entries = entries,
        HeldSlot = heldSlot,
    }
end

-- 定期刷新所有在线存活且血量大于 0 玩家的背包镜像；正在等待复活恢复的玩家不覆盖其快照。
local function pollAliveSnapshots(gm)
    if not valid(gm) or not gm:HasAuthority() then return end
    gm.ReviveLiveSnapshots = gm.ReviveLiveSnapshots or {}
    local pending = gm.RevivePendingRestore or {}
    for _, pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local key = UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(key) == 'number' and key >= 0
                and not pending[key]
                and not UGCPlayerStateSystem.IsExit(key)
                and UGCPlayerStateSystem.IsAlive(key) then
                local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
                if valid(pawn) and UGCGenericCharacterSystem.IsAlive(pawn)
                    and (UGCGenericCharacterSystem.GetHealth(pawn) or 0) > 0 then
                    Keeper.DisableDeadBoxForPawn(pawn)
                    local snap = buildSnapshot(pc, pawn)
                    if snap then
                        gm.ReviveLiveSnapshots[key] = snap
                    end
                end
            end
        end
    end
end

-- 在 GameMode 启动时开启服务端存活背包快照定时采样。
function Keeper.Setup(gm)
    if not valid(gm) or not gm:HasAuthority() then return end
    Keeper.Shutdown(gm)
    gm.ReviveLiveSnapshots = {}
    gm.RevivePendingRestore = {}
    gm.ReviveInventoryTimer = UGCTimerUtility.CreateLuaTimer(SNAPSHOT_POLL_SECONDS, function()
        pollAliveSnapshots(gm)
    end, true, 'EscapeX.ReviveInventory.Poll')
end

-- 立即为单个存活玩家刷新一次快照（供测试或关键发枪节点即时落盘，无需等待下一次轮询）。
function Keeper.RefreshPlayer(gm, key, controller)
    if not valid(gm) or not gm:HasAuthority() or type(key) ~= 'number' or key < 0 then return false end
    local pc = valid(controller) and controller or UGCGameSystem.GetPlayerControllerByPlayerKey(key)
    local pawn = valid(pc) and UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    if not valid(pc) or not valid(pawn) or not UGCPlayerStateSystem.IsAlive(key) then return false end
    if (UGCGenericCharacterSystem.GetHealth(pawn) or 0) <= 0 then return false end
    local snap = buildSnapshot(pc, pawn)
    if not snap then return false end
    gm.ReviveLiveSnapshots = gm.ReviveLiveSnapshots or {}
    gm.ReviveLiveSnapshots[key] = snap
    return true
end

-- 在玩家死亡事件中冻结存活镜像作为待恢复快照；若尚未采样过则退回读取死亡瞬间残留物品。
function Keeper.CaptureOnDeath(gm, key, controller, victimPawn)
    if not valid(gm) or not gm:HasAuthority() or type(key) ~= 'number' or key < 0 then return false end
    if valid(victimPawn) then
        Keeper.DisableDeadBoxForPawn(victimPawn)
    end
    gm.RevivePendingRestore = gm.RevivePendingRestore or {}
    local live = gm.ReviveLiveSnapshots and gm.ReviveLiveSnapshots[key]
    if not live then
        local pc = valid(controller) and controller or UGCGameSystem.GetPlayerControllerByPlayerKey(key)
        if valid(pc) and valid(victimPawn) then
            live = buildSnapshot(pc, victimPawn)
        end
    end
    if not live then return false end
    gm.RevivePendingRestore[key] = live
    ugcprint(string.format('[ReviveInventory] Frozen snapshot on death player=%d entries=%d heldSlot=%s',
        key, #(live.Entries or {}), tostring(live.HeldSlot)))
    return true
end

-- 统计玩家当前背包内各 ItemID 的已有总数量，避免引擎已原生保留的物品被重复发放。
local function countCurrentItems(controller)
    local counts = {}
    for _, define in ipairs(UGCBackpackSystemV2.GetAllItemDefineIDsV2(controller) or {}) do
        local itemId = define and tonumber(define.TypeSpecificID) or 0
        if itemId > 0 then
            local c = tonumber(UGCBackpackSystemV2.GetItemCountByDefineIDV2(controller, define)) or 0
            if c > 0 then
                counts[itemId] = (counts[itemId] or 0) + c
            end
        end
    end
    return counts
end

-- 找出某物品新加入后尚未被占用的实例 DefineID，便于写回自定义数据并装备回原槽位。
local function pickNewDefine(controller, itemId, knownInstances)
    for _, define in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(controller, itemId) or {}) do
        local instId = tonumber(define.InstanceID) or 0
        if not knownInstances[instId] then
            knownInstances[instId] = true
            return define
        end
    end
    return nil
end

-- 执行一次实际的背包物品恢复：按快照对比当前背包余量，仅补齐缺失物品与装备槽位。
local function applySnapshot(controller, snapshot)
    local bp = UGCBackpackSystemV2.GetBackpackComponentV2(controller)
    if not valid(bp) then return false end
    if bp.AlignBackpackCapacity then pcall(function() bp:AlignBackpackCapacity() end) end
    if bp.BindSlotDelegates then pcall(function() bp:BindSlotDelegates() end) end

    local existingCounts = countCurrentItems(controller)
    local knownInstances = {}
    for _, define in ipairs(UGCBackpackSystemV2.GetAllItemDefineIDsV2(controller) or {}) do
        local instId = tonumber(define.InstanceID) or 0
        if instId ~= 0 then knownInstances[instId] = true end
    end

    local remainingExisting = {}
    for id, cnt in pairs(existingCounts) do remainingExisting[id] = cnt end

    -- 优先补装备，再补仓内物品，使恢复后应进入装备槽的实例尽早释放背包格。
    local ordered = {}
    for _, entry in ipairs(snapshot.Entries) do
        if entry.SlotName ~= '' then ordered[#ordered + 1] = entry end
    end
    for _, entry in ipairs(snapshot.Entries) do
        if entry.SlotName == '' then ordered[#ordered + 1] = entry end
    end

    local addedEntries = 0
    local complete = true
    for _, entry in ipairs(ordered) do
        local id = entry.ItemID
        local have = remainingExisting[id] or 0
        if have >= entry.Count then
            remainingExisting[id] = have - entry.Count
        else
            local missing = entry.Count - have
            remainingExisting[id] = 0
            -- AddItemV2 返回（实际数量, 新分堆实例列表）两个值，必须先单独接收数量；
            -- 直接写成 tonumber(AddItemV2(...)) 会把实例列表当作进制参数而抛错，中断整次恢复。
            -- 复用背包发放套装时的标记，由快照负责装槽，避免拾取时的自动装备改动已有槽位。
            local previous = bp.DisplayLoadoutItemID
            bp.DisplayLoadoutItemID = id
            local ok, addedRaw = pcall(UGCBackpackSystemV2.AddItemV2, controller, id, missing)
            bp.DisplayLoadoutItemID = previous
            if not ok then error(addedRaw) end
            local added = tonumber(addedRaw) or 0
            if added < missing then
                complete = false
                ugcprint(string.format('[ReviveInventory] WARN: item=%d added=%d requested=%d', id, added, missing))
            end
            if added > 0 then
                addedEntries = addedEntries + 1
                if not entry.Stackable or entry.SlotName ~= '' then
                    local newDef = pickNewDefine(controller, id, knownInstances)
                    if newDef then
                        if entry.SlotName == '' and entry.CustomData then
                            UGCItemSystemV2.SaveItemCustomData(newDef, entry.CustomData)
                        end
                        if entry.SlotName ~= '' and not Weapons.GetSlotItem(controller, entry.SlotName)
                            and UGCBackpackSystemV2.GetItemEquippingSlot(controller, newDef) == '' then
                            UGCBackpackSystemV2.EquipItemV2(controller, entry.SlotName, newDef)
                        end
                    end
                end
            end
        end
    end

    ugcprint(string.format('[ReviveInventory] Restored quantities addedEntries=%d totalSnapshot=%d complete=%s',
        addedEntries, #snapshot.Entries, tostring(complete)))
    return complete
end

-- 将快照中的装备配回原槽。先保留正确的槽位，避免多把同款武器互相占用实例。
local function restoreSlots(controller, pawn, snapshot)
    local assignment = {}
    local used = {}
    for _, entry in ipairs(snapshot.Entries) do
        if entry.SlotName ~= '' then
            local define = UGCBackpackSystemV2.GetEquippedItemBySlotName(controller, entry.SlotName)
            local key = Weapons.Key(define)
            if key and define.TypeSpecificID == entry.ItemID then
                assignment[entry] = define
                used[key] = true
            end
        end
    end
    local toClear = {}
    for _, entry in ipairs(snapshot.Entries) do
        if entry.SlotName ~= '' and not assignment[entry] then
            local picked
            for _, define in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(controller, entry.ItemID) or {}) do
                local key = Weapons.Key(define)
                if key and not used[key] then
                    picked = picked or define
                    if key == entry.InstanceKey then
                        picked = define
                        break
                    end
                end
            end
            if not picked then return false end
            used[Weapons.Key(picked)] = true
            assignment[entry] = picked
            local priorSlot = UGCBackpackSystemV2.GetItemEquippingSlot(controller, picked)
            if priorSlot ~= '' then toClear[priorSlot] = true end
            if Weapons.GetSlotItem(controller, entry.SlotName) then toClear[entry.SlotName] = true end
        end
    end

    -- 原生槽的临时武器可能带默认余弹。先清零再卸下，避免引擎把这些余弹退到背包。
    for slot in pairs(toClear) do
        local item = Weapons.GetSlotItem(controller, slot)
        local gun, engineSlot = Weapons.GetEquippedGun(pawn, slot, Weapons.Key(item))
        if engineSlot then
            local creation = gun and gun.OwnerClientCreateWeaponData
            if not creation or Weapons.Key(creation.ID) then return false end
            UGCGunSystem.SetCurrentBulletNumInClip(gun, 0)
        end
        if not UGCBackpackSystemV2.UnEquipItemV2(controller, slot) then return false end
    end
    for _, entry in ipairs(snapshot.Entries) do
        local define = assignment[entry]
        if define then
            if UGCBackpackSystemV2.GetItemEquippingSlot(controller, define) ~= entry.SlotName
                and not UGCBackpackSystemV2.EquipItemV2(controller, entry.SlotName, define) then
                return false
            end
            if entry.CustomData then
                local data = copyTable(entry.CustomData)
                -- 已装原生槽的弹匣由复活流程写入，实例凭据仍用于原本存放在道具栏的枪。
                if entry.IsEquippedGun then data.HospMagazine = nil end
                if next(data) then UGCItemSystemV2.SaveItemCustomData(define, data) end
            end
        end
    end
    return true
end

-- 查找快照指定槽位中的武器，避免换枪或装备尚未完成时写到旧实例。
local function findSnapshotGun(controller, pawn, entry)
    local define = Weapons.GetSlotItem(controller, entry.SlotName)
    local key = define and define.TypeSpecificID == entry.ItemID and Weapons.Key(define)
    return Weapons.GetEquippedGun(pawn, entry.SlotName, key)
end

-- 在客户端收到创建数据之前同步余弹，避免引擎暂时把复活后的空枪判为需要自动换弹。
local function primeCreatingClips(controller, pawn, snapshot)
    for _, entry in ipairs(snapshot.Entries) do
        local clip = entry.IsEquippedGun and entry.CustomData and entry.CustomData.HospMagazine
        if type(clip) == 'number' then
            local gun = findSnapshotGun(controller, pawn, entry)
            local creation = gun and gun.OwnerClientCreateWeaponData
            if creation and Weapons.Key(creation.ID) == Weapons.Key(gun:GetItemDefineID()) then
                -- 首次复制同时使用武器实体的弹量和拥有者的创建载荷，两个值必须一致。
                creation.ClientResetBulletNum = clip
                if gun:GetCurrentBulletNumInClip() ~= clip then
                    UGCGunSystem.SetCurrentBulletNumInClip(gun, clip)
                    gun:ForceNetUpdate()
                end
            end
        end
    end
end

-- 等全部原生枪械实例完成创建后核对弹匣，再还原手持选择。重复检查期间不再次发放物品。
local function restoreEquippedClips(controller, pawn, snapshot)
    local guns = {}
    local heldEngineSlot
    local heldGun = false
    for _, entry in ipairs(snapshot.Entries) do
        if entry.IsEquippedGun then
            local clip = entry.CustomData and entry.CustomData.HospMagazine
            local wasHeld = entry.SlotName == snapshot.HeldSlot
            if clip ~= nil or wasHeld then
                local gun, engineSlot = findSnapshotGun(controller, pawn, entry)
                if not gun then return false end
                local creation = gun.OwnerClientCreateWeaponData
                if not creation or Weapons.Key(creation.ID) then return false end
                if clip ~= nil then guns[#guns + 1] = {Weapon = gun, Rounds = clip} end
                if wasHeld then
                    heldGun = true
                    if Weapons.GetCurrentKey(pawn) ~= Weapons.Key(gun:GetItemDefineID()) then heldEngineSlot = engineSlot end
                end
            end
        end
    end
    -- 复活时枪还未射击。强制停火会使客户端带着旧弹匣回报，反而覆盖刚恢复的余弹。
    local clipChanged = false
    for _, gun in ipairs(guns) do
        if gun.Weapon:GetCurrentBulletNumInClip() ~= gun.Rounds then
            gun.Weapon:SetCurrentBulletNumInClipOnServerNew(gun.Rounds, true, false, true)
            gun.Weapon:ForceNetUpdate()
            clipChanged = true
        end
    end
    if heldEngineSlot then
        -- 留一轮给客户端同步新弹匣，避免亮出空枪时触发引擎自动换弹。
        if clipChanged then return false end
        UGCWeaponManagerSystem.SwitchWeaponBySlot(pawn, heldEngineSlot, false)
    elseif snapshot.HeldSlot and not heldGun then
        local backpack = UGCBackpackSystemV2.GetBackpackComponentV2(controller)
        backpack:EquipToHand(snapshot.HeldSlot)
    end
    return true
end

-- 在玩家复活事件中自动继承死亡前冻结的全部物品，并对新生成的 Pawn 再次关闭死亡盒子。
function Keeper.RestoreOnRespawn(gm, key, controller)
    if not valid(gm) or not gm:HasAuthority() or type(key) ~= 'number' or key < 0 then return false end
    local pc = valid(controller) and controller or UGCGameSystem.GetPlayerControllerByPlayerKey(key)
    if not valid(pc) then return false end
    Keeper.DisableDeadBoxForController(pc)

    local pending = gm.RevivePendingRestore
    local snapshot = pending and pending[key]
    if not snapshot then return false end
    local respawnedPawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    if valid(respawnedPawn) then
        -- 原生复活可能自动亮出保留的主武器。暂时收枪，避免空弹匣先触发换弹。
        Weapons.Holster(respawnedPawn, true)
        primeCreatingClips(pc, respawnedPawn, snapshot)
    end

    local attempts = 0
    local itemsRestored = false
    local slotsRestored = false
    local function tryRestore()
        if not valid(gm) or gm.RevivePendingRestore ~= pending or pending[key] ~= snapshot then return end
        if not valid(pc) then
            pending[key] = nil
            return
        end
        attempts = attempts + 1
        local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
        if valid(pawn) then
            Keeper.DisableDeadBoxForPawn(pawn)
            if not itemsRestored then itemsRestored = applySnapshot(pc, snapshot) end
            if itemsRestored and not slotsRestored then
                slotsRestored = restoreSlots(pc, pawn, snapshot)
                if slotsRestored then Weapons.Holster(pawn, true) end
            end
            if slotsRestored then primeCreatingClips(pc, pawn, snapshot) end
            if slotsRestored and restoreEquippedClips(pc, pawn, snapshot) then
                pending[key] = nil
                Keeper.RefreshPlayer(gm, key, pc)
                return
            end
        end
        if attempts < RESTORE_MAX_ATTEMPTS then
            UGCTimerUtility.CreateLuaTimer(RESTORE_RETRY_INTERVAL, tryRestore, false,
                'EscapeX.ReviveInventory.Restore.' .. tostring(key))
        else
            if gm.RevivePendingRestore then gm.RevivePendingRestore[key] = nil end
            ugcprint('[ReviveInventory] ERROR: restore timed out for player=' .. tostring(key))
        end
    end
    -- 延后 0.2s 执行，待引擎完成复活默认初始化后再核对补齐，防止被默认重置覆盖。
    UGCTimerUtility.CreateLuaTimer(RESTORE_RETRY_INTERVAL, tryRestore, false,
        'EscapeX.ReviveInventory.Restore.' .. tostring(key))
    return true
end

-- 玩家离局时清理缓存快照，避免残留旧数据。
function Keeper.ClearPlayer(gm, key)
    if not valid(gm) or key == nil then return end
    if gm.ReviveLiveSnapshots then gm.ReviveLiveSnapshots[key] = nil end
    if gm.RevivePendingRestore then gm.RevivePendingRestore[key] = nil end
end

-- 对局结束时停止定时采样并清理全部缓存快照。
function Keeper.Shutdown(gm)
    if not valid(gm) then return end
    if gm.ReviveInventoryTimer then
        UGCTimerUtility.RemoveLuaTimer(gm.ReviveInventoryTimer)
        gm.ReviveInventoryTimer = nil
    end
    gm.ReviveLiveSnapshots = nil
    gm.RevivePendingRestore = nil
end

return Keeper
