-- 许可沿用项目。局内拾取由玩家主动触发，地面掉落物不受背包余量或默认拾取偏好影响。
local Pickup = {}

-- 统一拒绝引擎的自动拾取请求，保留手动拾取、脚本发放和购买发货入口。
function Pickup.Check()
    return {bAutoPick=false, bOverride=true}
end

-- 绑定拥有本地玩家的世界；专用服务端没有自动拾取 UI。
function Pickup.Bind(state)
    if KismetSystemLibrary.IsDedicatedServer(state) then return end
    state.UGCAutoPickupItemDelegate:Bind(Pickup.Check, state)
end

return Pickup
