-- Start requests only. Wave progression and authoritative team rules remain external.
local World = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWorldPoints')
local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local M = {}
M.Config = {Range = 350, Label = '启动充能装置', StartedLabel = '已启动', ChargingLabel = '装置充能中', PendingLabel = '启动中'}
local serial = 0
local function valid(o) return o ~= nil and KismetSystemLibrary.IsValid(o) end
function M.InRange(point, pawn)
    if not (valid(point) and valid(pawn)) then return false end
    local a, b = point:K2_GetActorLocation(), pawn:K2_GetActorLocation()
    return (a.X-b.X)^2 + (a.Y-b.Y)^2 + (a.Z-b.Z)^2 <= M.Config.Range^2
end
-- Player-facing wording only; the raw code stays in the log for diagnosis. Registry
-- failures stay structured (Code[PointId.Field]) because they name a configuration
-- defect the map author must fix, not a player mistake.
local Message = {
    DRIVER_DISABLED = '当前地图未开启自动波次',
    BOSS_SPAWN_POINT_INVALID = 'Boss 出生点缺失或重复',
    BOSS_SPAWN_POINT_UNAVAILABLE = 'Boss 出生点不可用',
    PLAYGROUND_GATE_INVALID = '操场入口空气墙缺失或重复',
    BOSS_CLASS_UNAVAILABLE = 'Boss 资源加载失败',
    BOSS_SPAWN_FAILED = 'Boss 生成失败',
    INVALID_PLAYER_COUNT = '参战人数不合法',
    PARTICIPANT_NOT_ALIVE = '有队友当前不在存活状态',
    PARTICIPANT_COUNT_CHANGED = '参战人数在启动时发生变化',
    PARTICIPANT_ALREADY_ASSIGNED = '已有其他防守正在进行',
    OUT_OF_RANGE = '离启动点太远',
    ENCOUNTER_ALREADY_STARTED = '本防守已经启动',
    POINT_DISABLED = '启动点已停用',
    UNREGISTERED_START_POINT = '启动点未注册或重复',
    INVALID_START_POINT = '启动点类型不匹配',
    GAMEMODE_UNAVAILABLE = 'GameMode 不可用',
    INVALID_START_REQUEST = '启动请求无效',
    WAVE_TABLE_UNAVAILABLE = '守点数据表读取失败或内容为空',
    WAVE_TABLE_INVALID_INDEX = '表格编号无效',
    WAVE_TABLE_DUPLICATE_INDEX = '表格编号重复',
    WAVE_TABLE_MISSING_INDEX = '表格缺少必填行',
    WAVE_TABLE_INVALID_PREPARATION = '准备阶段的数量、批大小、批次间隔须填 0',
    INVALID_PREPARATION = '开局准备时间无效',
    INVALID_COUNT = '每波刷怪总数须为正整数',
    INVALID_BATCH = '每批数量须为正整数',
    INVALID_INTERVAL = '批次间隔须大于 0',
    INVALID_WAVE_START = '战斗波次的开始时间须递增，首波须填 0',
    INVALID_BOUNTY = '单只赏金须为非负整数',
    INVALID_DIFFICULTY_MULTIPLIER = '人数档的倍率须大于 0',
    INVALID_SCALED_COUNT = '倍率换算后的怪物数量无效',
    INVALID_WAVES = '防守需要 5 波战斗配置',
    REWARD_UNAVAILABLE = '当前没有可领取的喷射器',
    REWARD_BUSY = '正在领取喷射器',
    REWARD_NO_SPACE = '背包空间不足，请腾出空间后再领取',
    REWARD_INVENTORY_UNAVAILABLE = '补给暂时无法领取',
    REWARD_RECEIVED = '已拾取火焰喷射器和燃料',
}
function M.ErrorText(reason)
    if type(reason) ~= 'table' then
        local text = tostring(reason)
        local code, detail = text:match('^([A-Z_]+): (.+)$')
        if code and Message[code] then return Message[code] .. '（' .. detail .. '）' end
        return Message[text] or text
    end
    local parts = {}
    for _, issue in ipairs(reason) do
        parts[#parts+1] = tostring(issue.Code) .. '[' .. tostring(issue.PointId)
            .. '.' .. tostring(issue.Field) .. ']'
    end
    return table.concat(parts, '; ')
end
function M.Request(controller, point)
    if not (valid(controller) and controller:HasAuthority() and valid(point)) then
        return false, 'INVALID_START_REQUEST'
    end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(World.Classes.Start))
    if not class or not UE.IsA(point, class) then return false, 'INVALID_START_POINT' end
    local encounter = Catalog.EncounterFor(point)
    if not encounter then return false, 'DRIVER_DISABLED' end
    local matches, found = 0, false
    for _, actor in pairs(UGCActorComponentUtility.GetAllActorsOfClass(controller, class)) do
        if valid(actor) and actor.Enabled and Catalog.EncounterFor(actor) == encounter then
            matches = matches + 1; if actor == point then found = true end
        end
    end
    if matches ~= 1 or not found then return false, 'UNREGISTERED_START_POINT' end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if not M.InRange(point, pawn) then return false, 'OUT_OF_RANGE' end
    if point.Enabled ~= true then return false, 'POINT_DISABLED' end
    if point.DefenseStarted then return false, 'ENCOUNTER_ALREADY_STARTED' end
    local gm = UGCGameSystem.GetGameMode()
    if not valid(gm) then return false, 'GAMEMODE_UNAVAILABLE' end
    -- Only the unique registered Start Actor may request this encounter.
    if gm.ZombieDefenseService then
        local starts = gm.ZombieDefenseService.Registry:GetPoints(encounter, 'Start')
        if not starts or #starts ~= 1 or starts[1] ~= point then return false, 'UNREGISTERED_START_POINT' end
    end
    local players = UGCGameSystem.GetAllPlayerController(false)
    local count, contains = 0, false
    for _, pc in pairs(players) do
        if valid(pc) then count = count + 1; if pc == controller then contains = true end end
    end
    if not contains or count < 1 or count > 4 then return false, 'INVALID_PLAYER_COUNT' end
    serial = serial + 1
    local Driver = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver')
    local ok, reason = Driver.Start(gm, point,
        encounter .. ':interaction:' .. serial, count)
    if not ok then return false, reason end
    point.DefenseStarted = true
    return true
end
-- 使用装置交互锚点检查玩家是否在近距离内。客户端提示与服务端共用距离配置。
local function rewardInRange(point, pawn)
    if not (valid(pawn) and valid(point.InteractionPoint)) then return false end
    local a, b = point.InteractionPoint:K2_GetComponentLocation(), pawn:K2_GetActorLocation()
    local range = Catalog.FlamethrowerReward.PickupRange
    return (a.X-b.X)^2 + (a.Y-b.Y)^2 + (a.Z-b.Z)^2 <= range^2
end

-- 使用与充能条相同的快照决定是否显示充能提示；满格后由领取名单决定提示。
function M.IsCharging(point)
    local state = point.DefenseHUDState
    return point.DefenseStarted and state and (state.Phase == 'Preparing' or state.Phase == 'Fighting')
        and state.Percent < 1
end

-- 从客户端的装置快照中取得可领取的局次。真实发放时服务端还要复核这些条件。
function M.RewardRunId(point, pawn, key)
    if not valid(point) or not point.Enabled or not rewardInRange(point, pawn) then return nil end
    local state = point.DefenseRewardState
    for _, member in ipairs(state and state.Keys or {}) do
        if member == key then return state.RunId end
    end
end

-- 验证局次、实际启动点、玩家存活和近距离，再消费本局里属于该玩家的领取资格。
function M.RequestReward(controller, point, runId)
    if not (valid(controller) and controller:HasAuthority() and valid(point)) then
        return false, 'INVALID_START_REQUEST'
    end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(World.Classes.Start))
    if not class or not UE.IsA(point, class) or not point.Enabled then
        return false, 'INVALID_START_POINT'
    end
    local gm = UGCGameSystem.GetGameMode()
    local service = valid(gm) and gm.ZombieDefenseService
    local run = service and not service.Closed and service.Runs[Catalog.EncounterFor(point)]
    if not run or run.StartPoint ~= point or run.Session.InstanceId ~= runId or not run.Session:IsChargeComplete() then
        return false, 'REWARD_UNAVAILABLE'
    end
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(controller)
    if type(key) ~= 'number' or key < 0 or not UGCPlayerStateSystem.IsAlive(key) then
        return false, 'REWARD_UNAVAILABLE'
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if not rewardInRange(point, pawn) then return false, 'OUT_OF_RANGE' end
    local equipment = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseEquipment')
    return equipment.Claim(run, key, pawn)
end

return M
