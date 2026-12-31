---@class WBP_HospitalPropBarItem_C:UUserWidget
---@field Button_Click UButton
---@field Image_Background UBorder
---@field Image_Icon UImage
---@field Text_Ammo UTextBlock
---@field Text_TotalAmmo UTextBlock
---@field UIEditor_Combination_SelectedBox_UIBP UIEditor_Combination_SelectedBox_UIBP_C
--Edit Below--
local Weapons = UGCGameSystem.UGCRequire("Script.utils.HospitalWeaponBar")
local BackpackDrop = UGCGameSystem.UGCRequire("Script.UI.Backpack.BackpackDrop")
local PACK_PANEL_PATH = 'Script.UI.Backpack.WBP_BackPackPanel'

local WBP_HospitalPropBarItem = { bInitDoOnce = false }

---面板是否真的“开着”：实例存在但被隐藏/收起时不算
---@param Panel table|nil
---@return boolean
function WBP_HospitalPropBarItem.IsPanelUsable(Panel)
    if Panel == nil or not UE.IsValid(Panel) then
        return false
    end
    local Ok, Visible = pcall(function()
        return Panel:IsVisible()
    end)
    if Ok then
        return Visible and true or false
    end
    return true
end

---当前打开的背包面板实例；取不到返回 nil
---@return table|nil
function WBP_HospitalPropBarItem.GetPackPanel()
    -- 优先从 PlayerController 取：不依赖 require 缓存（热重载后 require 可能拿到旧表）
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController and WBP_HospitalPropBarItem.IsPanelUsable(PlayerController.BackPackPanelInstance) then
        return PlayerController.BackPackPanelInstance
    end
    local Ok, Panel = pcall(require, PACK_PANEL_PATH)
    if not Ok or not WBP_HospitalPropBarItem.IsPanelUsable(Panel and Panel.Active) then
        return nil
    end
    return Panel.Active
end


function WBP_HospitalPropBarItem:Construct()
    self:LuaInit()
    -- 源组件盖在格子之上：按下落在它身上，点击也由它转发
    self:EnsureDragComp()
    self:EnsureDropComp()

    self.DefineID = -1
    self.ItemID = -1
    self.OwnerBar = nil
    self.ItemKind,self.WeaponDefineID,self.WeaponKey = "None",nil,nil

    self:SetSelected(false)
    self:SetAmmoDisplay(nil,nil)
    self:SetTotalAmmoDisplay(nil)
end


function WBP_HospitalPropBarItem:SetWeaponInfo(InDefineID, InOwnerBar)
    self.ItemKind = "Weapon"
    self.WeaponDefineID = {Type=InDefineID.Type,TypeSpecificID=InDefineID.TypeSpecificID,InstanceID=InDefineID.InstanceID}
    self.WeaponKey = Weapons.Key(InDefineID)
    self.DefineID,self.OwnerBar = nil,InOwnerBar
    local Icon = UGCItemSystemV2.GetItemIconTextureV2(InDefineID.TypeSpecificID)
    if Icon and self.Image_Icon then self.Image_Icon:SetBrushImageReference(Icon) end
    self:RefreshDragData()
    return self.WeaponKey ~= nil
end

---初始化“引擎背包物品”格（非武器）
---一格 = 一个 ItemID：数量是同 ItemID 所有堆叠合并后的总数
---@param InItemID number 物品ID
---@param InOwnerBar table 道具栏
---@param InCount number|nil 合并后的总数量
function WBP_HospitalPropBarItem:SetItemInfo(InItemID, InOwnerBar, InCount)
    self.ItemKind,self.WeaponDefineID,self.WeaponKey = "Item",nil,nil
    self:SetAmmoDisplay(nil,nil)
    self:SetTotalAmmoDisplay(nil)
    self.DefineID = -1
    self.ItemID = tonumber(InItemID) or -1
    self.OwnerBar = InOwnerBar
    self:SetCountDisplay(InCount)

    local Icon = UGCItemSystemV2.GetItemIconTextureV2(self.ItemID)
    local bShown = false
    if Icon and self.Image_Icon then
        self.Image_Icon:SetBrushImageReference(Icon)
        bShown = true
    else
        ugcprint("[HOSPITAL_PROP_BAR] ItemIcon nil ItemID=" .. tostring(self.ItemID))
    end
    -- 拖拽数据最后同步：它出问题也不能影响格子显示
    self:RefreshDragData()
    return bShown
end

---道具格的数量角标（1 个时不显示）
---@param InCount number|nil
function WBP_HospitalPropBarItem:SetCountDisplay(InCount)
    if not self.Text_Ammo then
        return
    end
    local Text = ""
    if type(InCount) == "number" and InCount > 1 then
        Text = "x" .. tostring(math.floor(InCount))
    end
    if self.CountText == Text then
        return
    end
    self.CountText = Text
    self.AmmoText = nil
    self.Text_Ammo:SetText(Text)
    self.Text_Ammo:SetVisibility(Text ~= "" and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end

function WBP_HospitalPropBarItem:SetTotalAmmoDisplay(Total)
    if not self.Text_TotalAmmo then return end
    -- 左上角不显示总弹药，保留旧接口以兼容初始化调用。
    self.Text_TotalAmmo:SetText("")
    self.Text_TotalAmmo:SetVisibility(ESlateVisibility.Collapsed)
end

-- Local presentation only: values come from the currently equipped native gun.
function WBP_HospitalPropBarItem:SetAmmoDisplay(Current, Reserve)
    if not self.Text_Ammo then return end
    local Text = ""
    if self.ItemKind == "Weapon" and type(Current) == "number" and type(Reserve) == "number" and Current == Current and Reserve == Reserve and Current < math.huge and Reserve < math.huge then
        Text = tostring(math.max(0,math.floor(Current))).."/"..tostring(math.max(0,math.floor(Reserve)))
    end
    if self.AmmoText == Text then return end
    self.AmmoText = Text
    self.Text_Ammo:SetText(Text)
    self.Text_Ammo:SetVisibility(Text ~= "" and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end


---初始化“空格”（拖放模式下补齐的道具栏空位）
---只是一个占位与落点：不显示图标/数量，点了也不选中
---@param InOwnerBar table 道具栏
---@return boolean
function WBP_HospitalPropBarItem:SetEmptySlot(InOwnerBar)
    self.ItemKind,self.WeaponDefineID,self.WeaponKey = "Empty",nil,nil
    self.DefineID,self.ItemID = -1,-1
    self.OwnerBar = InOwnerBar
    self.BarDefineID = nil
    self:SetAmmoDisplay(nil,nil)
    self:SetCountDisplay(0)
    self:SetSelected(false)
    if self.Image_Icon then
        self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
    end
    self:RefreshDragData()
    return true
end

---拖放落点高亮：复用格子自带的选中框
---注意：这个框同时也是「选中框」。取消高亮时如果本格就是当前选中项，必须重新点亮，
---否则已经装备在手上的那格会失去选中框（把别的武器拖到它上面再松开就会消失）
---@param bHighlight boolean 是否高亮
function WBP_HospitalPropBarItem:SetDropHighlight(bHighlight)
    if self.UIEditor_Combination_SelectedBox_UIBP then
        self.UIEditor_Combination_SelectedBox_UIBP:SetVisibility(
            bHighlight and ESlateVisibility.Visible or ESlateVisibility.Hidden
        )
    end
    if not bHighlight and self.OwnerBar ~= nil and self.OwnerBar.SelectedItem == self then
        -- 不能靠 RefreshSelection 兜底：它发现选中项没变就直接跳过了
        pcall(function()
            if self.SetSelected then
                self:SetSelected(true)
            end
        end)
    end
end

---鼠标进入/离开格子：拖放模式下交给道具栏转给背包面板判落点
---@param bHovered boolean
function WBP_HospitalPropBarItem:Cell_OnHoverChanged(bHovered)
    local Bar = self.OwnerBar
    if Bar and Bar.NotifyCellHover then
        Bar:NotifyCellHover(self, bHovered)
    end
end

function WBP_HospitalPropBarItem:SetSelected(bSelected)
    self.UIEditor_Combination_SelectedBox_UIBP:SetVisibility(
        bSelected
        and ESlateVisibility.Visible
        or ESlateVisibility.Hidden
    )
end


---点击当前格子
function WBP_HospitalPropBarItem:Button_Click_OnClicked()
    -- 刚完成一次拖拽时不要再触发选中（否则拖完会顺带把武器切出来）
    if self.bSuppressClick then
        self.bSuppressClick = false
        return
    end
    -- 空格子没有物品可选中
    if self.ItemKind == "Empty" then
        return
    end
    -- 轻点也要收掉残留的拖拽态：否则之后鼠标悬浮会被当成拖拽，点亮落点高亮（和选中框同一个控件）
    local Controller = UGCGameSystem.GetLocalPlayerController()
    local Panel = Controller and Controller.BackPackPanelInstance
    if Panel ~= nil and Panel.AbortDrag ~= nil then
        pcall(function() Panel:AbortDrag() end)
    end
    if self.OwnerBar then
        local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
        Sfx.PlayLocal(Controller, self.ItemKind == 'Weapon' and 'S_Equip' or 'S_Tap')
        self.OwnerBar:SelectItem(self)
    end
end


--------------------------------------------------------------------
-- 拖拽（2026-11-10 PIE 全链路验证通过的方案）
--
-- 每格两个组件：
--   源   SrcComp：常驻、盖住格子、层级 32000，被按下后由 BackpackDrop 轮询到并扩成全屏
--   落点 DropComp：层级 33000、平时收起，拖拽期间亮出
-- 源盖在按钮之上，点击走源的 OnDragClicked 转发给原有切枪逻辑。
-- 面板开着由面板接管落位；面板关着只剩「丢到地上」。
--------------------------------------------------------------------

---源组件：常驻盖住格子
---@return UUserWidget|nil
function WBP_HospitalPropBarItem:EnsureDragComp()
    if self.SrcComp ~= nil and UE.IsValid(self.SrcComp) then
        BackpackDrop.SyncCellComps({ self })
        return self.SrcComp
    end
    local Comp = BackpackDrop.EnsureDragComponent(self)
    if Comp == nil then
        if self.bWarnedNoDragComp ~= true then
            self.bWarnedNoDragComp = true
            ugcprint('[HOSPITAL_PROP_BAR] 源组件创建失败，拖拽不可用')
        end
        return nil
    end
    self.SrcComp = Comp
    BackpackDrop.BindDragComponent(Comp, self, {
        Started = 'OnSourceDragStarted',
        Success = 'OnSourceDragSuccess',
        Canceled = 'OnSourceDragCanceled',
        Clicked = 'OnSourceDragClicked',
    })
    return Comp
end

---落点组件：只在拖拽期间显示
---@return UUserWidget|nil
function WBP_HospitalPropBarItem:EnsureDropComp()
    if self.DropComp ~= nil and UE.IsValid(self.DropComp) then
        return self.DropComp
    end
    local Comp = BackpackDrop.EnsureDropComponent(self)
    if Comp == nil then
        if self.bWarnedNoDropComp ~= true then
            self.bWarnedNoDropComp = true
            ugcprint('[HOSPITAL_PROP_BAR] 落点组件创建失败')
        end
        return nil
    end
    self.DropComp = Comp
    BackpackDrop.BindDragComponent(Comp, self, {
        Entered = 'DragComp_Entered',
        Leaved = 'DragComp_Leaved',
        Success = 'DragComp_Success',
    })
    return Comp
end

---组装拖拽数据（武器与道具都支持；SlotIndex 用于道具栏内换位）
---@return table|nil
function WBP_HospitalPropBarItem:BuildDragData()
    if self.ItemKind ~= 'Weapon' and self.ItemKind ~= 'Item' then
        return nil
    end

    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return nil
    end

    -- 非武器（药品等）：格子上按 ItemID 记账，实例取该格对应的那一个
    if self.ItemKind == 'Item' then
        local ItemID = tonumber(self.ItemID) or -1
        if ItemID <= 0 then
            return nil
        end
        local Define = nil
        if type(self.ItemData) == "table" and self.ItemData.DefineID ~= nil then
            local D = self.ItemData.DefineID
            Define = { Type = D.Type, TypeSpecificID = D.TypeSpecificID, InstanceID = D.InstanceID }
        end
        if Define == nil then
            local Instances = Weapons.GetItemInstances(PlayerController, ItemID)
            if Instances[1] ~= nil then
                Define = { Type = Instances[1].Type, TypeSpecificID = ItemID, InstanceID = Instances[1].InstanceID }
            end
        end
        return {
            Kind = 'Item',
            Source = 'Bar',
            Name = UGCItemSystemV2.GetItemNameV2(ItemID),
            Icon = UGCItemSystemV2.GetItemIconTextureV2(ItemID),
            ItemID = ItemID,
            -- 道具固定在 Custom 槽里，拖到背包/别的格靠这个槽位名定位
            SlotName = self.BarSlotName or '',
            Key = Define ~= nil and Weapons.Key(Define) or nil,
            DefineID = Define,
            SlotIndex = self.BarSlotIndex,
        }
    end

    local ItemID = self.WeaponDefineID.TypeSpecificID
    -- 用“物品实际所在的槽”，不能用“能装它的槽”：后者会误卸掉槽里原有的枪
    -- 空串表示它当前没装备，拖进背包只需要记名单、不需要卸下
    local SlotName = ""
    local OccupiedSlot = UGCBackpackSystemV2.GetItemEquippingSlot(PlayerController, self.WeaponDefineID)
    if type(OccupiedSlot) == "string" then
        SlotName = OccupiedSlot
    end

    return {
        Kind = 'Weapon',
        Source = 'Bar',
        Name = UGCItemSystemV2.GetItemNameV2(ItemID),
        Icon = UGCItemSystemV2.GetItemIconTextureV2(ItemID),
        ItemID = ItemID,
        SlotName = SlotName,
        Key = self.WeaponKey,
        -- 道具栏一格 = 一个实例：拖放落位要按实例处理，不能只按 ItemID
        DefineID = self.WeaponDefineID,
        SlotIndex = self.BarSlotIndex,
    }
end

---数据变了：同步源的拖拽数据 + 两个组件贴回格子
function WBP_HospitalPropBarItem:RefreshDragData()
    self:EnsureDragComp()
    self:EnsureDropComp()
    local Comp = self.SrcComp
    if Comp ~= nil and UE.IsValid(Comp) then
        -- RegisterDragDropData 只生效一次，之后数据变化一律用 SetData 更新
        pcall(function() Comp:SetData(self:BuildDragData() or {}) end)
    end
    BackpackDrop.SyncCellComps({ self })
end

function WBP_HospitalPropBarItem:CleanDragState()
    self.bPanelDrag = false
    self.bSelfDrag = false
    self.SelfDragData = nil
end

---会话开起来（BackpackDrop 把源扩成全屏之后回调）
---@param InData table
function WBP_HospitalPropBarItem:OnDragSessionStarted(InData)
    local Data = InData or self:BuildDragData()
    if Data == nil then
        return
    end

    local Panel = WBP_HospitalPropBarItem.GetPackPanel()
    if Panel ~= nil then
        self.bPanelDrag = Panel:OnBarDragStarted(self, Data) and true or false
        if self.bPanelDrag then
            return
        end
    end

    -- 面板关着：只剩「丢到地上」
    self.bSelfDrag = true
    self.SelfDragData = Data
    ugcprint('[HOSPITAL_PROP_BAR] 起拖（面板关着）：' .. tostring(Data.Name))
end

---指针进入本格
---落点回调不能拿 self.bPanelDrag 当门槛：那是「本格作为拖拽源」的状态，
---本格作为落点时恒为 false，会把拖到道具栏 / 道具栏之间交换全部吞掉。
---会话有没有进行由面板自己的 DragData 判断（OnCellDragEntered/Leaved 内部已守卫）。
function WBP_HospitalPropBarItem:DragComp_Entered(InData)
    local Panel = WBP_HospitalPropBarItem.GetPackPanel()
    if Panel ~= nil then
        Panel:OnCellDragEntered(self, InData)
    elseif BackpackDrop.GetActiveDragData() ~= nil then
        -- 面板关着时没有面板高亮，自己点亮落点框，给拖拽一个落点反馈
        pcall(function() self:SetDropHighlight(true) end)
    end
end

---指针离开本格
function WBP_HospitalPropBarItem:DragComp_Leaved(InData)
    local Panel = WBP_HospitalPropBarItem.GetPackPanel()
    if Panel ~= nil then
        Panel:OnCellDragLeaved(self, InData)
    else
        pcall(function() self:SetDropHighlight(false) end)
    end
end

---落在本格上松手：面板开着时交给面板走 FinishDragSession（否则会留下
---DragData / BarInDropMode 残留，之后所有拖拽都失效）。
---面板关着时改走道具栏自己的纯 UI 换位：SwapBarSlots 只改显示顺序，
---不需要背包面板；拖到空白处仍由源侧的 OnDroppedOutside 丢到地上。
function WBP_HospitalPropBarItem:DragComp_Success(InData)
    BackpackDrop.ClearActiveDrag()
    local Panel = WBP_HospitalPropBarItem.GetPackPanel()
    if Panel ~= nil then
        Panel:OnCellDragSuccess(self, InData)
    else
        local Data = BackpackDrop.GetActiveDragData()
        local Bar = self.OwnerBar
        local From = Data ~= nil and tonumber(Data.SlotIndex) or nil
        local To = tonumber(self.BarSlotIndex)
        local Swapped = false
        if Data ~= nil and Data.Source == 'Bar' and Bar ~= nil and UE.IsValid(Bar)
            and From ~= nil and To ~= nil and From ~= To then
            Swapped = Bar:SwapBarSlots(From, To) == true
            if Swapped then
                ugcprint('[HOSPITAL_PROP_BAR] 道具栏换位（面板关着）：'
                    .. tostring(From) .. ' ↔ ' .. tostring(To))
            end
        end
        pcall(function() self:SetDropHighlight(false) end)
        -- 必须先结束会话再刷新：拖拽会话还在时 RefreshWeapons 会走「拖拽中不重建」的
        -- 守卫直接返回（签名也不更新），顺序反了就表现为「数据换了、界面不动」。
        BackpackDrop.EndDrag()
        if Swapped and Bar ~= nil and UE.IsValid(Bar) then
            Bar:RefreshWeapons()
            pcall(function() Bar:RefreshSelection() end)
        end
    end
    self:CleanDragState()
end

---引擎真正起拖（拖影已按格子几何定好起点）后才把源扩成全屏跟手
function WBP_HospitalPropBarItem:OnSourceDragStarted(InData)
    BackpackDrop.OnDragStarted()
end

---源组件松手但没落在任何格子上
function WBP_HospitalPropBarItem:OnSourceDragSuccess(InData)
    BackpackDrop.OnSourceDragSuccess(self.SrcComp)
end

---源组件被取消
function WBP_HospitalPropBarItem:OnSourceDragCanceled(InData)
    BackpackDrop.OnSourceDragCanceled(self.SrcComp)
end

---源组件把「按下-抬起无移动」判成点击：走原有切枪逻辑
function WBP_HospitalPropBarItem:OnSourceDragClicked()
    -- 轻点也会先被按下轮询判成一次会话：先收掉全屏源 / 落点，再走原有切枪逻辑
    BackpackDrop.EndDrag()
    self:Button_Click_OnClicked()
end

---拖到空白处松手（由 BackpackDrop 收尾后回调）
function WBP_HospitalPropBarItem:OnDroppedOutside()
    if self.bPanelDrag then
        local Panel = WBP_HospitalPropBarItem.GetPackPanel()
        if Panel ~= nil then
            Panel:OnSceneDropSuccess(nil)
            self:CleanDragState()
            return
        end
    end
    self:OnSelfSceneDropSuccess(nil)
end

---拖拽被引擎取消
function WBP_HospitalPropBarItem:OnDragCanceledByEngine()
    if self.bPanelDrag then
        local Panel = WBP_HospitalPropBarItem.GetPackPanel()
        if Panel ~= nil then
            Panel:OnCellDragCanceled(self, nil)
        end
    end
    self:CleanDragState()
end

---会话结束（BackpackDrop.EndDrag 回调）
function WBP_HospitalPropBarItem:OnDragFinished()
    self:CleanDragState()
end

function WBP_HospitalPropBarItem:Destruct()
    BackpackDrop.UnregisterDragCell(self)
    for _, Key in ipairs({ 'SrcComp', 'DropComp' }) do
        local Comp = self[Key]
        if Comp ~= nil and UE.IsValid(Comp) then
            pcall(function() Comp:RemoveFromParent() end)
        end
        self[Key] = nil
    end
end

---面板关着时在空白处松手：丢到地上
---@param InData table|nil
function WBP_HospitalPropBarItem:OnSelfSceneDropSuccess(InData)
    local Data = self.SelfDragData or self:BuildDragData()
    if self.SelfDragData == nil then
        self:CleanDragState()
        return
    end
    self:CleanDragState()

    if Data == nil then
        return
    end
    if not BackpackDrop.CanDropTo(Data, 'Scene', nil) then
        ugcprint('[HOSPITAL_PROP_BAR] 引擎判定该物品不可丢弃，取消：' .. tostring(Data.Name))
        return
    end

    local Dropped = BackpackDrop.ToScene(Data)
    ugcprint('[HOSPITAL_PROP_BAR] 丢到场景=' .. tostring(Dropped))

    local OwnerBar = self.OwnerBar
    if Dropped and OwnerBar ~= nil and UE.IsValid(OwnerBar) then
        UGCTimerUtility.CreateLuaTimer(0.6, function()
            if UE.IsValid(OwnerBar) then
                OwnerBar:RefreshWeapons()
            end
        end, false, 'PropBarDropRefresh')
    end
end

---委托分发：绑定的是“按名字查当前函数”，而不是绑定当时的函数对象，
---这样热重载替换类方法后，已创建的控件也能走到新逻辑
---@param InObject table 控件实例
---@param InMethodName string 方法名
local function Dispatch(InObject, InMethodName, ...)
    if InObject == nil then
        return
    end
    local Method = InObject[InMethodName]
    if Method then
        return Method(InObject, ...)
    end
end


function WBP_HospitalPropBarItem:LuaInit()
    if self.bInitDoOnce then
        return
    end

    self.bInitDoOnce = true

    self.Button_Click.OnClicked:Add(function(InObject)
        Dispatch(InObject, 'Button_Click_OnClicked')
    end, self)
    -- 拖放落点靠 hover 判定：鼠标在哪个格子上就是哪个格子，不用换算坐标
    if self.Button_Click.OnHovered then
        self.Button_Click.OnHovered:Add(function(InObject)
            Dispatch(InObject, 'Cell_OnHoverChanged', true)
        end, self)
    end
    if self.Button_Click.OnUnhovered then
        self.Button_Click.OnUnhovered:Add(function(InObject)
            Dispatch(InObject, 'Cell_OnHoverChanged', false)
        end, self)
    end
end


return WBP_HospitalPropBarItem
