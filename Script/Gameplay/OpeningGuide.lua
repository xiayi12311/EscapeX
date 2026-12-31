-- 许可沿用 EscapeX 项目。管理本地开场说明的显示、计时及输入锁，并在播图期间预加载开场过场、语音与关键音效。
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local StartSequence = UGCGameSystem.UGCRequire('Script.Gameplay.StartSequence')
local Guide = {}

local WidgetPath = 'Asset/UI/Opening/WBP_OpeningGuide.WBP_OpeningGuide_C'
local Layer = 10500
local FirstSeconds, FadeSeconds = 2, 0.25
local SecondMinimum, SecondMaximum = 2, 10

-- 判断异步生成的控件或关卡对象是否仍由引擎持有。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 以本地已拥有角色且收到开局状态作为可游玩的就绪条件，不等待后台资源全部完成。
local function ready(controller)
    local state = UGCGameSystem.GetGameState()
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    return valid(state) and valid(pawn) and state:HasMatchStarted()
end

-- 撤销本模块取得的输入锁并清除控件，阻止旧的异步回调影响新会话。
function Guide.Stop(controller)
    local run = controller.OpeningGuide
    if not run then return end
    controller.OpeningGuide = nil
    if run.Timer then UGCTimerUtility.RemoveLuaTimer(run.Timer) end
    if run.InputLocked then
        controller:SetIgnoreMoveInput(false)
        controller:SetIgnoreLookInput(false)
    end
    if valid(run.Widget) then
        run.Widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(run.Widget)
    end
end

-- 按每页真正开始显示的时刻计时，保证加载再快也能读到第二页。
local function advance(controller, run, onFinished)
    local now = GameplayStatics.GetRealTimeSeconds(controller)
    local elapsed = now - run.PhaseStartedAt
    if run.Phase == 'First' and elapsed >= FirstSeconds then
        run.Phase, run.PhaseStartedAt = 'FadeOut', now
    elseif run.Phase == 'FadeOut' then
        -- 两页都在同一张黑底上，让第一张完全退到黑场后再切页。
        local progress = math.min(1, elapsed / FadeSeconds)
        run.First:SetRenderOpacity(1 - progress)
        if progress >= 1 then
            run.First:SetVisibility(ESlateVisibility.Hidden)
            run.Second:SetRenderOpacity(0)
            run.Second:SetVisibility(ESlateVisibility.HitTestInvisible)
            run.Phase, run.PhaseStartedAt = 'FadeIn', now
        end
    elseif run.Phase == 'FadeIn' then
        local progress = math.min(1, elapsed / FadeSeconds)
        run.Second:SetRenderOpacity(progress)
        if progress >= 1 then
            run.Phase, run.PhaseStartedAt = 'Second', now
            ugcprint('[OpeningGuide] 第二页开始')
        end
    elseif run.Phase == 'Second'
        and (elapsed >= SecondMaximum or (elapsed >= SecondMinimum and ready(controller))) then
        Guide.Stop(controller)
        ugcprint(string.format('[OpeningGuide] 第二页显示 %.2f 秒，继续开场', elapsed))
        onFinished(controller)
    end
end

-- 在本地控制器入场时尝试播放一次说明，结束后把控制权交给原开场流程。
function Guide.Play(controller, onFinished)
    if controller ~= UGCGameSystem.GetLocalPlayerController() or controller.OpeningGuidePlayed then return end
    controller.OpeningGuidePlayed = true
    -- 利用开场说明图约 4.5s 的展示窗口异步预加载 LS_Start、VO001~VO004 与开场音效，消除开场过场期间的同步加载卡顿。
    StartSequence.PreloadLocal(controller)
    VoiceOver.PreloadLocal(controller, {'VO001', 'VO002', 'VO003', 'VO004'})
    Sfx.PreloadLocal(controller, {'S_ClassBegin', 'S_Electric', 'S_Radio'})
    local run = {}
    controller.OpeningGuide = run
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(WidgetPath), function(widget)
        if not valid(controller) or controller.OpeningGuide ~= run then
            if valid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        run.Widget = widget
        if valid(widget) then
            -- 先挂载再查子控件，确保首次进场时界面已完成初始化。
            widget:AddToViewport(Layer)
            run.First = widget:GetWidgetFromName('Page01')
            run.Second = widget:GetWidgetFromName('Page02')
        end
        if not valid(run.First) or not valid(run.Second) then
            ugcprint('[OpeningGuide] 说明控件或图片容器缺失：' .. WidgetPath)
            Guide.Stop(controller)
            onFinished(controller)
            return
        end
        controller:SetIgnoreMoveInput(true)
        controller:SetIgnoreLookInput(true)
        run.InputLocked = true
        run.Phase, run.PhaseStartedAt = 'First', GameplayStatics.GetRealTimeSeconds(controller)
        ugcprint('[OpeningGuide] 第一页开始')
        run.Timer = UGCTimerUtility.CreateLuaTimer(0.02, function()
            advance(controller, run, onFinished)
        end, true)
    end)
end

return Guide
