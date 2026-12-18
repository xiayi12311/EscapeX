-- 课桌蓝图 Lua 入口。服务端通过 DeskSearchService 管理开桌，
-- 客户端把同步状态交给 DeskPresentation 播放动画和音效，并更新交互焦点。
---@class BP_SearchableDesk_C:ActivityBaseActor
---@field DeskContentFlightSequence UActorSequenceComponent
---@field DeskContentMotion USceneComponent
---@field DeskContent UStaticMeshComponent
---@field DeskOpenSequence UActorSequenceComponent
---@field DeskOpenSound UAkAudioEvent
---@field InteractionAnchor USceneComponent
---@field SearchClick UClickActorComponentBase
---@field SearchArea USphereComponent
---@field Drawer UStaticMeshComponent
---@field DeskBody UStaticMeshComponent
---@field DeskRoot USceneComponent
---@field DefaultSceneRoot USceneComponent
---@field DeskSearchDuration float
---@field DeskInteractRadius float
---@field DeskCancelRadius float
---@field DeskOpenDuration float
---@field DeskRevealOffset float
---@field DeskOutcomePool FString
---@field DeskRequireStanding bool
--Edit Below--
local Service=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskSearchService')
local Presentation=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskPresentation')
local Focus=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskFocusPresentation')
local Desk={DeskState={State='Closed',ResetVersion=0,InteractionId=0}}

-- 向客户端同步课桌的完整搜索与开合状态。
function Desk:GetReplicatedProperties() return 'DeskState' end

-- 服务端注册课桌，客户端初始化表现。
function Desk:ReceiveBeginPlay()
    Desk.SuperClass.ReceiveBeginPlay(self)
    if self.SearchArea then self.SearchArea:SetSphereRadius(self.DeskInteractRadius or 180,true) end
    if self:HasAuthority() then
        self.DeskRegisterTimer=UGCTimerUtility.CreateLuaTimer(0.1,function()
            if not KismetSystemLibrary.IsValid(self) then return end
            local gm=UGCGameSystem.GetGameMode()
            if gm and gm.DeskSearchManager then
                local id=KismetSystemLibrary.GetObjectName(self)
                local ok,reason=Service.Register(gm,self,id,{SearchDuration=self.DeskSearchDuration,
                    InteractRadius=self.DeskInteractRadius,CancelRadius=self.DeskCancelRadius,
                    OpenDuration=self.DeskOpenDuration,RevealOffset=self.DeskRevealOffset,
                    OutcomePoolId=self.DeskOutcomePool})
                if not ok then ugcprint('[DeskSearch] register failed '..tostring(reason)) end
                UGCTimerUtility.RemoveLuaTimer(self.DeskRegisterTimer)
                self.DeskRegisterTimer=nil
            end
        end,true)
    else
        Presentation.Begin(self)
    end
end

-- 禁用蓝图旧点击入口，搜索由统一交互组件发起。
function Desk:CheckDeskSearchNative(Click_Param)
    return false
end

-- 保留旧按钮的空回调以兼容蓝图绑定。
function Desk:OnClickDeskSearch(Click_Param)
end

-- 新状态到达时同步课桌表现和搜索交互焦点。
function Desk:OnRep_DeskState()
    if not self:HasAuthority() then
        Presentation.Apply(self,self.DeskState)
        -- 搜索取消或结束时，也要清掉焦点层的当前搜索标记。
        Focus.DeskChanged(self,self.DeskState)
    end
end

-- 清理注册、计时器和本地交互状态。
function Desk:ReceiveEndPlay(Reason)
    if self.DeskRegisterTimer then UGCTimerUtility.RemoveLuaTimer(self.DeskRegisterTimer) end
    if self:HasAuthority() then
        Service.Unregister(UGCGameSystem.GetGameMode(),self)
    else
        Presentation.End(self)
        Focus.DeskRemoved(self)
    end
    Desk.SuperClass.ReceiveEndPlay(self,Reason)
end

return Desk
