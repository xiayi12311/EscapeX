local Catalog = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseCatalog')
local Geometry = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWindowGeometry')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local Config = Catalog.BoardPresentation
local Presentation = {}
local plankClass

local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

local function destroy(actor)
    if valid(actor) then UGCActorComponentUtility.DestroyActor(actor) end
end

local function configureVaultBlocker(blocker)
    blocker:SetCollisionObjectType(ECollisionChannel.ECC_WorldStatic)
    blocker:SetCollisionResponseToAllChannels(ECollisionResponse.ECR_Ignore)
    blocker:SetCollisionResponseToChannel(ECollisionChannel.ECC_Pawn, ECollisionResponse.ECR_Block)
    blocker:SetCollisionResponseToChannel(ECollisionChannel.ECC_GameTraceChannel3, ECollisionResponse.ECR_Block)
    blocker:SetCollisionResponseToChannel(ECollisionChannel.ECC_GameTraceChannel15, ECollisionResponse.ECR_Block)
end

local function boardLocation(window, view, slot)
    local pos = view.Geometry.Board
    local offset = (slot - (view.Capacity + 1) / 2) * window.SlotSpacing
    return {X = pos.X, Y = pos.Y, Z = pos.Z + offset}
end

function Presentation.PlayDamage(window, slot, destroyed)
    local view = window.DefenseBoardView
    if not view or not view.Render then return end
    local board = view.Boards[slot]
    if not destroyed and valid(board) then board:ShowHealthFor(Config.HealthOnDamageSeconds) end
    local config = destroyed and Config.Break or Config.Hit
    local effect = UE.LoadObject(config.Effect)
    assert(valid(effect), 'DEFENSE_BOARD_FEEDBACK_ASSET_UNAVAILABLE')
    local pos, rotation = boardLocation(window, view, slot), view.Geometry.Rotation
    UGCGameSystem.SpawnEmitterAtLocation(window, effect, pos, rotation, {X=1, Y=1, Z=1}, true)
    -- 统一走 SfxService 定位播放新音效（S_Break / S_HitBoard），不依赖引擎旧木板音。
    Sfx.PlayAtLocation(window, destroyed and 'S_Break' or 'S_HitBoard', pos, rotation)
end

local function addBoard(window, view, slot, animated, installed)
    if not plankClass then
        plankClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Config.ClassPath))
    end
    assert(valid(plankClass), 'DEFENSE_BOARD_VISUAL_CLASS_UNAVAILABLE')
    local actor = UGCActorComponentUtility.SpawnActor(window, plankClass,
        boardLocation(window, view, slot), view.Geometry.Rotation,
        {X = 1, Y = window.BoardWidth / Config.AssetWidth, Z = 1}, window)
    assert(valid(actor) and valid(actor.BoardCollision), 'DEFENSE_BOARD_COLLISION_SPAWN_FAILED')
    local collision = actor.BoardCollision
    collision:SetCollisionObjectType(ECollisionChannel.ECC_WorldDynamic)
    collision:SetCollisionResponseToAllChannels(ECollisionResponse.ECR_Ignore)
    collision:SetCollisionResponseToChannel(ECollisionChannel.ECC_Pawn, ECollisionResponse.ECR_Block)
    collision:SetCollisionResponseToChannel(ECollisionChannel.ECC_GameTraceChannel3, ECollisionResponse.ECR_Block) -- PlayerPawn
    collision:SetCollisionEnabled(ECollisionEnabled.QueryOnly)
    actor.DefenseBoardInstalled = installed
    view.Boards[slot] = actor
    if not view.Render then return end
    assert(valid(actor.BoardMesh) and valid(actor.InstallSequence)
        and valid(actor.RemoveSequence), 'DEFENSE_BOARD_VISUAL_SPAWN_FAILED')
    local keepWorld = EAttachmentRule.KeepWorld
    actor.BoardHealthWidget:K2_AttachToComponent(actor.BoardMesh, '', keepWorld, keepWorld, keepWorld, false)
    actor.BoardHealthBackWidget:K2_AttachToComponent(actor.BoardMesh, '', keepWorld, keepWorld, keepWorld, false)
    local relative = EAttachmentRule.KeepRelative
    actor.BoardMesh:K2_AttachToComponent(actor.BoardPivot, '', relative, relative, relative, false)
    local extent = Config.InstallRollDegrees
    local roll = KismetMathLibrary.RandomFloatInRange(-extent, extent)
    actor.BoardPivot:K2_SetRelativeRotation({Pitch=0, Yaw=0, Roll=roll}, false, {}, true)
    if animated then
        actor.InstallSequence:StartPlay(0, true)
        actor.InstallSequence.SequencePlayer:JumpToPosition(0)
        -- 玩家安装新木板播放装板动画时，在木板位置定位播锤钉音（S_Barricade）。
        if installed then
            Sfx.PlayAtLocation(window, 'S_Barricade', boardLocation(window, view, slot), view.Geometry.Rotation)
        end
    end
end

local function removeBoard(view, slot, animated)
    local actor = view.Boards[slot]
    view.Boards[slot] = nil
    if not valid(actor) then return end
    actor.BoardCollision:SetCollisionEnabled(ECollisionEnabled.NoCollision)
    if not animated or not view.Render then
        destroy(actor)
        return
    end
    if actor.InstallSequence.SequencePlayer then actor.InstallSequence:StopPlay() end
    view.Removing[actor] = true
    actor.RemoveSequence:StartPlay(0, true)
    actor.RemoveSequence.SequencePlayer.OnFinished:Add(function()
        if not view.Removing[actor] then return end
        view.Removing[actor] = nil
        destroy(actor)
    end, actor)
end

function Presentation.Apply(window, animated)
    local view = window.DefenseBoardView
    if not view then return end
    local desired = {}
    for entry in string.gmatch(window.DefenseBoardSlots, '[^,]+') do
        local value, fraction, installed = entry:match('^(%d+):([^:]+):([01])$')
        local slot, health = tonumber(value), tonumber(fraction)
        assert(slot and slot >= 1 and slot <= view.Capacity and not desired[slot], 'INVALID_DEFENSE_BOARD_SLOT')
        assert(health and health > 0 and health <= 1, 'INVALID_DEFENSE_BOARD_HEALTH')
        desired[slot] = {Health = health, Installed = installed == '1'}
    end
    for slot in pairs(view.Boards) do
        if not desired[slot] then removeBoard(view, slot, animated) end
    end
    for slot, state in pairs(desired) do
        local board = view.Boards[slot]
        local replaced = board and board.DefenseBoardInstalled ~= state.Installed
        if replaced then removeBoard(view, slot, false) end
        if not board or replaced then
            addBoard(window, view, slot, animated and not replaced, state.Installed)
            board = view.Boards[slot]
        end
        if view.Render and board.ShownHealthFraction ~= state.Health then
            board:SetBoardHealth(state.Health, window.BoardDurability)
            board.ShownHealthFraction = state.Health
        end
    end
    local closed = next(desired) ~= nil
    if view.VaultBlocked ~= closed then
        window.VaultBlocker:SetCollisionEnabled(closed and ECollisionEnabled.QueryOnly or ECollisionEnabled.NoCollision)
        view.VaultBlocked = closed
    end
end

function Presentation.Begin(window)
    if window.DefenseBoardView or not window.Enabled then return end
    local geometry = assert(Geometry.Build(window))
    Geometry.Apply(window, geometry)
    configureVaultBlocker(window.VaultBlocker)
    window.DefenseBoardView = {Capacity = window.BoardsPerWindow, Boards = {}, Removing = {},
        Geometry = geometry, Render = not KismetSystemLibrary.IsDedicatedServer(window)}
    Presentation.Apply(window, false)
end

function Presentation.End(window)
    local view = window.DefenseBoardView
    if not view then return end
    window.DefenseBoardView = nil
    if valid(window.VaultBlocker) then window.VaultBlocker:SetCollisionEnabled(ECollisionEnabled.NoCollision) end
    for _, actor in pairs(view.Boards) do destroy(actor) end
    for actor in pairs(view.Removing) do
        view.Removing[actor] = nil
        destroy(actor)
    end
end

return Presentation
