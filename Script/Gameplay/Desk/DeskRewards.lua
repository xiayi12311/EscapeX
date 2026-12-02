-- 课桌奖励按玩家保存到本局结束，背包有空位时补发剩余数量。
local Rewards={RetrySeconds=1}
local Inventory=UGCGameSystem.UGCRequire('Script.Gameplay.Inventory.Inventory')
local function valid(object) return object~=nil and KismetSystemLibrary.IsValid(object) end

function Rewards.Setup(gm)
    gm.DeskRewards={Pending={},Events={}}
end

function Rewards.HasPending(gm,itemId)
    local state=gm.DeskRewards
    if not state then return false end
    for _,queue in pairs(state.Pending) do
        for _,reward in ipairs(queue) do
            if reward.ItemId==itemId and reward.Remaining>0 then return true end
        end
    end
    return false
end

local function deliver(queue,key)
    local pc=UGCGameSystem.GetPlayerControllerByPlayerKey(key)
    if not valid(pc) or UGCPlayerStateSystem.IsExit(key) or not UGCPlayerStateSystem.IsAlive(key) then return end
    local pawn=UGCGameSystem.GetPlayerPawnByPlayerKey(key)
    if not valid(pawn) or not Inventory.GetComponent(pawn) then return end

    local i=1
    while i<=#queue do
        local reward=queue[i]
        local itemId=reward.ItemId
        local before=Inventory.Count(pawn,itemId)
        Inventory.Grant(pawn,itemId,reward.Remaining)
        local after=Inventory.Count(pawn,itemId)
        local added=math.max(0,math.min(reward.Remaining,after-before))
        reward.Remaining=reward.Remaining-added
        if reward.Remaining==0 then
            table.remove(queue,i)
        else
            i=i+1
            if not reward.Reported then
                reward.Reported=true
                ugcprint(string.format('[DeskSearch] Reward pending event=%s player=%s item=%d remaining=%d',
                    reward.EventId,tostring(key),itemId,reward.Remaining))
            end
        end
        if added>0 then
            UnrealNetwork.CallUnrealRPC(pc,pc,'ClientDeskRewardReceived',itemId,added)
        end
    end
end

local function update(state)
    for key,queue in pairs(state.Pending) do
        deliver(queue,key)
        if #queue==0 then state.Pending[key]=nil end
    end
    if next(state.Pending)==nil and state.Timer then
        UGCTimerUtility.RemoveLuaTimer(state.Timer)
        state.Timer=nil
    end
end

function Rewards.Enqueue(gm,eventId,itemId,count)
    local state=gm.DeskRewards
    if not state or state.Events[eventId] then return end
    state.Events[eventId]=true

    local recipients={}
    for _,pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if valid(pc) then
            local key=UGCGameSystem.GetPlayerKeyByPlayerController(pc)
            if type(key)=='number' and key>=0 and not UGCPlayerStateSystem.IsExit(key) then
                recipients[key]=true
            end
        end
    end
    for key in pairs(recipients) do
        local queue=state.Pending[key] or {}
        queue[#queue+1]={EventId=eventId,ItemId=itemId,Remaining=count}
        state.Pending[key]=queue
    end
    update(state)
    if next(state.Pending) and not state.Timer then
        state.Timer=UGCTimerUtility.CreateLuaTimer(Rewards.RetrySeconds,function()
            if valid(gm) and gm.DeskRewards==state then update(state) end
        end,true,'EscapeX.DeskReward.Retry')
    end
end

function Rewards.Shutdown(gm)
    local state=gm.DeskRewards
    gm.DeskRewards=nil
    if state and state.Timer then UGCTimerUtility.RemoveLuaTimer(state.Timer) end
end
return Rewards

