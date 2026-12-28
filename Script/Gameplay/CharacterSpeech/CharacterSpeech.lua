-- 通用角色头顶对白。角色服务端调用 PlayCue，客户端在 Begin、复制回调和
-- End 中调用 Receive 或 End。台词来自 DT_CharacterSpeech，布局由 WBP_CharacterSpeech 控制。
local Speech = {}
local Clock = UGCGameSystem.UGCRequire('Script.Gameplay.Interaction.DeskClock')
local VoiceOver = UGCGameSystem.UGCRequire('Script.Gameplay.VoiceOver.VoiceOverService')
local TablePath = 'Data/Table/Customized/CharacterSpeech/DT_CharacterSpeech'
local RefreshInterval = 0.1
local VoiceStartWindow = 0.45

-- 判断引擎对象是否还可用。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 输出可根据台词组或行名定位的诊断。
local function log(message)
    ugcprint('[CharacterSpeech] '..message)
end

-- ******服务端统一选行，只复制行名、事件代次、可选配音编号和时间，保证多人看到同一句。******
-- 参数 overrideVoId 可选，用于在同一 Cue 下覆盖默认配音（如追击班主任抓人播 VO027）。
function Speech.PlayCue(actor, cue, overrideVoId)
    if not actor:HasAuthority() then return false end
    local profile = actor.SpeechProfile
    if not profile or profile == '' then return false end
    local rows = UGCGameSystem.GetTableData(TablePath)
    if not rows then
        log('ERROR: missing dialogue table '..TablePath)
        return false
    end
    local candidates = {}
    for id, row in pairs(rows) do
        if row.Profile == profile and row.Cue == cue then
            local duration = row.Duration
            if type(row.Text)~='string' or row.Text=='' or type(duration)~='number'
                or not (duration>0 and duration<math.huge) then
                log('ERROR: invalid Text or Duration in row '..tostring(id))
            else
                candidates[#candidates+1] = {Id=tostring(id), Duration=duration, AudioPath=row.AudioPath}
            end
        end
    end
    if #candidates==0 then
        log('ERROR: no valid line for '..profile..' / '..tostring(cue))
        return false
    end
    local now = Clock.ServerNow(actor)
    if not now then return false end
    local choice = candidates[math.random(#candidates)]
    -- 数据表行未配置 AudioPath 时，自动衔接 VoiceOverConfig 中绑定的角色配音。
    local voiceId = nil
    if not choice.AudioPath or choice.AudioPath == '' then
        voiceId = overrideVoId or VoiceOver.GetSpeechCueBinding(profile, cue)
    end
    local previous = actor.CharacterSpeechState
    actor.CharacterSpeechState = {
        RowId=choice.Id, Serial=(previous and previous.Serial or 0)+1,
        StartedAt=now, ExpiresAt=now+choice.Duration,
        VoiceId=voiceId,
    }
    actor:ForceNetUpdate()
    if voiceId then
        VoiceOver.PlayAll(actor, voiceId, {Queue = (cue == 'Leave')})
    end
    return true
end

-- 清除本轮计时、气泡和发声，保留已处理代次以拒绝重复复制。
function Speech.End(actor)
    local view = actor.CharacterSpeechView
    actor.CharacterSpeechView = nil
    if view and view.Timer then UGCTimerUtility.RemoveLuaTimer(view.Timer) end
    if view and view.SoundId then UGCSoundManagerSystem.StopSoundByID(view.SoundId) end
    local component = actor.SpeechBubble
    if valid(component) then component:SetVisibility(false,false) end
end

-- 把气泡挂到蓝图配置的插槽，保留蓝图给出的相对位置。
local function bind(actor, component)
    local mesh, socket = actor.Mesh, actor.SpeechSocket
    if not valid(mesh) or not socket or not mesh:DoesSocketExist(socket) then
        log('ERROR: invalid speech socket '..tostring(socket))
        return false
    end
    if component.AttachParent~=mesh or tostring(component:GetAttachSocketName())~=tostring(socket) then
        if not component:K2_AttachToComponent(mesh,socket,0,0,0,false) then
            log('ERROR: could not attach SpeechBubble to '..tostring(socket))
            return false
        end
    end
    return true
end

-- 只有本地相机所在位置在范围内且头顶没有被场景遮挡时才显示。
local function canSee(actor, view, anchor)
    local pc = UGCGameSystem.GetLocalPlayerController()
    local camera = valid(pc) and pc.PlayerCameraManager
    if not valid(camera) then return false end
    local eye = camera:GetCameraLocation()
    local dx,dy,dz = eye.X-anchor.X,eye.Y-anchor.Y,eye.Z-anchor.Z
    if dx*dx+dy*dy+dz*dz>view.RangeSquared then return false end
    local ignored = {actor}
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    if valid(pawn) then ignored[2]=pawn end
    return not KismetSystemLibrary.LineTraceSingleByCollisionChannel(
        actor,eye,anchor,actor.SpeechTraceChannel,false,ignored,0,{},true,
        {R=1,G=0,B=0,A=1},{R=0,G=1,B=0,A=1},0)
end

-- 按表加载可选的 3D 语音，声音跟随角色并随对白结束清理。
local function playVoice(actor, view, now)
    if view.VoiceHandled then return end
    view.VoiceHandled = true
    local path = view.Row.AudioPath
    if not path or path=='' or now-view.State.StartedAt>VoiceStartWindow then return end
    if path:sub(1,1)~='/' then path=UGCGameSystem.GetUGCResourcesFullPath(path) end
    local event = UGCObjectUtility.LoadObject(path)
    local audioClass = UE.LoadClass('/Script/AkAudio.AkAudioEvent')
    if not valid(event) or not audioClass or not UE.IsA(event,audioClass) then
        log('ERROR: invalid AudioPath in '..view.State.RowId..' ('..path..')')
        return
    end
    local id = UGCSoundManagerSystem.PlaySoundAttachActor(event,actor,true)
    if id and id~=0 then
        view.SoundId=id
    else
        log('ERROR: could not play AudioPath for '..view.State.RowId)
    end
end

-- 等待 Widget 实例，随后只在台词生效期间检查遮挡和到期。
local function update(actor, view)
    local now = Clock.ApproxServerNow(actor)
    if now and now>=view.State.ExpiresAt then
        if not view.Label then
            log('ERROR: SpeechBubble widget was unavailable for '..view.State.RowId)
        end
        Speech.End(actor)
        return
    end
    if not now then
        if UGCGameSystem.GetTimeSeconds(actor)>=view.LocalLimit then
            log('ERROR: dialogue clock unavailable for '..view.State.RowId)
            Speech.End(actor)
        end
        return
    end
    local component = view.Component
    if not valid(component) then
        Speech.End(actor)
        return
    end
    if not view.Label then
        local widget = component:GetUserWidgetObject()
        if not valid(widget) then return end
        local label = widget:GetWidgetFromName('SpeechText')
        if not valid(label) then
            log('ERROR: SpeechText missing on '..view.State.RowId)
            Speech.End(actor)
            return
        end
        widget:SetVisibility(ESlateVisibility.HitTestInvisible)
        local text = view.Row.Text
        if (not view.Row.AudioPath or view.Row.AudioPath == '') and view.State.VoiceId then
            local voEntry = VoiceOver.ResolveEntry(view.State.VoiceId)
            if voEntry and type(voEntry.Subtitle) == 'string' and voEntry.Subtitle ~= '' then
                text = voEntry.Subtitle
            end
        end
        label:SetText(text)
        view.Label = label
    end
    local visible = canSee(actor,view,component:K2_GetComponentLocation())
    if visible~=view.Visible then
        component:SetVisibility(visible,false)
        view.Visible=visible
    end
    if visible then playVoice(actor,view,now) end
end

-- 接收复制或 BeginPlay 时已有的状态，忽略已处理或过期的对白。
function Speech.Receive(actor)
    if actor:HasAuthority() then return end
    local state = actor.CharacterSpeechState
    if not state or state.Serial<=0 then
        Speech.End(actor)
        return
    end
    if state.Serial<=(actor.CharacterSpeechSeenSerial or 0) then return end
    actor.CharacterSpeechSeenSerial=state.Serial
    Speech.End(actor)
    local now = Clock.ApproxServerNow(actor)
    if now and now>=state.ExpiresAt then return end
    local row = UGCGameSystem.GetTableDataByRowName(TablePath,state.RowId)
    local component, range = actor.SpeechBubble, actor.SpeechViewDistance
    if not row or not valid(component) or type(range)~='number' or range<=0 or not actor.SpeechTraceChannel then
        log('ERROR: invalid dialogue row or actor settings for '..state.RowId)
        return
    end
    if not bind(actor,component) then return end
    local view = {
        State=state, Row=row, Component=component, RangeSquared=range*range, Visible=false,
        LocalLimit=UGCGameSystem.GetTimeSeconds(actor)+(state.ExpiresAt-state.StartedAt)+1,
    }
    actor.CharacterSpeechView=view
    update(actor,view)
    if actor.CharacterSpeechView~=view then return end
    view.Timer=UGCTimerUtility.CreateLuaTimer(RefreshInterval,function()
        if not valid(actor) then
            UGCTimerUtility.RemoveLuaTimer(view.Timer)
        elseif actor.CharacterSpeechView==view then
            update(actor,view)
        end
    end,true)
end

return Speech
