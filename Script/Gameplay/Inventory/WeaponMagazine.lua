local Magazine = {}
local Weapons = UGCGameSystem.UGCRequire("Script.utils.HospitalWeaponBar")

------------弹药记账（记在物品实例的自定义数据上）-----------------

---实例数据里的字段：卸载前弹匣里的子弹数
---子弹只允许待在「弹匣」或「背包」其中一处，这个字段是两者之间的中转站：
---卸载前把弹匣数记到这里再把弹匣清零，引擎就不会再往背包退一份；
---之后不管走「装回手持」还是「进项目背包」，都从这个字段结算一次然后清零
local AMMO_FIELD = "HospMagazine"

---按实例ID从背包列表里取出可用的 DefineID
---（引擎事件给的是临时结构体，跨帧会失效；实例数据读写都用这里取到的）
---@param PlayerController PlayerController
---@param ItemID number
---@param InstanceID number
---@return FItemDefineID|nil
function Magazine:FindDefineIDByInstance(PlayerController, ItemID, InstanceID)
    if PlayerController == nil then
        return nil
    end
    for _, DefineID in ipairs(UGCBackpackSystemV2.GetItemDefineIDsByIDV2(PlayerController, ItemID) or {}) do
        if tonumber(DefineID.InstanceID) == tonumber(InstanceID) then
            return DefineID
        end
    end
    return nil
end

---读取实例上的原始记录
---nil = 从来没有记过账（新枪，或者不是我们经手的路径）
---0   = 记过账但已经结算过
---@param DefineID FItemDefineID
---@return number|nil
function Magazine:GetRawRecordedMagazine(DefineID)
    if DefineID == nil then
        return nil
    end
    local Ok, Data = pcall(function() return UGCItemSystemV2.LoadItemCustomData(DefineID) end)
    if not Ok or type(Data) ~= "table" then
        return nil
    end
    local Raw = Data[AMMO_FIELD]
    if Raw == nil then
        return nil
    end
    return math.max(0, math.floor(tonumber(Raw) or 0))
end

---写入实例的弹匣子弹数（0 = 清空）
---实例数据里还有项目自己的键（DropedByPlayer），必须读出来改完再整体存
---@param DefineID FItemDefineID
---@param Count number
---@return boolean
function Magazine:SetRecordedMagazine(DefineID, Count)
    if DefineID == nil then
        return false
    end
    local Ok, Data = pcall(function() return UGCItemSystemV2.LoadItemCustomData(DefineID) end)
    if not Ok then
        return false
    end
    if type(Data) ~= "table" then
        Data = {}
    end
    Data[AMMO_FIELD] = math.max(0, math.floor(tonumber(Count) or 0))
    local OkSave, Saved = pcall(function()
        return UGCItemSystemV2.SaveItemCustomData(DefineID, Data)
    end)
    return OkSave and Saved == true
end

---取当前手持的武器实体
---只有手持那把拿得到：ESurviveWeaponPropSlot 里没有 Custom 槽，
---GetWeaponBySlot / GetCurrentWeapon 都取不到道具栏里的枪，那部分弹匣 Lua 改不了
---@param PlayerController PlayerController
---@return UObject|nil
function Magazine:GetHandWeapon(PlayerController)
    if PlayerController == nil then
        return nil
    end
    local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
    if PlayerPawn == nil or not UE.IsValid(PlayerPawn) then
        return nil
    end
    local Weapon = UGCWeaponManagerSystem.GetCurrentWeapon(PlayerPawn)
    if Weapon == nil or not UE.IsValid(Weapon) then
        return nil
    end
    return Weapon
end

---卸载前：把弹匣里的子弹数记到实例上，再把弹匣清零
---清零之后引擎卸载时不会再把弹匣退回背包，子弹只剩「实例记录」这一处，不会重复
---@param PlayerController PlayerController
---@param ItemID number
---@param InstanceID number
---@return number @记下的子弹数（0 = 没记，弹匣保持原样）
function Magazine:StashMagazineBeforeUnEquip(PlayerController, ItemID, InstanceID)
    local DefineID = self:FindDefineIDByInstance(PlayerController, ItemID, InstanceID)
    local Weapon = self:GetHandWeapon(PlayerController)
    if DefineID == nil or Weapon == nil then
        ugcprint(string.format("[BP_UGCBackpack:StashMagazine] 跳过：拿不到实例或武器实体 ItemID=%s inst=%s",
            tostring(ItemID), tostring(InstanceID)))
        return 0
    end
    -- 必须是同一把：别把手上另一把枪的弹匣记到这个实例上
    local OkID, WeaponDefineID = pcall(function() return Weapon:GetItemDefineID() end)
    if not OkID or WeaponDefineID == nil
        or tonumber(WeaponDefineID.InstanceID) ~= tonumber(InstanceID) then
        ugcprint(string.format("[BP_UGCBackpack:StashMagazine] 跳过：手上不是这一把 ItemID=%s inst=%s",
            tostring(ItemID), tostring(InstanceID)))
        return 0
    end
    local Clip = math.max(0, math.floor(tonumber(Weapon.CurBulletNumInClip) or 0))
    -- 0 也要记：这把枪在手上打空了，凭据就得跟着变成 0，
    -- 否则下次装回手持会把旧值还回去，等于凭空给弹
    self:SetRecordedMagazine(DefineID, Clip)
    if Clip > 0 then
        UGCGunSystem.SetCurrentBulletNumInClip(Weapon, 0)
    end
    ugcprint(string.format("[BP_UGCBackpack:StashMagazine] 记下弹匣并清零 ItemID=%s inst=%s clip=%s",
        tostring(ItemID), tostring(InstanceID), tostring(Clip)))
    return Clip
end

---卸载槽位的唯一入口：凭据只在这里产生
---UnEquipItemV2 不是可覆写的 C++ 声明（覆写会报 Lua Script Name Conflict），
---所以不能靠引擎回调收敛，改成项目内的单一出口，所有卸下动作都调它
---卸载前把弹匣记进实例并清零；之后只有两条路会取用这份凭据：
---「装备完成」还原到弹匣、「武器进项目背包」结算成背包子弹，各自只取一次
---@param SlotName string @要卸下的槽位
---@return boolean
function Magazine:UnloadSlot(SlotName)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil or type(SlotName) ~= "string" or SlotName == "" then
        return false
    end
    local Item = Weapons.GetSlotItem(PlayerController, SlotName)
    if Item ~= nil then
        self:StashMagazineBeforeUnEquip(PlayerController, Item.TypeSpecificID, Item.InstanceID)
    end
    local Ok = UGCBackpackSystemV2.UnEquipItemV2(PlayerController, SlotName)
    ugcprint(string.format("[BP_UGCBackpack:UnloadSlot] slot=%s ok=%s", tostring(SlotName), tostring(Ok)))
    return Ok == true
end

---装备完成（槽已就位）：把实例上的弹匣凭据取出来缓存，等武器创建收尾再写回弹匣
---不能在这里直接设弹匣：ItemEquipDelegate 早于客户端武器创建完成，
---客户端随后会用 ServerStopFire(r=30) 把服务端刚写的值冲回 30（实测）。
---凭据也必须在这里取：本函数末尾会把实例上的凭据结算成 0，收尾时再读只能拿到 0
---@param PlayerController PlayerController
---@param SlotName string @刚装上的槽位
---@param ItemID number
---@param InstanceID number
function Magazine:RestoreMagazineAfterEquip(PlayerController, SlotName, ItemID, InstanceID)
    if not Weapons.IsCoreSlot(SlotName) then
        return
    end
    local DefineID = self:FindDefineIDByInstance(PlayerController, ItemID, InstanceID)
    if DefineID == nil then
        return
    end
    -- nil = 从来没记过账，交给引擎原生行为（世界刷的枪、商店的枪自带弹匣）
    local Recorded = self:GetRawRecordedMagazine(DefineID)
    if Recorded == nil then
        return
    end
    self:EnsureCreationDelegate()
    -- 按实例 ID 存，连续换枪时不会互相覆盖
    if type(self.PendingMagazine) ~= "table" then
        self.PendingMagazine = {}
    end
    self.PendingMagazine[tostring(tonumber(InstanceID) or 0)] = Recorded
    self:SetRecordedMagazine(DefineID, 0)
    ugcprint(string.format("[BP_UGCBackpack:RestoreMagazine] 凭据缓存 ItemID=%s slot=%s clip=%s inst=%s",
        tostring(ItemID), tostring(SlotName), tostring(Recorded), tostring(InstanceID)))
end

---确保「武器创建完成」委托已绑到当前 Pawn（服务端，每个 Pawn 只绑一次）
---Pawn 可能比背包组件晚就绪，也可能复活后换过，所以初始化时绑一次、
---每次缓存凭据前再补一次；标记挂在 Pawn 上，Pawn 换掉后自然失效
function Magazine:EnsureCreationDelegate()
    if not UGCGameSystem.IsServer() then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return
    end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
    if Pawn == nil or not UE.IsValid(Pawn) or Pawn.HospitalCreationDelegateBound == true then
        return
    end
    local Handle = Pawn.DynamicStateLeaveHandle
    if Handle == nil then
        return
    end
    local Ok = pcall(function() Handle:Add(self.OnWeaponCreationFinished, self) end)
    if Ok then
        Pawn.HospitalCreationDelegateBound = true
        ugcprint("[BP_UGCBackpack:EnsureCreationDelegate] 已绑定创建完成委托")
    else
        ugcprint("[BP_UGCBackpack:EnsureCreationDelegate] 绑定失败")
    end
end

---给当前手持武器绑「弹匣数变化」委托（服务端，每把武器只绑一次）
---引擎在换弹完成时触发一次；客户端晚了到达的 ServerStopFire 改弹匣数时还会再触发一次，
---所以它比定时器可靠：晚到的改值会再触发，逻辑自然收敛
function Magazine:EnsureBulletChangeDelegate()
    if not UGCGameSystem.IsServer() then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return
    end
    local Weapon = self:GetHandWeapon(PlayerController)
    if Weapon == nil or Weapon.HospitalBulletHookFn ~= nil then
        return
    end
    -- 用匿名函数 + 无 owner：这是实测能真正被回调的形态，回调引用挂在武器实体上防 GC
    local Callback = function()
        self:OnHandWeaponBulletNumChanged()
    end
    local Ok = pcall(function() Weapon.OnDSBulletNumChangeDelegate:Add(Callback, nil) end)
    ugcprint(string.format("[BP_UGCBackpack:EnsureBulletChangeDelegate] 绑定弹匣回调 ok=%s", tostring(Ok)))
    if Ok then
        Weapon.HospitalBulletHookFn = Callback
    end
end

---弹匣数变化：只处理「超过容量」的情况
---引擎换弹会保留膛内一发：弹匣非空时换弹后 CurBulletNumInClip = 容量 + 1（实测 31/30）。
---这里把多出来的发数退回背包再压回容量，弹药总量不变；同一弹匣只退一次，
---避免客户端晚到的上报把值改回 31 时重复退弹（那 1 发是白给的，不扣背包）
function Magazine:OnHandWeaponBulletNumChanged()
    if not UGCGameSystem.IsServer() then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return
    end
    local Weapon = self:GetHandWeapon(PlayerController)
    if Weapon == nil then
        return
    end
    local MaxClip = math.floor(tonumber(Weapon.CurMaxBulletNumInOneClip) or 0)
    local Cur = math.floor(tonumber(Weapon.CurBulletNumInClip) or 0)
    -- 自己写回容量后触发的回调会走到这里，Cur == MaxClip，直接跳过
    if MaxClip <= 0 or Cur <= MaxClip then
        return
    end
    local ClipID = 0
    local OkClip, ClipRet = pcall(function() return Weapon:GetCurClipIDPure() end)
    if OkClip then
        ClipID = tonumber(ClipRet) or 0
    end
    if ClipID ~= 0 and self.ClampedClipID == ClipID then
        return
    end
    local AmmoID = 0
    local OkEntity, Entity = pcall(function() return Weapon:GetShootWeaponEntityComponent() end)
    if OkEntity and Entity ~= nil and Entity.BulletType ~= nil then
        AmmoID = tonumber(Entity.BulletType.TypeSpecificID) or 0
    end
    local Added = 0
    if AmmoID > 0 then
        local OkAdd, Ret = pcall(function()
            return UGCBackpackSystemV2.AddItemV2(PlayerController, AmmoID, Cur - MaxClip)
        end)
        if OkAdd then
            Added = math.max(0, math.floor(tonumber(Ret) or 0))
        end
    end
    if Added <= 0 then
        ugcprint(string.format("[BP_UGCBackpack:OnHandWeaponBulletNumChanged] 背包未接收，保持原样 clip=%s max=%s ammo=%s",
            tostring(Cur), tostring(MaxClip), tostring(AmmoID)))
        return
    end
    UGCGunSystem.SetCurrentBulletNumInClip(Weapon, Cur - Added)
    pcall(function() Weapon:ForceNetUpdate() end)
    if ClipID ~= 0 then
        self.ClampedClipID = ClipID
    end
    ugcprint(string.format("[BP_UGCBackpack:OnHandWeaponBulletNumChanged] 弹匣 %s->%s 退回背包=%s clipID=%s",
        tostring(Cur), tostring(Cur - Added), tostring(Added), tostring(ClipID)))
end

---武器创建收尾：Pawn 离开 PawnState.AddtiveState.CreatingWeapon
---（发生在 ClearWeaponCreateDataOnServer 之后），这时写弹匣不会再被客户端回传冲掉
---按实例 ID 匹配缓存，避免把值写到别的枪上
---@param CurState table @离开的动态状态，用 TagName 判定
function Magazine:OnWeaponCreationFinished(CurState)
    if not UGCGameSystem.IsServer() then
        return
    end
    local OkTag, TagName = pcall(function() return CurState and CurState.TagName end)
    if not OkTag or tostring(TagName) ~= "PawnState.AddtiveState.CreatingWeapon" then
        return
    end
    -- 武器实体每次装备都会重建，弹匣回调要跟着新实体重新绑
    self:EnsureBulletChangeDelegate()
    local Pending = self.PendingMagazine
    if type(Pending) ~= "table" or next(Pending) == nil then
        return
    end
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return
    end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
    if Pawn == nil or not UE.IsValid(Pawn) then
        return
    end
    local Weapon = UGCWeaponManagerSystem.GetCurrentWeapon(Pawn)
    if Weapon == nil or not UE.IsValid(Weapon) then
        return
    end
    local OkID, WeaponDefineID = pcall(function() return Weapon:GetItemDefineID() end)
    if not OkID or WeaponDefineID == nil then
        return
    end
    local Key = tostring(tonumber(WeaponDefineID.InstanceID) or 0)
    local Recorded = Pending[Key]
    if Recorded == nil then
        return
    end
    Pending[Key] = nil
    local OkSet, Err = pcall(function()
        Weapon:SetCurrentBulletNumInClipOnServerNew(Recorded, true, true, true)
        Weapon:ForceNetUpdate()
    end)
    ugcprint(string.format("[BP_UGCBackpack:OnWeaponCreationFinished] 弹匣还原 inst=%s clip=%s ok=%s err=%s",
        Key, tostring(Recorded), tostring(OkSet), tostring(Err)))
end

---武器进项目背包的唯一出口
---所有把武器放进项目背包的路径（直接进包、拖进背包、交换挤出来的）都走这里：
---有记录就把记录的子弹数发成背包子弹，然后无论有没有拿到都把这个数清零
---@param Type number
---@param ItemID number
---@param InstanceID number
---@return number @实际补进背包的子弹数
function Magazine:SendWeaponToProjectBag(Type, ItemID, InstanceID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return 0
    end
    local DefineID = self:FindDefineIDByInstance(PlayerController, ItemID, InstanceID)
    if DefineID == nil then
        ugcprint(string.format("[BP_UGCBackpack:SendWeaponToProjectBag] 找不到实例，跳过 ItemID=%s inst=%s",
            tostring(ItemID), tostring(InstanceID)))
        return 0
    end
    local AmmoID, Clip = self:GetWeaponDefaultAmmo(ItemID)
    local Raw = self:GetRawRecordedMagazine(DefineID)
    local Amount = 0
    if Raw == nil then
        -- 没有凭据 = 这把枪没被我们记过账（新枪直接进背包）：按默认一匣补
        Amount = Clip
    else
        Amount = Raw
    end
    local Added = 0
    if Amount > 0 and AmmoID > 0 then
        Added = UGCBackpackSystemV2.AddItemV2(PlayerController, AmmoID, Amount)
        Added = tonumber(Added) or 0
    end
    self:SetRecordedMagazine(DefineID, 0)
    ugcprint(string.format("[BP_UGCBackpack:SendWeaponToProjectBag] item=%s inst=%s 凭据=%s 应补=%s 实际补=%s",
        tostring(ItemID), tostring(InstanceID), tostring(Raw), tostring(Amount), tostring(Added)))
    return Added
end

---丢弃武器前结算弹匣凭据：把实例上记的子弹发进背包，再把凭据清零
---引擎的 ReturnAllBulletsToBackpack 只对「有武器实体」的那把生效（Core 槽/手持），
---Custom 槽和背包里的枪没有实体，弹匣数只存在于 HospMagazine 里：
---不先结算就丢，这份子弹会随枪掉到地上；捡回来再还原成弹匣、换枪时又被记走，
---几次倒手后总账就少一匣（实测 6 把 AK 丢完捡回只剩 150/180）
---注意与 SendWeaponToProjectBag 的区别：这里凭据 nil 不补默认一匣——
---没记过账的枪弹匣本来就在引擎实体上/没有，补了会重复
---@param Type number
---@param ItemID number
---@param InstanceID number
---@return number @实际补进背包的子弹数
function Magazine:SettleMagazineBeforeDrop(Type, ItemID, InstanceID)
    local PlayerController = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(self)
    if PlayerController == nil then
        return 0
    end
    local DefineID = self:FindDefineIDByInstance(PlayerController, ItemID, InstanceID)
    if DefineID == nil then
        return 0
    end
    local Raw = self:GetRawRecordedMagazine(DefineID)
    local Added = 0
    if Raw ~= nil and Raw > 0 then
        local AmmoID = self:GetWeaponDefaultAmmo(ItemID)
        if AmmoID > 0 then
            Added = UGCBackpackSystemV2.AddItemV2(PlayerController, AmmoID, Raw)
            Added = tonumber(Added) or 0
        end
    end
    -- nil 也要写 0：明确「已结算」，捡回来按空枪处理，不再走引擎默认满匣
    self:SetRecordedMagazine(DefineID, 0)
    ugcprint(string.format("[BP_UGCBackpack:SettleMagazineBeforeDrop] item=%s inst=%s 凭据=%s 实际补=%s",
        tostring(ItemID), tostring(InstanceID), tostring(Raw), tostring(Added)))
    return Added
end

------------引擎自动装备准入-----------------

---引擎自动装备前的准入判定（DS 被调用，只管「自动装备」这一条路）
---道具栏满就直接拒（装进来也放不下）；否则先卸下当前手持，把位置让给它
---手动装备、主动调用（EquipItemV2 / SelectGun）不经过这里
---@param ItemDefineID FItemDefineID @即将装备到此槽位的物品

return Magazine
