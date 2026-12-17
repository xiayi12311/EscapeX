-- Server-owned perspective setup for player login and respawn.
-- 默认第三人称：服务端在进局和重生时关闭第一人称，客户端不做第三人称锁定。
local M={}
local timers={}

function M.Cancel(controller)
    local timer=timers[controller]
    if timer then UGCTimerUtility.RemoveLuaTimer(timer); timers[controller]=nil end
end

function M.Schedule(controller)
    if not (controller and KismetSystemLibrary.IsValid(controller)) then
        ugcprint('[Perspective] invalid controller; cannot set perspective')
        return
    end
    M.Cancel(controller)
    local attempts=0
    timers[controller]=UGCTimerUtility.CreateLuaTimer(0.2,function()
        if not KismetSystemLibrary.IsValid(controller) then M.Cancel(controller); return end
        attempts=attempts+1
        local pawn=UGCGameSystem.GetPlayerPawnByPlayerController(controller)
        if pawn and KismetSystemLibrary.IsValid(pawn) then
            M.Cancel(controller)
            local ok=UGCPlayerPawnSystem.SetIsFPP(pawn,false,true)
            ugcprint('[Perspective] set third person player='..tostring(controller.PlayerKey)..' accepted='..tostring(ok))
        elseif attempts>=50 then
            M.Cancel(controller)
            ugcprint('[Perspective] player pawn unavailable after 10 seconds; perspective not set')
        end
    end,true,'EscapeX.FirstPerson.'..tostring(controller.PlayerKey))
end

function M.Shutdown()
    for controller in pairs(timers) do M.Cancel(controller) end
end

return M
