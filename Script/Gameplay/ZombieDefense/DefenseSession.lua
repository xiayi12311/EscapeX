-- EscapeX 项目源码。维护一局装置防守的服务端计时、跨波出生请求和清场判定。
local Session = {}
Session.__index = Session

-- 校验由数据表加载的有限数值。字段允许小数时省略 integer。
local function number(value, name, minimum, integer)
    assert(type(value) == 'number' and value == value and value < math.huge
        and value >= minimum and (not integer or value == math.floor(value)), name)
end

-- 复制本局配置。出生请求在守点结束前始终按开局时的配表结算。
local function copy(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for k, v in pairs(value) do result[k] = copy(v) end
    return result
end

-- 校验波次和人数档，按开局人数计算每波怪物量。错误由启动入口记录。
function Session.New(config, instanceId, playerCount)
    assert(type(instanceId) == 'string' and instanceId ~= '', 'INVALID_INSTANCE')
    number(playerCount, 'INVALID_PLAYER_COUNT', 1, true)
    assert(playerCount <= 4, 'INVALID_PLAYER_COUNT')
    assert(type(config) == 'table' and type(config.Version) == 'string', 'INVALID_CONFIG')
    number(config.PreparationSeconds, 'INVALID_PREPARATION', 0)
    assert(type(config.Waves) == 'table' and #config.Waves == 5, 'INVALID_WAVES')
    assert(type(config.Difficulties) == 'table', 'INVALID_DIFFICULTIES')
    for count = 1, 4 do
        local tier = config.Difficulties[count]
        assert(type(tier) == 'table', 'MISSING_DIFFICULTY')
        for _, field in ipairs({'CountMultiplier', 'HealthMultiplier', 'PlayerDamageMultiplier', 'BoardDamageMultiplier'}) do
            number(tier[field], 'INVALID_DIFFICULTY_MULTIPLIER: PlayerCount=' .. count .. ' ' .. field, 0)
            assert(tier[field] > 0, 'INVALID_DIFFICULTY_MULTIPLIER: PlayerCount=' .. count .. ' ' .. field)
        end
    end
    local previousStart = -1
    local waveStates, total = {}, 0
    for index, wave in ipairs(config.Waves) do
        local phase = ': Phase=' .. index
        number(wave.Count, 'INVALID_COUNT' .. phase, 1, true)
        number(wave.BatchSize, 'INVALID_BATCH' .. phase, 1, true)
        number(wave.IntervalSeconds, 'INVALID_INTERVAL' .. phase, 0)
        assert(wave.IntervalSeconds > 0, 'INVALID_INTERVAL' .. phase)
        number(wave.Bounty, 'INVALID_BOUNTY' .. phase, 0, true)
        number(wave.StartSeconds, 'INVALID_WAVE_START' .. phase, 0)
        assert(wave.StartSeconds > previousStart and (index ~= 1 or wave.StartSeconds == 0),
            'INVALID_WAVE_START' .. phase)
        previousStart = wave.StartSeconds
        local count = math.ceil(wave.Count * config.Difficulties[playerCount].CountMultiplier)
        number(count, 'INVALID_SCALED_COUNT' .. phase, 1, true)
        waveStates[index] = {RemainingRequests = count}
        total = total + count
    end
    local frozen = copy(config)
    local chargeSeconds = frozen.Waves[#frozen.Waves].StartSeconds
    local waveFractions = {}
    for index, wave in ipairs(frozen.Waves) do
        waveFractions[index] = string.format('%.9g', wave.StartSeconds / chargeSeconds)
    end
    return setmetatable({Config = frozen, Difficulty = frozen.Difficulties[playerCount], InstanceId = instanceId,
        PlayerCount = playerCount, State = 'Idle', WaveIndex = 0, Serial = 0, Waves = waveStates,
        Pending = {}, Alive = {}, SeenEnemies = {}, PendingCount = 0, AliveCount = 0,
        Generated = 0, Killed = 0, Total = total, ChargeSeconds = chargeSeconds,
        WaveStartFractions = table.concat(waveFractions, ','), ReachedWaves = 0}, Session)
end

-- 拒绝倒退的服务端时间，避免重放时再次开放已处理的波次。
function Session:_time(now)
    number(now, 'INVALID_TIME', 0)
    assert(not self.LastTime or now >= self.LastTime, 'TIME_REVERSED')
    self.LastTime = now
end

-- 启动准备阶段，并记录固定波次共用的战斗起点。
function Session:Start(now)
    self:_time(now)
    if self.State ~= 'Idle' then return false, 'ALREADY_STARTED' end
    self.State = 'Preparing'
    self.StartedAt = now
    self.CombatStartedAt = now + self.Config.PreparationSeconds
    self.ReadyAt = self.CombatStartedAt
    return true
end

-- 开放时间已到的各波。存活怪物和待确认请求继续归原波管理。
function Session:Tick(now)
    self:_time(now)
    if self.State ~= 'Preparing' and self.State ~= 'Fighting' then return end
    local nextWave = self.Config.Waves[self.WaveIndex + 1]
    while nextWave and now >= self.CombatStartedAt + nextWave.StartSeconds do
        self.WaveIndex = self.WaveIndex + 1
        self.Waves[self.WaveIndex].NextBatchAt = now
        self.State = 'Fighting'
        nextWave = self.Config.Waves[self.WaveIndex + 1]
    end
    self.ReadyAt = nextWave and self.CombatStartedAt + nextWave.StartSeconds
end

-- 领取各已开放波次当前的一批请求，用带出生波次的令牌支持跨波重试。
function Session:ClaimSpawns(now)
    self:Tick(now)
    if self.State ~= 'Fighting' then return {} end
    if self.Error then return nil, self.Error end
    local requests = {}
    -- 新开波次优先，避免旧波次的暂缓请求占掉新波的出生位置。
    for index = self.WaveIndex, 1, -1 do
        local state, wave = self.Waves[index], self.Config.Waves[index]
        if state.RemainingRequests > 0 and now >= state.NextBatchAt then
            local count = math.min(wave.BatchSize, state.RemainingRequests)
            state.RemainingRequests = state.RemainingRequests - count
            state.NextBatchAt = now + wave.IntervalSeconds
            for _ = 1, count do
                self.Serial = self.Serial + 1
                self.Pending[self.Serial] = index
                self.PendingCount = self.PendingCount + 1
                requests[#requests + 1] = {InstanceId = self.InstanceId, WaveIndex = index, Token = self.Serial}
            end
        end
    end
    return requests
end

-- 确认服务端实际生成的实例。迟到的请求仍按令牌中的出生波次登记。
function Session:ConfirmSpawn(instanceId, waveIndex, token, enemyId)
    if self.State ~= 'Fighting' or instanceId ~= self.InstanceId
        or self.Pending[token] ~= waveIndex then return false, 'STALE_SPAWN' end
    if type(enemyId) ~= 'string' or enemyId == '' or self.SeenEnemies[enemyId] then
        return false, 'INVALID_ENEMY_ID'
    end
    self.Pending[token] = nil
    self.PendingCount = self.PendingCount - 1
    self.Generated = self.Generated + 1
    -- 按波次记录首刷；波次已开放但出生点被堵时，图标仍应显示未到达。
    local wave = self.Waves[waveIndex]
    if not wave.FirstSpawned then
        wave.FirstSpawned = true
        self.ReachedWaves = self.ReachedWaves + 2 ^ (waveIndex - 1)
    end
    self.Alive[enemyId] = waveIndex
    self.SeenEnemies[enemyId] = true
    self.AliveCount = self.AliveCount + 1
    return true
end

-- 记录真实的生成故障。出生空间被占用由场景适配器重试，不走本入口。
function Session:ReportSpawnFailure(instanceId, waveIndex, token, reason)
    if instanceId ~= self.InstanceId or self.Pending[token] ~= waveIndex
        or self.State ~= 'Fighting' then return false, 'STALE_SPAWN' end
    assert(type(reason) == 'string' and reason ~= '', 'MISSING_REASON')
    self.Error = 'SPAWN_FAILED: ' .. reason
    return true
end

-- 计算所有波次是否清场，待刷或延迟出生的怪仍在本局总量中。
function Session:_cleared()
    return not self.Error and self.WaveIndex == #self.Config.Waves and self.Killed == self.Total
end

-- 接收本帧死亡事件，团灭优先于同一周期的清场。返回本帧首次接受的死亡实例。
function Session:ResolveFrame(now, deaths, teamFailed, deferVictory)
    self:_time(now)
    assert(type(deaths) == 'table', 'INVALID_DEATHS')
    assert(type(teamFailed) == 'boolean', 'INVALID_TEAM_STATE')
    if self.State ~= 'Fighting' and self.State ~= 'Preparing' then return {}, 'NOT_ACTIVE' end
    if teamFailed then
        self.State, self.ResultReason, self.EndedAt = 'Failed', 'TEAM_FAILED', now
        return {}
    end
    local accepted = {}
    for _, event in ipairs(deaths) do
        local birthWave = self.Alive[event.EnemyId]
        if birthWave and event.InstanceId == self.InstanceId and birthWave == event.WaveIndex then
            self.Alive[event.EnemyId] = nil
            self.AliveCount = self.AliveCount - 1
            self.Killed = self.Killed + 1
            accepted[#accepted + 1] = event.EnemyId
        end
    end
    if self:_cleared() and not deferVictory then self.State, self.EndedAt = 'Succeeded', now end
    return accepted
end

-- 在最后一波已开放出口且全员提前进入操场时，直接将守点状态收束为成功，不再等待清完残留小怪。
function Session:CompleteEarly(now)
    self:_time(now)
    if self.State ~= 'Fighting' then return false end
    self.State, self.EndedAt = 'Succeeded', now
    return true
end

-- 判断服务端充能时间是否已经走满，不依赖波次是否已经开始或刷出怪物。
function Session:IsChargeComplete()
    return self.State ~= 'Failed' and self.CombatStartedAt ~= nil
        and (self.EndedAt or self.LastTime) >= self.CombatStartedAt + self.ChargeSeconds
end

-- 返回作战统计与充能显示数据。充能只取服务端战斗时间和最后一波开始时间。
function Session:Snapshot()
    local charge = 0
    if self.CombatStartedAt then
        charge = self:IsChargeComplete() and 1
            or math.max(0, math.min(1, ((self.EndedAt or self.LastTime) - self.CombatStartedAt) / self.ChargeSeconds))
    end
    return {InstanceId = self.InstanceId, Version = self.Config.Version, State = self.State,
        WaveIndex = self.WaveIndex, WaveCount = #self.Config.Waves, Total = self.Total, Generated = self.Generated,
        RemainingToGenerate = self.Total - self.Generated, RemainingEnemies = self.Total - self.Killed,
        PendingCount = self.PendingCount, AliveCount = self.AliveCount, ChargePercent = charge,
        WaveStartFractions = self.WaveStartFractions, ReachedWaves = self.ReachedWaves,
        ReadyForVictory = self:_cleared(), StartedAt = self.StartedAt, ReadyAt = self.ReadyAt, EndedAt = self.EndedAt,
        Error = self.Error, ResultReason = self.ResultReason}
end

return Session
