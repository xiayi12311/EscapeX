---@class UGCGameMode_C:BP_UGCGameBase_C
--Edit Below--
local UGCGameMode = {}
local WeaponDamage = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.SchoolWeaponDamage')
local TestRevive = UGCGameSystem.UGCRequire("Script.Common.TestAutoRevive")
local PaidRevive = UGCGameSystem.UGCRequire("Script.Gameplay.Revive.PaidRevive")
local ReviveInventory = UGCGameSystem.UGCRequire("Script.Gameplay.Revive.ReviveInventoryKeeper")
local BgmService = UGCGameSystem.UGCRequire("Script.Gameplay.BGM.BgmService")
local DeskSearch = UGCGameSystem.UGCRequire("Script.Gameplay.Desk.DeskSearchService")
local PushPull = UGCGameSystem.UGCRequire("Script.Gameplay.PushPull.PushPullService")
local Capture = UGCGameSystem.UGCRequire("Script.Gameplay.Capture.CaptureService")
local Class2Gym = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.Class2Gym')
local FirstPerson = UGCGameSystem.UGCRequire("Script.Gameplay.FirstPerson")
local GroundRoute = UGCGameSystem.UGCRequire("Script.Gameplay.Route.GroundRouteService")
local Sfx = UGCGameSystem.UGCRequire("Script.Gameplay.SFX.SfxService")
local EndingService = UGCGameSystem.UGCRequire("Script.Gameplay.Ending.EndingService")

local function defenseService(gameMode)
    if gameMode.ZombieDefenseService then return gameMode.ZombieDefenseService end
    local Service = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseService')
    local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
    local service, reason = Service.New(gameMode, Catalog)
    gameMode.ZombieDefenseService = service
    return service, reason
end

local function startBoardInstalls(gameMode)
    local service, reason = defenseService(gameMode)
    local ok
    if service then ok, reason = service:PrepareBoards() end
    if not ok then
        local Board = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBoardInteraction')
        ugcprint('[ZombieDefense] Window setup failed: ' .. Board.ErrorText(reason))
        return
    end
    if not next(service.Barricades) then return true end
    gameMode.ZombieBoardTimer = UGCTimerUtility.CreateLuaTimer(service.Catalog.BoardInstallCheckSeconds, function()
        service:TickBoardInstalls()
    end, true)
    return true
end

function UGCGameMode:ReceiveBeginPlay()
    self.IsOpenShovelAbility = true
    UGCGameMode.SuperClass.ReceiveBeginPlay(self)
    WeaponDamage.BeginMatch(self)
    if self:HasAuthority() and self.HTBuildNavigationOnStart then
        -- This map has no exported .navmesh yet. Build its configured bounds
        -- asynchronously; behavior tasks retain their destinations while waiting.
        UGCNavigationSystem.AsyncBuildNavmesh(self, "Mannequin")
        ugcprint("[HeadTeacher] Initial dynamic navigation build requested")
    end
    PaidRevive.Setup(self)
    ReviveInventory.Setup(self)
    DeskSearch.Setup(self)
    Capture.Setup(self)
    PushPull.Setup(self)
    if self:HasAuthority() then
        startBoardInstalls(self)
        GroundRoute.Setup(self)
    end
end

function UGCGameMode:ReceiveEndPlay(Reason)
    EndingService.Shutdown(self)
    GroundRoute.Shutdown(self)
    ReviveInventory.Shutdown(self)
    PaidRevive.Shutdown(self)
    self:ShutdownZombieDefense()
    Class2Gym.Shutdown(self)
    PushPull.Shutdown(self)
    FirstPerson.Shutdown()
    Capture.Shutdown(self)
    DeskSearch.Shutdown(self)
    WeaponDamage.EndMatch(self)
    UGCGameMode.SuperClass.ReceiveEndPlay(self, Reason)
end

function UGCGameMode:UGC_PlayerLoginEvent(PlayerController)
    if self:HasAuthority() then
        FirstPerson.Schedule(PlayerController)
        ReviveInventory.DisableDeadBoxForController(PlayerController)
        local key = UGCGameSystem.GetPlayerKeyByPlayerController(PlayerController)
        if type(key) == 'number' and key >= 0 then
            UGCGameSystem.UGCRequire('Script.utils.HospitalShopService')
                .SyncSchoolFunds(self, key, UGCGameSystem.GetPlayerStateByPlayerController(PlayerController))
            UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver').OnLogin(self, key)
        end
        GroundRoute.RefreshAll(self, false)
        EndingService.OnPlayerLogin(self, PlayerController)
    end
end

-- PlayerExitEvent fires before the controller and state are destroyed, so the key
-- is still readable. A disconnect neither auto-revives the player nor holds the
-- team open; the roster entry is kept for reconnect.
function UGCGameMode:UGC_PlayerExitEvent(PlayerController)
    if not self:HasAuthority() then return end
    GroundRoute.OnPlayerExit(self, PlayerController)
    local key = UGCGameSystem.GetPlayerKeyByPlayerController(PlayerController)
    if type(key) ~= 'number' or key < 0 then return end
    -- A player who leaves cannot finish a board; release it before the roster
    -- records the disconnect so the window does not stay busy forever.
    UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBoardInteraction')
        .ReleasePlayer(self, key)
    UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver').OnExit(self, key)
    PaidRevive.OnExit(self, key)
    ReviveInventory.ClearPlayer(self, key)
end

function UGCGameMode:GetOpenedCount()
    return DeskSearch.GetOpenedCount(self)
end

function UGCGameMode:ResetOpenedCount()
    return DeskSearch.ResetOpenedCount(self)
end

function UGCGameMode:ResetDesk(DeskActor)
    return DeskSearch.ResetDesk(self, DeskActor)
end

function UGCGameMode:ResetAllDesks()
    return DeskSearch.ResetAllDesks(self)
end

-- 成功抓取只触发一次教室洗牌和全队进度扣减。
function UGCGameMode:OnPlayerCaptured(PlayerKey, CaptureSessionId)
    assert(self:HasAuthority(), 'capture progress penalty is server-only')
    -- 被抓的玩家立即停掉个人逃跑音乐；队友仍在追逐时不受影响。
    BgmService.ServerStopChaseForPlayer(PlayerKey, 'captured')
    PushPull.CancelPlayer(self, PlayerKey, 'PLAYER_BUSY')
    local ok, reason = DeskSearch.ApplyCapturePenalty(self)
    if not ok then
        ugcprint('[DeskSearch] ERROR: capture shuffle failed player=' .. tostring(PlayerKey)
            .. ' session=' .. tostring(CaptureSessionId) .. ' reason=' .. tostring(reason))
    end
end

-- 判断在线死亡是否仍有复活选择或未完成的官方交易。
function UGCGameMode:HasPaidRevivePending(PlayerKey)
    return PaidRevive.IsPending(self, PlayerKey)
end

-- 结束正式淘汰：追逐移除该玩家，守点用原有规则重新判负。
function UGCGameMode:OnPaidReviveAbandoned(PlayerKey)
    Class2Gym.SetEliminated(self, PlayerKey, true)
    UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver').ResolveElimination(self)
end

-- 先关闭死亡盒并快照玩家物品、登记复活选择，再交由守点名册判负，避免单人死亡抢先结束遭遇。
function UGCGameMode:UGC_PlayerKilledEvent(Killer, VictimPlayer, VictimPawn, DamageType)
    if not self:HasAuthority() then return end
    local victimKey = TestRevive.playerKey(VictimPlayer, VictimPawn)
    BgmService.ServerStopChaseForPlayer(victimKey, 'dead')
    ReviveInventory.CaptureOnDeath(self, victimKey, VictimPlayer, VictimPawn)
    local offered = PaidRevive.Offer(self, victimKey, VictimPlayer, VictimPawn)
    UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver').OnKilled(self, victimKey)
    UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBoardInteraction').ReleasePlayer(self, victimKey)
    if victimKey >= 0 and not offered then Class2Gym.SetEliminated(self, victimKey, true) end
    Capture.CancelVictim(self, VictimPlayer, VictimPawn, 'PLAYER_DEAD')
    PushPull.CancelVictim(self, VictimPlayer, VictimPawn, 'PLAYER_DEAD')
end

---玩家复活事件，基类实现为空，生效范围：服务器
function UGCGameMode:UGC_PlayerRespawnEvent(RespawnedController)
    local key = TestRevive.playerKey(RespawnedController,nil)
    if self:HasAuthority() then
        Class2Gym.SetEliminated(self,key,false)
        local Team=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTeamPolicy')
        local paidRevived = PaidRevive.OnRespawn(self,key,RespawnedController)
        Team.OnRespawn(self,key,paidRevived)
        ReviveInventory.RestoreOnRespawn(self, key, RespawnedController)
        -- 玩家复活完成播放个人恢复音（S_Revive）；付费复活归队时向全队播放救场温暖双音（S_Save）。
        if type(key) == 'number' and key >= 0 then
            Sfx.PlayForPlayer(key, 'S_Revive')
        end
        if paidRevived then
            Sfx.PlayAll(self, 'S_Save')
        end
    end
    if self:HasAuthority() then
        FirstPerson.Schedule(RespawnedController)
        -- A player who died before joining (and was already respawned by another
        -- path) would otherwise stay outside the roster forever: the join check at
        -- login requires IsAlive. Re-run the idempotent join on respawn so such a
        -- player either returns to their existing entry or joins an active one.
        -- knownAlive=true: this event itself proves the player is alive, and the pawn
        -- may not be rebuilt yet at this point.
        if type(key) == 'number' and key >= 0 then
            UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver').OnLogin(self, key, true)
        end
        GroundRoute.RefreshAll(self, false)
    end
end

-- Explicit server entry only. Never started by BeginPlay; caller owns team rules.
function UGCGameMode:StartZombieDefense(EncounterId, InstanceId, PlayerCount)
    assert(self:HasAuthority(), 'DEFENSE_SERVER_ONLY')
    local service, reason = defenseService(self)
    if not service then return false, reason end
    return service:Start(EncounterId, InstanceId, PlayerCount,
        KismetSystemLibrary.GetGameTimeInSeconds(self))
end

function UGCGameMode:StepZombieDefense(EncounterId, TeamFailed, DeferVictory)
    assert(self:HasAuthority(), 'DEFENSE_SERVER_ONLY')
    if not self.ZombieDefenseService then return nil, 'DEFENSE_NOT_INITIALIZED' end
    return self.ZombieDefenseService:Step(EncounterId,
        KismetSystemLibrary.GetGameTimeInSeconds(self), TeamFailed, DeferVictory)
end

function UGCGameMode:RequestZombieDefenseRevive(EncounterId,PlayerKey)
    local Team=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTeamPolicy')
    return Team.RequestRevive(self,EncounterId,PlayerKey)
end

function UGCGameMode:ResetZombieDefenseForGM()
    assert(self:HasAuthority(), 'DEFENSE_SERVER_ONLY')
    self:ShutdownZombieDefense(true)
    if not startBoardInstalls(self) then return false, 'BOARD_PREPARATION_FAILED' end
    Sfx.PlayAll(self, 'S_Reset')
    return true
end

function UGCGameMode:ShutdownZombieDefense(resetForGM)
    if self.ZombieBoardTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ZombieBoardTimer)
        self.ZombieBoardTimer = nil
    end
    local Driver = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver')
    Driver.Stop(self)
    local Team=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTeamPolicy')
    PaidRevive.CancelEncounter(self, Team)
    Team.Shutdown(self)
    if self.ZombieDefenseService then
        self.ZombieDefenseService:Shutdown(resetForGM)
        self.ZombieDefenseService = nil
    end
end

return UGCGameMode
