-- 每个本地 Pawn 独立持有状态。外部只通过这些接口改目标，表现模块在下一个 Tick 应用。
local Controller = {}
local G = UGCGameSystem
local Fog = UGCGameSystem.UGCRequire('Script.Common.Flashlight.TestFog')

-- 文件内使用。只操作已经挂载的本地手电，重复调用不触发刷新。
function Controller.Change(pawn,key,value)
    if G.IsServer() then return false end
    local c=pawn and pawn.FlashlightState
    if not c then return false end
    if c[key]~=value then
        c[key]=value
        c.bChanged=true
    end
    return true
end

function Controller.GridSize(value)
    return math.min(6,math.max(2,math.floor((value or 3)+.5)))
end

function Controller.SetRayGridSize(pawn,value)
    return Controller.Change(pawn,"gridSize",Controller.GridSize(value))
end

function Controller.SetStillGridSize(pawn,value)
    return Controller.Change(pawn,"stillGridSize",Controller.GridSize(value))
end

function Controller.SetAdaptiveSampling(pawn,bEnabled)
    return Controller.Change(pawn,"bAdaptive",bEnabled==true)
end

function Controller.SetSurfaceSlack(pawn,bEnabled)
    return Controller.Change(pawn,"bSurfaceSlack",bEnabled==true)
end

function Controller.SetSkyRevealEnabled(pawn,bEnabled)
    return Controller.Change(pawn,"bRevealSky",bEnabled==true)
end

-- 远端角色只读取光束参数，不能挂载本机的控制器或屏幕遮罩。
function Controller.BeamConfig(component, c)
    -- 蓝图直接填值也要遵循调试面板的安全范围，避免零锥角和负亮度。
    c.range = math.max(50, math.min(10000, component.LampRangeCm))
    c.cone = math.tan(math.rad(math.max(2, math.min(60, component.LampHalfAngle))))
    c.intensity = math.max(0, math.min(10, component.LampIntensity))
    c.beamOrigin = component.LampBeamOrigin
    c.beamOpacity = math.max(0, math.min(1, component.LampBeamOpacity))
    c.socket = component.LampSocket and tostring(component.LampSocket):match("^%s*(.-)%s*$")
    c.socketOffsetZ = component.LampSocketOffsetZCm or 0
    c.forward, c.right, c.height = component.LampOffsetX, component.LampOffsetY, component.LampOffsetZ
    return c
end

function Controller.Attach(pawn,component)
    if G.IsServer() or pawn~=G.GetLocalPlayerPawn() then return end
    local skyAngle=math.max(1,math.min(80,component.LampSkyOuterAngle or 30))
    local clearAngle=math.max(0,math.min(skyAngle-.1,component.LampSkyClearAngle or 15))
    local c={
        bEnabled=component.bLampEnabled,bBeam=component.bLampBeam,bMask=component.bLampMask,bChanged=true,
        bDistanceFade=component.bLampDistanceFade==true,
        bFilterUnmarked = component.bLampFilterUnmarked == true,
        gridSize=Controller.GridSize(component.LampGridSize),
        stillGridSize=Controller.GridSize(component.LampStillGridSize or 6),
        bSurfaceSlack=true,
        bAdaptive=component.bLampRefineRays~=false,bRevealSky=component.bLampRevealSky==true,
        skyTangent=math.tan(math.rad(skyAngle)),
        skyRatio=math.tan(math.rad(clearAngle))/math.tan(math.rad(skyAngle)),
        skyMinPitch=math.max(1,math.min(90,component.LampSkyPitchStart or 45)),
        skyInterval=math.max(.05,component.LampSkyCheckInterval or .2),
        skyFade=math.max(0,component.LampSkyFadeSeconds or .3),
        bTestFog=component.bLampTestFog==true and Fog.Available(),
        bLimit=component.bLampClampPitch,up=component.LampUpLimit,down=component.LampDownLimit,
        bFollow=component.bLampFollowAim,
        fadeIn=component.LampFadeIn,fadeOut=component.LampFadeOut,weight=1,target=1,
    }
    Controller.BeamConfig(component,c)
    c.rate=1/math.max(1,math.min(120,component.LampUpdateHz))
    c.refineLimit=math.max(1,math.min(16,component.LampRefineBudget))
    c.refineMs=math.max(0,component.LampBudgetMs)
    pawn.FlashlightState=c
    Controller.SetMaskConfig(pawn,{
        innerAlpha=component.LampInnerAlpha,outerAlpha=component.LampOuterAlpha,
        innerRadius=component.LampInnerRadius,outerRadius=component.LampOuterRadius,
    })
    return c
end

function Controller.Detach(pawn,c)
    if pawn and UE.IsValid(pawn) and pawn.FlashlightState==c then pawn.FlashlightState=nil end
end

function Controller.IsEnabled(pawn)
    return pawn and pawn.FlashlightState and pawn.FlashlightState.bEnabled or false
end

function Controller.IsMaskEnabled(pawn)
    return pawn and pawn.FlashlightState and pawn.FlashlightState.bMask or false
end

function Controller.SetEnabled(pawn,bEnabled)
    return Controller.Change(pawn,"bEnabled",bEnabled==true)
end

function Controller.SetDistanceFadeEnabled(pawn,bEnabled)
    return Controller.Change(pawn,"bDistanceFade",bEnabled==true)
end

function Controller.SetTestFogEnabled(pawn,bEnabled)
    if not Fog.Available() then return false end
    return Controller.Change(pawn,"bTestFog",bEnabled==true)
end

function Controller.SetBeamEnabled(pawn,bEnabled)
    return Controller.Change(pawn,"bBeam",bEnabled==true)
end

function Controller.SetMaskEnabled(pawn,bEnabled)
    return Controller.Change(pawn,"bMask",bEnabled==true)
end

function Controller.SetFollowAim(pawn,bEnabled)
    return Controller.Change(pawn,"bFollow",bEnabled==true)
end

function Controller.SetPitchLimited(pawn,bEnabled)
    return Controller.Change(pawn,"bLimit",bEnabled==true)
end

function Controller.SetIntensity(pawn,value)
    return Controller.Change(pawn,"intensity",math.max(0,math.min(value,10)))
end

-- 半径按视口短边，外围至少和中心一样暗。只更新传入字段。
function Controller.SetMaskConfig(pawn,options)
    if G.IsServer() then return false end
    local c=pawn and pawn.FlashlightState
    if not c then return false end
    c.outerRadius=math.max(.01,math.min(2,options.outerRadius or c.outerRadius))
    c.innerRadius=math.max(0,math.min(c.outerRadius,options.innerRadius or c.innerRadius))
    c.outerAlpha=math.max(0,math.min(1,options.outerAlpha or c.outerAlpha))
    c.innerAlpha=math.max(0,math.min(c.outerAlpha,options.innerAlpha or c.innerAlpha))
    c.bChanged=true
    return true
end

function Controller.FadeEnvironment(pawn,weight,seconds)
    if G.IsServer() then return false end
    local c=pawn and pawn.FlashlightState
    if not c then return false end
    c.target=math.max(0,math.min(weight,1))
    c.duration=seconds or (c.target>c.weight and c.fadeIn or c.fadeOut)
    c.elapsed,c.start=0,c.weight
    if c.duration<=0 then c.weight=c.target end
    c.bChanged=true
    return true
end

function Controller.UpdateFade(c,dt)
    if c.weight==c.target then return end
    c.elapsed=c.elapsed+dt
    if c.elapsed>=c.duration then
        c.weight=c.target
        return
    end
    local t=c.elapsed/c.duration
    c.weight=c.start+(c.target-c.start)*t*t*(3-2*t)
end

return Controller
