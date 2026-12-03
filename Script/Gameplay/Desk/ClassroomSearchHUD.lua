-- 教室玩法的 HUD 适配器。读取 GameState 进度并把教室消息交给通用 HUD。
local Clock=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local Config=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig').ClassroomProgress
local GlobalHUD=UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local Classroom={}
local StageKey='classroom'

-- 校验 GameState 和开场序列的引擎对象。
local function valid(object)
    return object~=nil and KismetSystemLibrary.IsValid(object)
end

-- 消费一次仍有效的洗牌或教室提示，并同步全队阶段显示。
local function refresh(pc)
    local state=UGCGameSystem.GetGameState()
    if not valid(state) then return end
    local progress=state.ClassroomSearchProgress
    local active=progress and progress.Active and progress.Started and not progress.Completed
        and not pc.ClassroomHUDCompleted and not state.ClassAirWallsRemoved and not valid(pc.StartSequencePlayer)
    if not active then
        if pc.ClassroomHUDCount~=nil then
            pc.ClassroomHUDCount=nil
            GlobalHUD.SetStage(pc,StageKey,nil)
        end
        return
    end
    local count=math.min(progress.Count,Config.Goal)
    if count~=pc.ClassroomHUDCount then
        pc.ClassroomHUDCount=count
        GlobalHUD.SetStage(pc,StageKey,{Priority=10,Title=Config.StageTitle,
            CountText=string.format('%d / %d',count,Config.Goal),
            Hint=Config.StageHint,Percent=count/Config.Goal})
    end
    if progress.HintUntil and progress.HintUntil~=pc.ClassroomHUDHintUntil then
        local now=Clock.ApproxServerNow(pc)
        if not now then return end
        pc.ClassroomHUDHintUntil=progress.HintUntil
        if now<progress.HintUntil then GlobalHUD.Text(pc,progress.Hint,Config.HintSeconds) end
    end
end

-- 展示两秒的教室完成提示。钥匙和其他奖励由统一入包消息处理。
function Classroom.Complete(pc)
    if pc.ClassroomHUDCompleted then return end
    pc.ClassroomHUDCompleted=true
    GlobalHUD.SetStage(pc,StageKey,nil)
    GlobalHUD.Important(pc,Config.CompletionTitle,Config.CompletionBody,Config.CompletionDisplaySeconds)
end

-- 开始跟踪教室进度，控制器拥有本地定时器。
function Classroom.Begin(pc)
    if pc~=UGCGameSystem.GetLocalPlayerController() or pc.ClassroomHUDTimer then return end
    refresh(pc)
    pc.ClassroomHUDTimer=UGCTimerUtility.CreateLuaTimer(0.1,function() refresh(pc) end,true,'EscapeX.ClassroomHUD')
end

-- 停止教室进度跟踪，并从全局 HUD 清除该阶段。
function Classroom.End(pc)
    if pc.ClassroomHUDTimer then UGCTimerUtility.RemoveLuaTimer(pc.ClassroomHUDTimer) end
    pc.ClassroomHUDTimer=nil
    pc.ClassroomHUDCount=nil
    pc.ClassroomHUDHintUntil=nil
    pc.ClassroomHUDCompleted=nil
    GlobalHUD.SetStage(pc,StageKey,nil)
end

return Classroom
