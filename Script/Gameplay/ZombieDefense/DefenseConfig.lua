local Config = {}
local tableRoot = 'Data/Table/Customized/ZombieDefense/'

local function readRows(name)
    local ok, rows = pcall(UGCGameSystem.GetTableData, tableRoot .. name)
    local kind = type(rows)
    if ok and (kind == 'table' or kind == 'userdata') then
        -- The engine exposes its table container through pairs, not Lua's next.
        for _ in pairs(rows) do return rows end
    end
    return nil, 'WAVE_TABLE_UNAVAILABLE: ' .. name
end

local function indexed(rows, field, minimum, maximum, name)
    local values, last = {}, minimum - 1
    for label, row in pairs(rows) do
        local kind = type(row)
        local index = (kind == 'table' or kind == 'userdata') and row[field]
        if type(index) ~= 'number' or not (index >= minimum and index <= maximum
            and index < math.huge and index == math.floor(index)) then
            return nil, 'WAVE_TABLE_INVALID_INDEX: ' .. name .. ' ' .. tostring(label) .. ' ' .. field
        end
        if values[index] then
            return nil, 'WAVE_TABLE_DUPLICATE_INDEX: ' .. name .. ' ' .. field .. '=' .. index
        end
        values[index], last = row, math.max(last, index)
    end
    return values, last
end

-- 读取固定时间波次和四项人数倍率，表项缺失会阻止启动。
function Config.Load()
    local waveTable, difficultyTable = 'DT_ZS_Waves', 'DT_ZS_Difficulty'
    local rows, err = readRows(waveTable)
    if not rows then return nil, err end
    local phases, last = indexed(rows, 'Phase', 0, 5, waveTable)
    if not phases then return nil, last end
    local opening = phases[0]
    if not opening then return nil, 'WAVE_TABLE_MISSING_INDEX: ' .. waveTable .. ' Phase=0' end
    if opening.Count ~= 0 or opening.BatchSize ~= 0 or opening.IntervalSeconds ~= 0 then
        return nil, 'WAVE_TABLE_INVALID_PREPARATION: ' .. waveTable .. ' Phase=0'
    end
    local waves = {}
    for phase = 1, 5 do
        local row = phases[phase]
        if not row then return nil, 'WAVE_TABLE_MISSING_INDEX: ' .. waveTable .. ' Phase=' .. phase end
        waves[phase] = {Count = row.Count, BatchSize = row.BatchSize,
            IntervalSeconds = row.IntervalSeconds, StartSeconds = row.StartSeconds, Bounty = row.Bounty}
    end

    rows, err = readRows(difficultyTable)
    if not rows then return nil, err end
    local tiers
    tiers, err = indexed(rows, 'PlayerCount', 1, 4, difficultyTable)
    if not tiers then return nil, err end
    local difficulties = {}
    for count = 1, 4 do
        local row = tiers[count]
        if not row then
            return nil, 'WAVE_TABLE_MISSING_INDEX: ' .. difficultyTable .. ' PlayerCount=' .. count
        end
        difficulties[count] = {CountMultiplier = row.CountMultiplier, HealthMultiplier = row.HealthMultiplier,
            PlayerDamageMultiplier = row.PlayerDamageMultiplier, BoardDamageMultiplier = row.BoardDamageMultiplier}
    end
    return {
        Version = 'device-charge-clear',
        PreparationSeconds = opening.WaitSeconds,
        Waves = waves,
        Difficulties = difficulties,
    }
end

return Config
