local Guard = UGCGameSystem.UGCRequire('Script.utils.AutoPickGuard')
local Inventory = UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.Inventory')
local Pickup = {}

function Pickup.Bind(state)
    if state:HasAuthority() then return end
    state.UGCAutoPickupItemDelegate:Bind(Pickup.Check, state)
end

function Pickup.Clear(state)
    if state.InventoryPickupBackpack and UE.IsValid(state.InventoryPickupBackpack) then
        state.InventoryPickupBackpack.ItemAddDelegateV2:Remove(Pickup.OnItemAdded, state)
    end
    state.InventoryPickupBackpack = nil
end

function Pickup.OnItemAdded(state, define)
    Guard.Release(define.TypeSpecificID)
end

function Pickup.Check(state, define)
    local pc = UGCGameSystem.GetLocalPlayerController()
    if not pc then return {bAutoPick=false,bOverride=false} end
    local itemId = define.TypeSpecificID
    local component = Inventory.GetComponent(pc)
    if not component then return {bAutoPick=false,bOverride=false} end
    if state.InventoryPickupBackpack ~= component then
        Pickup.Clear(state)
        component.ItemAddDelegateV2:Add(Pickup.OnItemAdded, state)
        state.InventoryPickupBackpack = component
    end
    if Guard.IsBlocked(itemId) then return {bAutoPick=false,bOverride=true} end
    if component:HasStackRoom(pc, itemId) then return {bAutoPick=true,bOverride=true} end
    local playerState = UGCGameSystem.GetPlayerStateByPlayerController(pc)
    if not playerState then return {bAutoPick=false,bOverride=false} end
    local hasCell = UGCBackpackSystemV2.GetCellItemCount(pc) < UGCBackpackSystemV2.GetCellCapacity(pc)
    return {bAutoPick=hasCell and component:GetAcceptableCount(pc,playerState,itemId)>0,bOverride=true}
end

return Pickup
