-- 守点攻板和翻窗状态机。这里只安排挥爪与翻窗，耐久由守点服务按挥爪节奏结算。
local Assault = {}
Assault.__index = Assault

local function positive(value, name, integer)
    assert(type(value) == 'number' and value == value and value > 0 and value < math.huge, name)
    if integer then assert(value == math.floor(value), name) end
end

local function config(entry)
    assert(type(entry) == 'table', 'INVALID_ASSAULT_CONFIG')
    positive(entry.DamagePerHit, 'INVALID_ASSAULT_DAMAGE')
    positive(entry.AttackRange, 'INVALID_ASSAULT_RANGE')
    positive(entry.SwingInterval, 'INVALID_SWING_INTERVAL')
    positive(entry.SwingDamageDelay, 'INVALID_SWING_DAMAGE_DELAY')
    assert(entry.SwingDamageDelay < entry.SwingInterval, 'SWING_DAMAGE_DELAY_EXCEEDS_INTERVAL')
    positive(entry.ClimbSeconds, 'INVALID_CLIMB_SECONDS')
    positive(entry.EntryLockSeconds, 'INVALID_ENTRY_LOCK_SECONDS')
    assert(entry.EntryLockSeconds <= entry.ClimbSeconds, 'ENTRY_LOCK_EXCEEDS_CLIMB')
    positive(entry.MaxAttackers, 'INVALID_MAX_ATTACKERS', true)
    return {DamagePerHit = entry.DamagePerHit, AttackRange = entry.AttackRange,
        SwingInterval = entry.SwingInterval, SwingDamageDelay = entry.SwingDamageDelay,
        ClimbSeconds = entry.ClimbSeconds, EntryLockSeconds = entry.EntryLockSeconds, MaxAttackers = entry.MaxAttackers}
end

-- configs: map of PointId -> assault profile, so two windows of different types
-- can be attacked at different speeds without touching the board rules.
function Assault.New(configs)
    assert(type(configs) == 'table', 'INVALID_ASSAULT_CONFIGS')
    local byPoint = {}
    local count = 0
    for pointId, entry in pairs(configs) do
        assert(type(pointId) == 'string' and pointId ~= '', 'INVALID_WINDOW_ID')
        byPoint[pointId] = config(entry)
        count = count + 1
    end
    assert(count > 0, 'INVALID_ASSAULT_CONFIGS')
    return setmetatable({ByPoint = byPoint, Time = nil, Swings = {}, Climbs = {}}, Assault)
end

function Assault:Config(pointId)
    local entry = self.ByPoint[pointId]
    assert(entry, 'UNKNOWN_WINDOW: ' .. tostring(pointId))
    return entry
end

function Assault:Range(pointId)
    return self:Config(pointId).AttackRange
end

function Assault:_time(now)
    assert(type(now) == 'number' and now == now and now >= 0, 'INVALID_TIME')
    assert(not self.Time or now >= self.Time, 'TIME_REVERSED')
    self.Time = now
end

local function releaseEntrance(barricade, climb)
    if not climb.EntryLocked then return end
    climb.EntryLocked = false
    barricade:EndClimb(climb.PointId, climb.EnemyId)
end

function Assault:_dropClimb(barricade, enemyId)
    local climb = self.Climbs[enemyId]
    if not climb then return end
    self.Climbs[enemyId] = nil
    releaseEntrance(barricade, climb)
    local window = barricade.ById[climb.PointId]
    window.CrossingCount = window.CrossingCount - 1
    return climb
end

-- contacts: array of {PointId = string, EnemyIds = {string, ...}}
-- Only windows listed here have enemies standing at them; anything absent counts
-- as unattacked rather than being guessed from distance here.
function Assault:Advance(barricade, contacts, now, vault)
    assert(type(barricade) == 'table', 'MISSING_BARRICADE')
    assert(type(contacts) == 'table', 'MISSING_CONTACTS')
    self:_time(now)
    local events, seen, ended, attacking = {}, {}, {}, {}
    for enemyId, climb in pairs(self.Climbs) do
        local pointId = climb.PointId
        local expired = now >= climb.EndsAt
        local status = vault.Status(pointId, enemyId, expired)
        if status ~= 'Moving' or expired then
            local landed = status == 'Landed'
            self:_dropClimb(barricade, enemyId)
            vault.Stop(enemyId, landed)
            ended[enemyId] = true
            events[#events + 1] = {Kind = landed and 'ClimbFinished' or 'ClimbAbandoned',
                PointId = pointId, EnemyId = enemyId}
        elseif climb.EntryLocked and (now >= climb.ReleaseAt or vault.EntryCleared(pointId, enemyId)) then
            releaseEntrance(barricade, climb)
        end
    end
    for _, contact in ipairs(contacts) do
        local pointId = contact.PointId
        local window = barricade.ById[pointId]
        assert(window, 'UNKNOWN_WINDOW: ' .. tostring(pointId))
        assert(not seen[pointId], 'DUPLICATE_CONTACT: ' .. pointId)
        assert(type(contact.EnemyIds) == 'table', 'INVALID_CONTACT')
        seen[pointId] = true
        local profile = self:Config(pointId)
        local attackers = #contact.EnemyIds
        if attackers > profile.MaxAttackers then attackers = profile.MaxAttackers end
        if #window.Boards > 0 then
            for index = 1, attackers do
                local enemyId = contact.EnemyIds[index]
                local swing = self.Swings[enemyId]
                if not swing or (now >= swing.NextAt and not (vault and vault.IsAttacking and vault.IsAttacking(enemyId))) then
                    swing = {PointId = pointId, Pending = true, NextAt = now + profile.SwingInterval}
                    self.Swings[enemyId] = swing
                    events[#events + 1] = {Kind = 'BoardSwing', PointId = pointId, EnemyId = enemyId, Swing = swing}
                end
                if swing.PointId == pointId then attacking[enemyId] = true end
            end
        else
            if vault and #window.Climbers < window.Config.ClimbCapacity then
                for _, enemyId in ipairs(contact.PassageIds or contact.EnemyIds) do
                    local landing
                    if not ended[enemyId] and not self.Climbs[enemyId] then
                        landing = vault.Ready(pointId, enemyId)
                    end
                    if landing then
                        local ok, interrupted = barricade:BeginClimb(pointId, enemyId)
                        if ok then
                            local started, reason = vault.Start(pointId, enemyId, landing)
                            if started then
                                window.CrossingCount = window.CrossingCount + 1
                                self.Climbs[enemyId] = {PointId = pointId, EnemyId = enemyId,
                                    EntryLocked = true, ReleaseAt = now + profile.EntryLockSeconds,
                                    EndsAt = now + profile.ClimbSeconds}
                                events[#events + 1] = {Kind = "ClimbStarted", PointId = pointId,
                                    EnemyId = enemyId, Interrupted = interrupted}
                            else
                                barricade:EndClimb(pointId, enemyId)
                                events[#events + 1] = {Kind = "Rejected", PointId = pointId, Reason = reason}
                            end
                        end
                        break
                    end
                end
            end
        end
    end
    for enemyId, swing in pairs(self.Swings) do
        if not attacking[enemyId] then
            self.Swings[enemyId] = nil
            if swing.Pending then
                events[#events + 1] = {Kind = 'BoardSwingInterrupted', PointId = swing.PointId, EnemyId = enemyId}
            end
        end
    end
    return events
end

-- A dead climber must let go even while other enemies still stand at the window,
-- otherwise the window stays occupied by a corpse until they all leave.
function Assault:ReleaseEnemy(barricade, enemyId)
    self.Swings[enemyId] = nil
    local climb = self:_dropClimb(barricade, enemyId)
    if not climb then return {} end
    return {{Kind = 'ClimbAbandoned', PointId = climb.PointId, EnemyId = enemyId}}
end

function Assault:CancelSwing(enemyId)
    self.Swings[enemyId] = nil
end

function Assault:InterruptAll()
    local count = 0
    for _ in pairs(self.Climbs) do count = count + 1 end
    self.Climbs, self.Swings = {}, {}
    return count
end

function Assault:Snapshot()
    local climbs = {}
    for enemyId, climb in pairs(self.Climbs) do
        climbs[#climbs + 1] = {PointId = climb.PointId, EnemyId = enemyId, EndsAt = climb.EndsAt}
    end
    table.sort(climbs, function(a, b) return a.PointId < b.PointId end)
    return {Climbs = climbs, Climbing = #climbs}
end

return Assault
