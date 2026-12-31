---@class UGCPlayerController_C
---@field StartSequenceEnabled bool
---@field StartSequencePath FString
---@field StartSequencePlayRate float
---@field StartSequenceRestoreState bool
---@field StartSequenceFreezePlayers bool
-- 管理玩家交互请求和本地界面生命周期。课桌由 DeskSearchService 结算，
-- 陈列物和实际入包奖励通过 GlobalHUD 展示。
--Edit Below--
local DeskSearch=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskSearchService')
local DeskOutcomes=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.DeskOutcomeConfig')
local InventoryHUD=UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryHUD')
local InventoryActions=UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.InventoryActions')
local InventoryWeapons=UGCGameSystem.UGCRequire('Script.utils.HospitalWeaponBar')
local GlobalHUD=UGCGameSystem.UGCRequire('Script.UI.GlobalHUD.HUD')
local Capture=UGCGameSystem.UGCRequire('Script.Gameplay.Capture.CaptureService')
local Focus=UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskFocusPresentation')
local ClassroomHUD=UGCGameSystem.UGCRequire('Script.Gameplay.Desk.ClassroomSearchHUD')
local GymStage=UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymStage')
local Class2Gym=UGCGameSystem.UGCRequire('Script.Gameplay.Gym.Class2Gym')
local GymChase=UGCGameSystem.UGCRequire('Script.Gameplay.Gym.GymChase')
local StartSequence=UGCGameSystem.UGCRequire('Script.Gameplay.StartSequence')
local OpeningGuide=UGCGameSystem.UGCRequire('Script.Gameplay.OpeningGuide')
local PushPullConfig=UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullConfig')
local PushPullService=UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullService')
local PushPullFocus=UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullFocusPresentation')
local PushPullPresentation=UGCGameSystem.UGCRequire('Script.Gameplay.PushPull.PushPullPresentation')
local ZombieStartFocus=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseStartFocus')
local ZombieStart=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseStartInteraction')
local ZombieBoard=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBoardInteraction')
local ZombieBoardFocus=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBoardFocus')
local ZombieWaveHUD=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseWaveHUD')
local Shop = UGCGameSystem.UGCRequire('Script.utils.HospitalShopService')
local ShopPresentation = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseShopPresentation')
local BossBreakAim=UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.BossBreakAim')
local PaidRevive = UGCGameSystem.UGCRequire('Script.Gameplay.Revive.PaidRevive')
local PaidReviveView = UGCGameSystem.UGCRequire('Script.Gameplay.Revive.PaidReviveView')
local GroundRouteView = UGCGameSystem.UGCRequire('Script.Gameplay.Route.GroundRouteView')
local GuideHighlightView = UGCGameSystem.UGCRequire('Script.Gameplay.Guide.GuideHighlightView')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local BgmService = UGCGameSystem.UGCRequire('Script.Gameplay.BGM.BgmService')
local SfxConfig = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local SfxMonitor = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxMonitor')
local EndingClient = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingClient')
local EndingService = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingService')
local PlayerController={GroundGuidePoints={}}

-- 注册同步给本地客户端的地面引导折线点，断线重连后可自动恢复当前路径。
function PlayerController:GetReplicatedProperties()
    return 'GroundGuidePoints'
end

-- 服务端更新路径后立即刷新本地流动箭头，避免等待下一次绘制周期。
function PlayerController:OnRep_GroundGuidePoints()
    if self == UGCGameSystem.GetLocalPlayerController() then
        GroundRouteView.Refresh(self)
    end
end

-- The controller is the stable local-session owner: pawns are replaced on respawn, so the
-- focus layer is armed here and follows pawn identity changes (see DeskFocusPresentation
-- Monitor comment for the measured pawn-hook failure).
function PlayerController:ReceiveBeginPlay()
    PlayerController.SuperClass.ReceiveBeginPlay(self)
    GlobalHUD.Begin(self)
    InventoryHUD.Begin(self)
    Focus.Monitor()
    PushPullFocus.Monitor()
    ZombieStartFocus.Begin(self)
    ZombieBoardFocus.Begin(self)
    ZombieWaveHUD.Begin(self)
    GroundRouteView.Begin(self)
    GuideHighlightView.Begin(self)
    BgmService.Begin(self)
    SfxMonitor.Begin(self)
    PushPullPresentation.Monitor()
    OpeningGuide.Play(self, StartSequence.PlayLocal)
    ClassroomHUD.Begin(self)
    GymStage.RefreshHUD(self, UGCGameSystem.GetGameState())
    Class2Gym.RefreshLocal(self, UGCGameSystem.GetGameState())
    GymChase.RefreshLocal(self, UGCGameSystem.GetGameState())
    EndingClient.RefreshFromGameState(self, UGCGameSystem.GetGameState())
end

function PlayerController:ReceiveEndPlay(reason)
    EndingClient.End(self)
    PaidReviveView.Close(self)
    InventoryHUD.End(self)
    InventoryWeapons.CancelSwitch(self)
    PushPullPresentation.StopMonitor()
    PushPullFocus.StopMonitor()
    ZombieStartFocus.End(self)
    ShopPresentation.Close(self)
    ZombieBoardFocus.End(self)
    ZombieWaveHUD.End(self)
    GroundRouteView.End(self)
    GuideHighlightView.End(self)
    BgmService.End(self)
    ClassroomHUD.End(self)
    Class2Gym.ClearLocal(self)
    GymChase.ClearLocal(self)
    GlobalHUD.End(self)
    OpeningGuide.Stop(self)
    StartSequence.StopLocal(self)
    VoiceOver.StopLocal(self)
    SfxMonitor.End(self)
    Sfx.ClearLocal(self)
    PlayerController.SuperClass.ReceiveEndPlay(self,reason)
end

-- Client requests a start through its own controller; no player key or outcome is
-- accepted from the client. The existing service validates desk registration,
-- character state, range and exclusivity on the server.
function PlayerController:ServerPickupGirlBag()
    if not self:HasAuthority() then return end
    local gs = UGCGameSystem.GetGameState()
    local bag = gs and gs.GirlBagPickup
    if bag and KismetSystemLibrary.IsValid(bag) then bag:TryPickup(self) end
end

function PlayerController:GetAvailableServerRPCs()
    return 'ServerPickupGirlBag', 'ServerRequestDeskSearch', 'ServerCancelDeskSearch', 'ServerRequestStruggle', 'ServerHoldRescue', 'ServerCancelRescue',
        'ClientRescueRefused', 'ClientSchoolTip',
        'RPC_Server_SelectHospitalWeapon', 'RPC_Server_SelectHospitalItem',
        'RPC_Server_EquipBackpackSlot', 'RPC_Server_PutItemToPropBarSlot',
        'RPC_Server_UnEquipBackpackSlot', 'RPC_Server_DropBackpackItem',
        'ServerRPC_StartSequenceFreeze', 'ServerRPC_StartSequenceRestore', 'RPC_Server_FlashlightBeam',
        'ServerRequestPushPull', 'ServerSetPushPullIntent', 'ServerReleasePushPull',
        'ClientPushPullRejected', 'ServerRequestZombieStart', 'ClientZombieStartResult',
        'ServerOpenDefenseShop', 'ClientOpenDefenseShop', 'ClientDefenseShopDenied', 'RPC_Server_RequestHospitalShopState',
        'RPC_Server_BuyCommodity', 'RPC_Server_RefreshHospitalShop', 'RPC_Server_LockHospitalShop',
        'RPC_Client_HospitalShopState', 'ServerBuyDisplayCommodity',
        'ServerRequestZombieBoard', 'ServerCompleteZombieBoard', 'ServerCancelZombieBoard', 'ClientZombieBoardResult',
        'ServerRequestZombieReward', 'ClientZombieRewardResult',
        'ServerRequestBossBreakShot', 'ServerPaidReviveChoose', 'ClientPaidReviveState', 'ClientPaidReviveBuy',
        'ClientPlayVoiceOver', 'ClientBgmChaseStopped', 'ClientPlaySfx', 'ClientStopSfx',
        'ServerEndingSelectPhotoPose', 'ClientEndingStartGroupPhoto', 'ClientEndingGroupPhotoPose',
        'ClientEndingEndGroupPhoto', 'ClientEndingShowSettlement'
end

-- 将本控制器的死亡选择交给服务器；客户端不能指定其他玩家。
function PlayerController:ServerPaidReviveChoose(sessionId, action, buyAttempt)
    if not self:HasAuthority() then return end
    PaidRevive.Choose(UGCGameSystem.GetGameMode(), self, sessionId, action, buyAttempt)
end

-- 显示服务器记录的死亡状态；界面实例由本地控制器持有。
function PlayerController:ClientPaidReviveState(sessionId, phase, deadline, price, message)
    if phase == 'Choice' then ShopPresentation.Close(self) end
    if phase == 'Choice' and type(message) == 'string' and message ~= ''
        and (message:find('不足') or message:find('不可用') or message:find('失败') or message:find('超时')) then
        Sfx.PlayLocal(self, 'S_Fail')
    end
    PaidReviveView.Receive(self, sessionId, phase, deadline, price, message)
end

-- 打开官方支付确认；不会从客户端返回支付成功。
function PlayerController:ClientPaidReviveBuy(sessionId, productId, price, buyAttempt)
    PaidReviveView.Buy(self, sessionId, productId, price, buyAttempt)
end

-- 接收服务端针对本玩家的逃跑结束通知，只影响当前客户端的追击音乐；进入安全区同步播 S_Safe。
function PlayerController:ClientBgmChaseStopped(reason)
    BgmService.NotifyChaseStopped(self, reason)
    if reason == 'safe' then
        Sfx.PlayLocal(self, 'S_Safe')
    end
end

-- 接收服务端派发的一次性或定位音效 RPC，仅在本地控制器播放。
function PlayerController:ClientPlaySfx(sfxId, mode, hasLoc, x, y, z, allowExtra)
    if self == UGCGameSystem.GetLocalPlayerController() then
        Sfx.HandleClientPlayRpc(self, sfxId, mode, hasLoc, x, y, z, allowExtra)
    end
end

-- 接收服务端停止循环音效通道的 RPC，仅在本地控制器生效。
function PlayerController:ClientStopSfx(loopKey)
    if self == UGCGameSystem.GetLocalPlayerController() then
        Sfx.HandleClientStopRpc(self, loopKey)
    end
end

function PlayerController:RPC_Server_SelectHospitalWeapon(itemType,itemId,instanceId)
    return InventoryActions.SelectWeapon(self,itemType,itemId,instanceId)
end

function PlayerController:RPC_Server_SelectHospitalItem(itemId,slot)
    return InventoryActions.SelectItem(self,itemId,slot)
end

function PlayerController:RPC_Server_EquipBackpackSlot(slot,itemType,itemId,instanceId,swapKey)
    return InventoryActions.PutInBar(self,slot,itemType,itemId,instanceId,swapKey)
end

function PlayerController:RPC_Server_PutItemToPropBarSlot(itemType,itemId,instanceId,slot,swapKey)
    return InventoryActions.PutInBar(self,slot,itemType,itemId,instanceId,swapKey)
end

function PlayerController:RPC_Server_UnEquipBackpackSlot(slot,key)
    return InventoryActions.ReturnToBag(self,slot,key)
end

function PlayerController:RPC_Server_DropBackpackItem(itemType,itemId,instanceId,count)
    return InventoryActions.Drop(self,itemType,itemId,instanceId,count)
end

function PlayerController:RPC_Client_PopupTip(text)
    if self:HasAuthority() then
        UnrealNetwork.CallUnrealRPC(self,self,'ClientSchoolTip',text)
    elseif self==UGCGameSystem.GetLocalPlayerController() then
        self:ClientSchoolTip(text)
    end
end

function PlayerController:ClientSchoolTip(text)
    if self==UGCGameSystem.GetLocalPlayerController() then GlobalHUD.Text(self,text) end
end

-- 接收服务端派发的一次性配音与字幕播报请求，避免晚加入客户端补播历史语音。
function PlayerController:ClientPlayVoiceOver(voId, serial, queueFlag)
    if self == UGCGameSystem.GetLocalPlayerController() then
        VoiceOver.PlayLocal(self, voId, serial, {Queue = queueFlag == true})
    end
end

function PlayerController:ServerRequestBossBreakShot(point, weapon, shotId, x, y, z, dx, dy, dz, cx, cy, cz)
    if not self:HasAuthority() then return end
    BossBreakAim.ResolveShot(self,point,weapon,shotId,{X=x,Y=y,Z=z},{X=dx,Y=dy,Z=dz},{X=cx,Y=cy,Z=cz})
end

function PlayerController:ServerOpenDefenseShop(point)
    if self:HasAuthority() then Shop.Open(self, point) end
end

function PlayerController:ClientOpenDefenseShop()
    if self == UGCGameSystem.GetLocalPlayerController() then ShopPresentation.Open(self) end
end

function PlayerController:ClientDefenseShopDenied(point)
    if self == UGCGameSystem.GetLocalPlayerController() then
        Sfx.PlayLocal(self, 'S_Fail')
        ZombieStartFocus.ShopDenied(point)
    end
end

-- 受理当前控制器的展示点购买请求，价格和商品编号均由服务器读取。
function PlayerController:ServerBuyDisplayCommodity(point, request)
    if self:HasAuthority() then Shop.BuyDisplay(self, point, request) end
end

-- 将购买结果交给当前本地交互视图，目标销毁时仍能给出购买反馈。
function PlayerController:ClientDisplayCommodityResult(request, message, success)
    if self == UGCGameSystem.GetLocalPlayerController() then
        Sfx.PlayLocal(self, success and 'S_Buy' or 'S_Fail')
        ZombieStartFocus.DisplayResult(request, message, success)
    end
end

function PlayerController:RPC_Server_RequestHospitalShopState()
    if self:HasAuthority() then Shop.SendState(self) end
end

function PlayerController:RPC_Server_BuyCommodity(id, request, round, wave, version)
    if self:HasAuthority() then Shop.Buy(self, id, request, round, wave, version) end
end

function PlayerController:RPC_Server_RefreshHospitalShop(request, round, wave, version)
    if self:HasAuthority() then Shop.Refresh(self, request, round, wave, version) end
end

function PlayerController:RPC_Server_LockHospitalShop(id, request, round, wave, version)
    if self:HasAuthority() then Shop.Lock(self, id, request, round, wave, version) end
end

function PlayerController:RPC_Client_HospitalShopState(state)
    if self == UGCGameSystem.GetLocalPlayerController() then
        ShopPresentation.Receive(self, state)
    end
end

function PlayerController:ServerHoldRescue(post,sessionId,sequence)
    if not self:HasAuthority() or type(sequence)~='number' or sequence<=(self.RescueLastSequence or 0) then return end
    local gm=UGCGameSystem.GetGameMode()
    self.RescueLastSequence=sequence
    local old=self.RescueHold
    if old then Capture.CancelRescue(gm,old.post,self,old.id); self.RescueHold=nil end
    local state=Capture.PrisonerOf(gm,post)
    local ok,reason=false,'SESSION_CHANGED'
    if state and state.SessionId==sessionId then ok,reason=Capture.Rescue(gm,post,self) end
    if ok then
        self.RescueHold={post=post,id=sessionId,sequence=sequence}
    else
        UnrealNetwork.CallUnrealRPC(self,self,'ClientRescueRefused',sequence,tostring(reason))
    end
end

function PlayerController:ServerCancelRescue(post,sessionId,sequence)
    if not self:HasAuthority() or type(sequence)~='number' then return end
    self.RescueLastSequence=math.max(self.RescueLastSequence or 0,sequence)
    local h=self.RescueHold
    if h and h.sequence==sequence and h.post==post and h.id==sessionId then
        Capture.CancelRescue(UGCGameSystem.GetGameMode(),post,self,sessionId)
        self.RescueHold=nil
    end
end

function PlayerController:ClientRescueRefused(sequence,reason)
    Focus.RequestRejected(sequence,reason)
end

function PlayerController:ServerRequestStruggle(post, sessionId)
    if not self:HasAuthority() or not post or not KismetSystemLibrary.IsValid(post) then return end
    local state = post.PrisonState
    if not state or state.SessionId ~= sessionId or state.State ~= 'Imprisoned' then return end
    local ok, reason = Capture.Struggle(UGCGameSystem.GetGameMode(), post, self)
    if not ok and reason ~= 'TOO_FAST' then ugcprint('[HTCapture] struggle refused '..tostring(reason)) end
end

function PlayerController:ServerRequestDeskSearch(desk, sequence)
    if not self:HasAuthority() then return end
    if type(sequence)~='number' or sequence~=math.floor(sequence) or sequence<=0
        or sequence<=(self.DeskHoldSequence or 0) or sequence<=(self.DeskCancelSequence or 0) then return end
    self.DeskHoldSequence=sequence
    self.DeskHoldActor=nil
    local ok,reason=DeskSearch.StartSearch(UGCGameSystem.GetGameMode(),desk,self)
    if ok then self.DeskHoldActor=desk end
    if not ok then
        ugcprint('[DeskSearch] request rejected '..tostring(reason))
        UnrealNetwork.CallUnrealRPC(self,self,'ClientDeskSearchRejected',sequence,tostring(reason))
    end
end

-- 把教室结算事件交给通用 HUD 的中央重要提示。
function PlayerController:ClientClassroomSearchCompleted()
    if self==UGCGameSystem.GetLocalPlayerController() then ClassroomHUD.Complete(self) end
end

-- 把服务端确认入包的奖励转为通用物品行。
-- 显示实际入包的关键物品及数量，从正式物品表取得名称和图标。
function PlayerController:ClientDeskRewardReceived(itemId,count)
    if self~=UGCGameSystem.GetLocalPlayerController() then return end
    local name=UGCItemSystemV2.GetItemNameV2(itemId)
    if not name or name=='' then
        ugcprint('[GlobalHUD] Missing reward name for item '..tostring(itemId))
        name=tostring(itemId)
    end
    local icon=UGCItemSystemV2.GetItemIconTextureV2(itemId)
    if not icon then ugcprint('[GlobalHUD] Missing reward icon for item '..tostring(itemId)) end
    GlobalHUD.Item(self,name,count,icon)
end

-- 通过数据表行显示随机物品的获得提示、剧情文字及绑定配音。
function PlayerController:ClientDeskContentFound(outcomeId)
    if self~=UGCGameSystem.GetLocalPlayerController() then return end
    local outcome=DeskOutcomes.GetOutcome(outcomeId)
    local row=outcome and outcome.ContentRow
    if not row then return end
    if type(row.Label)=='string' and row.Label~='' then
        if not row.Icon then ugcprint('[DeskSearch] Missing notification icon for '..outcomeId) end
        GlobalHUD.Item(self,row.Label,1,nil,row.Icon)
    else
        ugcprint('[DeskSearch] Missing notification label for '..outcomeId)
    end
    -- 绑定了专属配音的课桌物品（暑假作业/蜘蛛/发霉面包）由配音系统同步呈现音频与字幕，
    -- 避免原底部提示与配音字幕连续排队导致音画错位。
    local sfxId = SfxConfig.DeskContentBindings and SfxConfig.DeskContentBindings[outcomeId]
    if sfxId then
        Sfx.PlayLocal(self, sfxId)
    end
    local voId = VoiceOver.GetDeskContentVoiceId(outcomeId)
    if voId then
        VoiceOver.PlayLocal(self, voId)
    else
        GlobalHUD.Text(self,row.Tip)
    end
end

function PlayerController:ClientDeskSearchRejected(sequence,reason)
    Focus.RequestRejected(sequence,reason)
end

function PlayerController:ServerCancelDeskSearch(desk, sequence)
    if not self:HasAuthority() or type(sequence)~='number' or sequence~=math.floor(sequence) or sequence<=0 then return end
    if sequence>(self.DeskCancelSequence or 0) then self.DeskCancelSequence=sequence end
    if sequence~=self.DeskHoldSequence or desk~=self.DeskHoldActor then return end
    self.DeskHoldActor=nil
    DeskSearch.CancelPlayer(UGCGameSystem.GetGameMode(),self,'PLAYER_CANCELLED')
end

-- C2S 仅同步本人可见光束的开关。目标角色由服务端从请求者取得。
function PlayerController:RPC_Server_FlashlightBeam(bOn, senderPawn)
    if not UGCGameSystem.IsServer() then return end
    if type(bOn) ~= 'boolean' then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    -- 拒绝旧角色延迟到达的请求，客户端不能指定其他人作为目标。
    if pawn ~= senderPawn or not pawn or not UE.IsValid(pawn) then return end
    pawn.bFlashlightBeamOn = bOn and UGCGenericCharacterSystem.IsAlive(pawn)
end

function PlayerController:ServerRPC_StartSequenceFreeze()
    if not self:HasAuthority() then return end
    if self.StartSequenceFreezePlayers == false then return end
    local gm = UGCGameSystem.GetGameMode()
    StartSequence.ServerFreezePlayer(gm, self)
end

function PlayerController:ServerRPC_StartSequenceRestore()
    if not self:HasAuthority() then return end
    if self.StartSequenceFreezePlayers == false then return end
    local gm = UGCGameSystem.GetGameMode()
    StartSequence.ServerRestorePlayer(gm, self)
end

local function validSequence(sequence)
    return type(sequence) == 'number' and sequence == math.floor(sequence) and sequence > 0
end

local function acceptSequence(self, sequence)
    if not validSequence(sequence) or sequence <= (self.PushPullRequestSequence or 0) then
        return false
    end
    self.PushPullRequestSequence = sequence
    return true
end

function PlayerController:ServerRequestPushPull(crate, sequence)
    if not self:HasAuthority() then return end
    if not acceptSequence(self, sequence) then
        if validSequence(sequence) then
            UnrealNetwork.CallUnrealRPC(self, self, 'ClientPushPullRejected', sequence, 'STALE_REQUEST')
        end
        return
    end
    local ok, reason = PushPullService.RequestEntry(UGCGameSystem.GetGameMode(), crate, self)
    if not ok then
        ugcprint('[PushPull] entry rejected player=' .. tostring(UGCGameSystem.GetPlayerKeyByPlayerController(self))
            .. ' reason=' .. tostring(reason))
        UnrealNetwork.CallUnrealRPC(self, self, 'ClientPushPullRejected', sequence, tostring(reason))
    end
end

function PlayerController:ServerSetPushPullIntent(crate, sessionId, intent, sequence)
    if not self:HasAuthority() then return end
    if not acceptSequence(self, sequence) then return end
    local now = UGCGameSystem.GetTimeSeconds(self)
    local minimum = 1 / PushPullConfig.Input.MaxRpcRate
    local last = self.PushPullLastIntentAt
    if type(now) ~= 'number' or (last and now - last < minimum) then
        return
    end
    self.PushPullLastIntentAt = now
    local ok, reason = PushPullService.SetIntent(UGCGameSystem.GetGameMode(), crate, self, sessionId, intent)
    if not ok and reason ~= 'PLAYER_UNAVAILABLE' then
        ugcprint('[PushPull] intent rejected reason=' .. tostring(reason))
    end
end

function PlayerController:ServerReleasePushPull(crate, sessionId, sequence)
    if not self:HasAuthority() then return end
    if not acceptSequence(self, sequence) then return end
    local ok, reason = PushPullService.Release(UGCGameSystem.GetGameMode(), crate, self, sessionId)
    if not ok then
        ugcprint('[PushPull] release rejected reason=' .. tostring(reason))
    end
end


function PlayerController:ServerRequestZombieStart(point, sequence)
    if not self:HasAuthority() or not validSequence(sequence)
        or sequence <= (self.ZombieStartSequence or 0) then return end
    self.ZombieStartSequence = sequence
    local ok, reason = ZombieStart.Request(self, point)
    UnrealNetwork.CallUnrealRPC(self, self, 'ClientZombieStartResult', sequence, ok, ZombieStart.ErrorText(reason))
end

function PlayerController:ClientZombieStartResult(sequence, ok, reason)
    if self == UGCGameSystem.GetLocalPlayerController() and not ok then
        Sfx.PlayLocal(self, 'S_Fail')
    end
    ZombieStartFocus.Result(sequence, ok, reason)
end

-- 处理与当前局次绑定的拾取请求。旧序号不能重放之前的请求。
function PlayerController:ServerRequestZombieReward(point, runId, sequence)
    if not self:HasAuthority() or not validSequence(sequence)
        or sequence <= (self.ZombieRewardSequence or 0) then return end
    self.ZombieRewardSequence = sequence
    local ok, reason = ZombieStart.RequestReward(self, point, runId)
    UnrealNetwork.CallUnrealRPC(self, self, 'ClientZombieRewardResult', sequence, ok, ZombieStart.ErrorText(reason))
end

-- 交给当前客户端交互层消费对应序号的回应。
function PlayerController:ClientZombieRewardResult(sequence, ok, message)
    if self == UGCGameSystem.GetLocalPlayerController() then
        if ok then
            Sfx.PlayLocal(self, 'S_Equip')
            Sfx.PlayLocal(self, 'S_Fuel')
        else
            Sfx.PlayLocal(self, 'S_Fail')
        end
    end
    ZombieStartFocus.RewardResult(sequence, ok, message)
end

-- 转发本次按住操作的预约结果，旧序号无法重新占用板槽。
function PlayerController:ServerRequestZombieBoard(point, sequence)
    if not self:HasAuthority() or not validSequence(sequence)
        or sequence <= (self.ZombieBoardSequence or 0) then return end
    self.ZombieBoardSequence = sequence
    local ok, reason = ZombieBoard.RequestInstall(self, point)
    UnrealNetwork.CallUnrealRPC(self, self, 'ClientZombieBoardResult', sequence, ok, false,
        ok and '' or ZombieBoard.ErrorText(reason), 0)
end

-- 提交当前预约；服务端读条未到时把剩余秒数返回给原发起者。
function PlayerController:ServerCompleteZombieBoard(point, sequence)
    if not self:HasAuthority() or not validSequence(sequence) or sequence ~= self.ZombieBoardSequence then return end
    local ok, reason, retryAfter = ZombieBoard.CompleteInstall(self, point)
    UnrealNetwork.CallUnrealRPC(self, self, 'ClientZombieBoardResult', sequence, ok, true,
        (ok or retryAfter) and '' or ZombieBoard.ErrorText(reason), retryAfter or 0)
end

function PlayerController:ServerCancelZombieBoard(sequence)
    if not self:HasAuthority() or not validSequence(sequence)
        or sequence <= (self.ZombieBoardSequence or 0) then return end
    self.ZombieBoardSequence = sequence
    ZombieBoard.CancelInstall(self)
end

-- 将服务端预约或结算反馈交给本地封窗交互。
function PlayerController:ClientZombieBoardResult(sequence, ok, completed, message, retryAfter)
    if self == UGCGameSystem.GetLocalPlayerController() and not ok and (retryAfter or 0) <= 0 then
        Sfx.PlayLocal(self, 'S_Fail')
    end
    ZombieBoardFocus.Result(sequence, ok, completed, message, retryAfter)
end

-- A silent disconnect keeps the controller alive and never raises the game mode's
-- PlayerExitEvent, so the encounter roster would keep counting that player as present
-- forever: a wiped online team would not fail, and the wave timer would never pause on
-- an empty map. This event is the authoritative disconnect signal for that case; the
-- key is still readable here because the controller is not destroyed.
function PlayerController:UGC_PlayerLostConnectionEvent()
    PlayerController.SuperClass.UGC_PlayerLostConnectionEvent(self)
    if self:HasAuthority() then
        local gm = UGCGameSystem.GetGameMode()
        DeskSearch.CancelPlayer(gm,self,'DISCONNECTED')
        Capture.CancelPlayer(gm,self,'PLAYER_UNAVAILABLE')
        PushPullService.CancelPlayer(gm,self,'PLAYER_UNAVAILABLE')
        local key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
        if type(key) == 'number' and key >= 0 then
            -- Same release as the exit event: a disconnected player cannot finish a
            -- board, and the window must not stay busy until they come back.
            UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseBoardInteraction')
                .ReleasePlayer(gm, key)
            UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver')
                .OnExit(gm, key)
            PaidRevive.OnExit(gm, key)
        end
    end
end

-- Reconnect counterpart: the roster marks the player online again (or joins them to a
-- running encounter if they were never in it) and the pause lifts.
function PlayerController:UGC_PlayerReconnectedEvent(IsRecovered)
    if type(PlayerController.SuperClass.UGC_PlayerReconnectedEvent) == 'function' then
        PlayerController.SuperClass.UGC_PlayerReconnectedEvent(self, IsRecovered)
    end
    if self:HasAuthority() then
        local key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
        if type(key) == 'number' and key >= 0 then
            -- No alive evidence here in either reconnect flavour: a silent reconnect
            -- keeps the pawn (the authoritative probe still works), and a kill-process
            -- reconnect has no rebuilt pawn yet, so the probe honestly excludes an
            -- unknown player until a respawn/login re-runs this. Claiming "alive" would
            -- add a still-dead player to the roster and stop the team from failing.
            UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseTestDriver')
                .OnLogin(UGCGameSystem.GetGameMode(), key)
        end
    end
end

-- 接收客户端提交的校门合影动作选择并由服务端校验后广播全员。
function PlayerController:ServerEndingSelectPhotoPose(token, poseId)
    if not self:HasAuthority() then return end
    EndingService.SelectPose(UGCGameSystem.GetGameMode(), self, token, poseId)
end

-- 接收服务端校门合影开拍通知，仅本地控制器响应。
function PlayerController:ClientEndingStartGroupPhoto(photo)
    if self == UGCGameSystem.GetLocalPlayerController() then
        EndingClient.StartGroupPhoto(self, photo)
    end
end

-- 接收服务端广播的队友合影动作，仅本地控制器响应。
function PlayerController:ClientEndingGroupPhotoPose(token, playerKey, poseId)
    if self == UGCGameSystem.GetLocalPlayerController() then
        EndingClient.OnGroupPhotoPose(self, token, playerKey, poseId)
    end
end

-- 接收服务端校门合影结束通知，保留合照并衔接结算界面。
function PlayerController:ClientEndingEndGroupPhoto(token, keepPicture)
    if self == UGCGameSystem.GetLocalPlayerController() then
        EndingClient.EndGroupPhoto(self, token, keepPicture)
    end
end

-- 接收服务端通关结算快照并打开学校通关结算界面。
function PlayerController:ClientEndingShowSettlement(snapshot)
    if self == UGCGameSystem.GetLocalPlayerController() then
        EndingClient.ShowSettlement(self, snapshot)
    end
end

-- 校门合影期间启用定向移动事件以支持玩家镜头前微调站位。
function PlayerController:UGCMoveEvent(Axis)
    EndingClient.HandleMoveEvent(self, Axis)
end

return PlayerController
