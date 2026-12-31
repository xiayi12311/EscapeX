---@class BP_GirlBagPickup_C:AActor
---@field BagMesh UStaticMeshComponent
---@field CutsceneSequence ULevelSequence
local GymChase = UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')
local UI = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.InteractionConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local HoldSeconds = 1.5
local Bag = {BagTaken=false}

local function valid(o)
    return o~=nil and KismetSystemLibrary.IsValid(o)
end

local function inRange(bag,pawn)
    if not valid(pawn) or bag.BagTaken then return false end
    local gs=UGCGameSystem.GetGameState()
    local phase=valid(gs) and gs.GymChaseProgress and gs.GymChaseProgress.Phase
    if phase~='Idle' and phase~='Active' then return false end
    local a,b=bag:K2_GetActorLocation(),pawn:K2_GetActorLocation()
    return (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2<=220^2
end

function Bag:GetReplicatedProperties() return 'BagTaken' end

function Bag:OnRep_BagTaken()
    if valid(self.BagMesh) then self.BagMesh:SetVisibility(not self.BagTaken,true) end
    if self.BagTaken and valid(self.PickupUI) then self.PickupUI:SetVisibility(ESlateVisibility.Collapsed) end
    -- 档案袋在运行时被取走时定位播放纸袋抽走声（S_Bag），跳过迟加入客户端首次初始同步。
    if self.BagTaken and self.BagReadyForSfx and not self.BagSfxPlayed then
        self.BagSfxPlayed = true
        Sfx.PlayAtLocation(self, 'S_Bag', self:K2_GetActorLocation())
    end
end

function Bag:TryPickup(pc)
    if not self:HasAuthority() or self.BagTaken then return end
    local key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)
    if type(key)~='number' or key<0 or not UGCPlayerStateSystem.IsAlive(key) or UGCPlayerStateSystem.IsExit(key) then return end
    if not inRange(self,UGCGameSystem.GetPlayerPawnByPlayerKey(key)) then return end
    if GymChase.Enter(self) then
        self.BagTaken=true
        self:OnRep_BagTaken()
        self:ForceNetUpdate()
    end
end

function Bag:ReceiveBeginPlay()
    Bag.SuperClass.ReceiveBeginPlay(self)
    if self:HasAuthority() then
        UGCGameSystem.GetGameState().GirlBagPickup=self
        return
    end
    self:OnRep_BagTaken()
    self.BagReadyForSfx = true
    if self.BagTaken then return end
    UGCWidgetUtility.CreateWidgetAsync(UI.WidgetClassPath,function(widget)
        if not valid(widget) then return end
        if not valid(self) or self.Ended or self.BagTaken then
            UGCWidgetUtility.DestroyWidget(widget)
            return
        end
        self.PickupUI=widget
        widget:SetVisibility(ESlateVisibility.Collapsed)
        widget:AddToViewport(20)
        widget:HideProgressVisuals()
        local button=widget.WBP_Interact_Left
        button:Configure(widget,'拾取')
        local hold
        local function reset()
            hold=nil
            button:SetProgress(0)
            button:SetProgressVisible(false)
        end
        local function update()
            if not valid(self) or self.Ended or not valid(widget) then return end
            local pc=UGCGameSystem.GetLocalPlayerController()
            local pawn=UGCGameSystem.GetLocalPlayerPawn()
            local show=valid(pc) and inRange(self,pawn)
            if show then show=widget:SetWorldAnchor(pc,self.BagMesh:K2_GetComponentLocation()) end
            if hold and (not show or pawn~=hold.pawn or pc~=hold.pc) then reset() end
            widget:SetButtonVisible(show==true)
            widget:SetVisibility(show and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Collapsed)
            if not hold then return end
            local elapsed=KismetSystemLibrary.GetGameTimeInSeconds(pc)-hold.started
            local progress=math.min(1,math.max(0,elapsed/HoldSeconds))
            button:SetProgress(progress)
            button:SetProgressVisible(true)
            if progress>=1 and not hold.sent then
                hold.sent=true
                UnrealNetwork.CallUnrealRPC(pc,pc,'ServerPickupGirlBag')
            end
        end
        widget:SetRequestHandler(function()
            if hold or self.Ended then return end
            local pc=UGCGameSystem.GetLocalPlayerController()
            local pawn=UGCGameSystem.GetLocalPlayerPawn()
            if not valid(pc) or not inRange(self,pawn) then return end
            hold={pc=pc,pawn=pawn,started=KismetSystemLibrary.GetGameTimeInSeconds(pc)}
            update()
        end,function()
            if not hold or self.Ended then return end
            -- 松手时再算一次，避免按满后在下一次刷新前松手漏判。
            update()
            reset()
        end)
        self.FocusTimer=UGCTimerUtility.CreateLuaTimer(1/30,update,true)
        update()
    end)
end

function Bag:ReceiveEndPlay(reason)
    self.Ended=true
    if self.FocusTimer then UGCTimerUtility.RemoveLuaTimer(self.FocusTimer) end
    if valid(self.PickupUI) then UGCWidgetUtility.DestroyWidget(self.PickupUI) end
    local gs=UGCGameSystem.GetGameState()
    if valid(gs) and gs.GirlBagPickup==self then gs.GirlBagPickup=nil end
    Bag.SuperClass.ReceiveEndPlay(self,reason)
end

return Bag
