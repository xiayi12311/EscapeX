-- 普通班主任的脚步声按客户端实际移动距离触发，纯 Lua 接管为新 S_Heel 硬底鞋音效。
local SfxConfig = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local Footsteps={}
local SampleInterval=0.05
local StopGraceSeconds=0.24
local MinMovement=0.8
local FirstStepProgress=0.5

local function reset(state,position,now)
    state.Position=position
    state.LastMovementAt=now
    state.Progress=FirstStepProgress
    state.StepIndex=0
end

local function sample(actor,state)
    local position=actor:K2_GetActorLocation()
    local now=KismetSystemLibrary.GetGameTimeInSeconds(actor)
    local previous=state.Position
    state.Position=position
    local dx,dy=position.X-previous.X,position.Y-previous.Y
    local distance=math.sqrt(dx*dx+dy*dy)
    if not actor.CharacterMovement:IsMovingOnGround() then
        reset(state,position,now)
        return
    end
    if distance<MinMovement then
        -- 模拟代理有时隔两次采样才收到一次位移，留出短暂停顿再重置节奏。
        if now-state.LastMovementAt>=StopGraceSeconds then reset(state,position,now) end
        return
    end
    local movementTime=math.max(SampleInterval,now-state.LastMovementAt)
    state.LastMovementAt=now
    if distance>math.max(state.RunDistance*2,state.RunSpeed*movementTime*2) then
        -- 传送或大幅位置校正不计为脚步。
        reset(state,position,now)
        return
    end
    local speed=distance/movementTime
    local sprint=math.max(0,math.min(1,(speed-state.WalkSpeed)/(state.RunSpeed-state.WalkSpeed)))
    local baseStride=state.WalkDistance+(state.RunDistance-state.WalkDistance)*sprint
    -- 按两重一轻三步周期微调步距系数，模拟班主任巡逻硬底鞋停顿节奏。
    local pattern=SfxConfig.Monitor and SfxConfig.Monitor.HeelStridePattern or {0.92,0.92,1.16}
    local ratio=pattern[(state.StepIndex % #pattern) + 1] or 1
    local stride=math.max(20, baseStride * ratio)
    state.Progress=state.Progress+distance/stride
    if state.Progress<1 then return end
    -- 掉帧或网络集中更新时，每次采样最多播放一步。
    state.Progress=state.Progress%1
    state.StepIndex=(state.StepIndex or 0) + 1
    local floor={X=position.X,Y=position.Y,Z=position.Z-actor.CapsuleComponent:GetScaledCapsuleHalfHeight()}
    Sfx.PlayAtLocation(actor, 'S_Heel', floor, actor:K2_GetActorRotation())
end

function Footsteps.Begin(actor)
    if actor.HTFootstepState then return end
    -- 提前加载 S_Heel 接管蓝图原有脚步音，不改动 TheHeadTeacher.uasset 资产。
    local sound=Sfx.LoadEvent('S_Heel') or actor.HTFootstepSound
    if not sound or not KismetSystemLibrary.IsValid(sound) then return end
    local walk,run=actor.HTFootstepWalkDistance,actor.HTFootstepRunDistance
    if walk<=0 or run<=0 then
        ugcprint('[HeadTeacher] Invalid footstep distances on '..KismetSystemLibrary.GetObjectName(actor))
        return
    end
    local walkSpeed=math.max(1,actor.HTPatrolSpeed)
    local runSpeed=math.max(walkSpeed+1,actor.HTChaseSpeed)
    local state={Sound=sound,WalkDistance=walk,RunDistance=run,WalkSpeed=walkSpeed,RunSpeed=runSpeed}
    reset(state,actor:K2_GetActorLocation(),KismetSystemLibrary.GetGameTimeInSeconds(actor))
    actor.HTFootstepState=state
    state.Timer=UGCTimerUtility.CreateLuaTimer(SampleInterval,function()
        if KismetSystemLibrary.IsValid(actor) and actor.HTFootstepState==state then
            sample(actor,state)
        end
    end,true,'EscapeX.HeadTeacher.Footsteps')
end

function Footsteps.End(actor)
    local state=actor.HTFootstepState
    actor.HTFootstepState=nil
    if state and state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer) end
end

return Footsteps

