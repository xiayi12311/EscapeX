-- 管理体育馆一次性阶段的服务端状态转换，并在本地同步阶段栏与终点标记。
local GlobalHUD = UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local GymStage = {}

-- 阶段状态会复制给所有玩家。完成状态仍保留，用于拒绝重复触发。
GymStage.State = {Idle = 0, Active = 1, Complete = 2}
local StageKey = 'gym-exploration'
local StageInfo = {Priority = 30, Title = '探索体育馆', Hint = '移动木箱，到达体育馆顶部'}
local TriggerClassPath = 'Asset/Blueprint/Prefabs/Triggers/BP_GymStageTrigger.BP_GymStageTrigger_C'

-- 检查关卡对象在当前生命周期中仍可用。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 从已复制状态刷新本地玩家的顶部阶段栏。玩家控制器后初始化时也可直接调用。
function GymStage.RefreshHUD(pc, gameState)
    if not valid(pc) or pc ~= UGCGameSystem.GetLocalPlayerController() then return end
    local active = valid(gameState) and gameState.GymExplorationState == GymStage.State.Active
    GlobalHUD.SetStage(pc, StageKey, active and StageInfo or nil)
end

-- 刷新一个结束盒的世界提示。盒体晚于 GameState 加载时可直接用当前状态初始化。
function GymStage.RefreshMarker(trigger, gameState)
    if not trigger.bIsEndTrigger or KismetSystemLibrary.IsDedicatedServer(trigger) then return end
    local marker = trigger.GoalMarker
    if valid(marker) then
        local active = valid(gameState) and gameState.GymExplorationState == GymStage.State.Active
        marker:SetVisibility(active, false)
    end
end

-- 响应状态变化。只在阶段切换时枚举盒体，已加载的结束盒同步更新世界提示。
function GymStage.Refresh(gameState)
    if KismetSystemLibrary.IsDedicatedServer(gameState) then return end
    GymStage.RefreshHUD(UGCGameSystem.GetLocalPlayerController(), gameState)
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(TriggerClassPath))
    if not valid(class) then
        ugcprint('[GymStage] ERROR: cannot resolve goal trigger class')
        return
    end
    for _, trigger in pairs(UGCActorComponentUtility.GetAllActorsOfClass(gameState, class) or {}) do
        if valid(trigger) then GymStage.RefreshMarker(trigger, gameState) end
    end
end

-- 推进服务端共享状态。结束只接受活动状态，确保重复重叠和提前到达不会跳过阶段。
function GymStage.Enter(isEndTrigger)
    local gameState = UGCGameSystem.GetGameState()
    if not valid(gameState) then
        ugcprint('[GymStage] ERROR: GameState unavailable for trigger overlap')
        return false
    end
    if not gameState:HasAuthority() then return false end
    local phase = gameState.GymExplorationState
    local started = false
    if isEndTrigger and phase == GymStage.State.Active then
        gameState.GymExplorationState = GymStage.State.Complete
    elseif not isEndTrigger and phase == GymStage.State.Idle then
        gameState.GymExplorationState = GymStage.State.Active
        started = true
    else
        return false
    end
    gameState:ForceNetUpdate()
    GymStage.Refresh(gameState)
    if started then
        -- 首次进入体育馆看到高台时播放远处无人拍球声（S_Ball）与推箱子提示。
        Sfx.PlayAll(gameState, 'S_Ball')
        VoiceOver.PlayAll(gameState, 'VO028')
    end
    return true
end

return GymStage
