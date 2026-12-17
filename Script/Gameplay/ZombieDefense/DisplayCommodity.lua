-- 许可沿用所属项目。本模块让准星交互和服务端结算使用同一展示点类型与距离规则。
local Display = {
    ClassPath = 'Asset/Blueprint/ZombieSurvival/Points/BP_DisplayCommodity.BP_DisplayCommodity_C',
    WidgetPath = 'Asset/UI/Shop/WBP_DisplayCommodity.WBP_DisplayCommodity_C',
    MaxRange = 1200,
    -- 和平主 HUD 使用自己的槽位，显示顺序由同一槽位内的层级决定。
    MainUISlot = 'UI.UISlot.MainUISlot_High',
    SlotZOrder = 50,
}

local class

-- 判断可选对象是否仍可用于本局交互。
function Display.Valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 判断射线命中的 Actor 是否为本功能创建的展示点。
function Display.IsPoint(actor)
    if not Display.Valid(actor) then return false end
    if not class then
        class = assert(UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Display.ClassPath)),
            '[DisplayCommodity] missing point class')
    end
    return UE.IsA(actor, class)
end

-- 以查询盒中心为交互位置，统一客户端识别和服务端购买距离。
function Display.InRange(point, pawn)
    if not Display.Valid(pawn) or not Display.Valid(point.InteractionPoint) then return false end
    local range = math.min(point.InteractionRange, Display.MaxRange)
    if range <= 0 then return false end
    local a = point.InteractionPoint:K2_GetComponentLocation()
    local b = pawn:K2_GetActorLocation()
    return (a.X-b.X)^2 + (a.Y-b.Y)^2 + (a.Z-b.Z)^2 <= range^2
end

-- 判断服务器角色视点到展示点是否有墙体或其他交互物挡住。
function Display.IsReachable(pc, point, pawn)
    if not Display.InRange(point,pawn) then return false end
    local origin = pawn:K2_GetActorLocation()
    origin.Z = origin.Z + pawn.BaseEyeHeight
    local target = point.InteractionPoint:K2_GetComponentLocation()
    local hits = {}
    KismetSystemLibrary.LineTraceMultiForObjects(pc,origin,target,{0,1},false,{pawn},0,hits,true,
        {R=1,G=0,B=0,A=1},{R=0,G=1,B=0,A=1},0)
    for _, hit in ipairs(hits) do
        local actor = hit.Actor and hit.Actor:Get()
        if Display.Valid(actor) then return actor == point end
    end
    return false
end

return Display
