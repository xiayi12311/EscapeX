---@class WBP_BackPackCell_C:UUserWidget
---@field Button_Click UButton
---@field CanvasPanel_0 UCanvasPanel
---@field Image_Bg UImage
---@field Image_Border UImage
---@field Image_Icon UImage
---@field Image_IconBg UImage
---@field Text_Badge UTextBlock
---@field Text_Name UTextBlock
---@field Text_Plus UTextBlock
---@field UGCCommonDragDropItem UGCCommonDragDropItem_C
--Edit Below--
local BackpackDrop = UGCGameSystem.UGCRequire('Script.UI.Backpack.BackpackDrop')

local WBP_BackPackCell = { bInitDoOnce = false }

WBP_BackPackCell.OwnerPanel = nil
WBP_BackPackCell.ItemData = nil
WBP_BackPackCell.bSelected = false

local COLOR_BADGE_PENDING = { R = 0.96, G = 0.78, B = 0.24, A = 1 }
local COLOR_ICON_NORMAL = { R = 0.145, G = 0.196, B = 0.270, A = 1 }
local COLOR_ICON_DIM = { R = 0.098, G = 0.125, B = 0.165, A = 1 }
-- 格子外框：常态深色 / 选中亮蓝 / 拖拽落点亮绿
local COLOR_BORDER_NORMAL = { R = 0.170, G = 0.230, B = 0.310, A = 1 }
local COLOR_BORDER_SELECTED = { R = 0.290, G = 0.620, B = 0.980, A = 1 }
local COLOR_BORDER_DROP = { R = 0.360, G = 0.860, B = 0.470, A = 1 }

function WBP_BackPackCell:Construct()
    -- 拖拽源组件盖在格子之上（按下会落在它身上），所以点击也由它转发
    self:EnsureDragComp()
    self:EnsureDropComp()
    self:SetSelected(false)
    self:SetItemData(nil)
end

--------------------------------------------------------------------
-- 拖拽（2026-11-10 PIE 全链路验证通过的方案）
--
-- 每格两个组件：
--   源   SrcComp：常驻、盖住格子、层级 32000，负责被按下 → 由 BackpackDrop 轮询到后扩成全屏
--   落点 DropComp：层级 33000、平时收起，拖拽期间亮出，负责 Entered/Leaved/Success
-- 源盖在按钮之上，所以点击走源的 OnDragClicked 转发给面板。
--------------------------------------------------------------------

---源组件：常驻盖住格子
---@return UUserWidget|nil
function WBP_BackPackCell:EnsureDragComp()
    if self.SrcComp ~= nil and UE.IsValid(self.SrcComp) then
        BackpackDrop.SyncCellComps({ self })
        return self.SrcComp
    end
    local Comp = BackpackDrop.EnsureDragComponent(self)
    if Comp == nil then
        if self.bWarnedNoDragComp ~= true then
            self.bWarnedNoDragComp = true
            ugcprint('[WBP_BackPackCell] 源组件创建失败，拖拽不可用')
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
function WBP_BackPackCell:EnsureDropComp()
    if self.DropComp ~= nil and UE.IsValid(self.DropComp) then
        return self.DropComp
    end
    local Comp = BackpackDrop.EnsureDropComponent(self)
    if Comp == nil then
        return nil
    end
    self.DropComp = Comp
    BackpackDrop.BindDragComponent(Comp, self, {
        Entered = 'OnDropEntered',
        Leaved = 'OnDropLeaved',
        Success = 'OnDropSuccess',
    })
    return Comp
end

---数据变了：源组件的拖拽数据同步 + 两个组件贴回格子
function WBP_BackPackCell:RefreshDragData()
    self:EnsureDragComp()
    self:EnsureDropComp()
    local Comp = self.SrcComp
    if Comp ~= nil and UE.IsValid(Comp) then
        -- RegisterDragDropData 只生效一次，之后数据变化一律用 SetData 更新
        pcall(function() Comp:SetData(self:BuildDragData() or {}) end)
    end
    BackpackDrop.SyncCellComps({ self })
end

---@return table|nil 拖拽数据（空格返回 nil）
function WBP_BackPackCell:BuildDragData()
    local Data = self.ItemData
    if Data == nil then
        return nil
    end
    return {
        Source = 'Backpack',
        Kind = 'BackpackItem',
        Name = Data.Name,
        Icon = Data.Icon,
        ItemID = Data.ItemID,
        Key = Data.WeaponKey,
        DefineID = Data.DefineID,
        CellIndex = self.GridIndex,
    }
end

---会话真的开起来（BackpackDrop 把源扩成全屏之后回调）
---@param InData table 拖拽数据
function WBP_BackPackCell:OnDragSessionStarted(InData)
    if self.OwnerPanel then
        self.OwnerPanel:OnCellDragStarted(self, InData)
    end
end

---指针进入本格
function WBP_BackPackCell:OnDropEntered(InData)
    if self.OwnerPanel then
        self.OwnerPanel:OnCellDragEntered(self, InData)
    end
end

---指针离开本格
function WBP_BackPackCell:OnDropLeaved(InData)
    if self.OwnerPanel then
        self.OwnerPanel:OnCellDragLeaved(self, InData)
    end
end

---在本格松手：唯一落位入口
function WBP_BackPackCell:OnDropSuccess(InData)
    BackpackDrop.ClearActiveDrag()
    if self.OwnerPanel then
        self.OwnerPanel:OnCellDragSuccess(self, InData)
    else
        BackpackDrop.EndDrag()
    end
end

---引擎真正起拖（拖影已按格子几何定好起点）后才把源扩成全屏跟手
function WBP_BackPackCell:OnSourceDragStarted(InData)
    BackpackDrop.OnDragStarted()
end

---源组件松手但没落在任何格子上
function WBP_BackPackCell:OnSourceDragSuccess(InData)
    BackpackDrop.OnSourceDragSuccess(self.SrcComp)
end

---源组件被取消
function WBP_BackPackCell:OnSourceDragCanceled(InData)
    BackpackDrop.OnSourceDragCanceled(self.SrcComp)
end

---源组件把「按下-抬起无移动」判成点击：转发给面板（手机端的点击入口）
function WBP_BackPackCell:OnSourceDragClicked()
    -- 轻点也会先被按下轮询判成一次会话：先把全屏源 / 落点收掉，再转发点击，
    -- 否则要等看门狗 3 秒，期间整屏点击都被源组件吃掉
    BackpackDrop.EndDrag()
    if self.OwnerPanel then
        self.OwnerPanel:OnCellClicked(self)
    end
end

---拖到空白处松手（由 BackpackDrop 收尾后回调）：按丢弃处理
function WBP_BackPackCell:OnDroppedOutside()
    if self.OwnerPanel then
        self.OwnerPanel:OnSceneDropSuccess(nil)
    end
end

---拖拽被引擎取消
function WBP_BackPackCell:OnDragCanceledByEngine()
    if self.OwnerPanel then
        self.OwnerPanel:OnCellDragCanceled(self, nil)
    end
end

---会话结束（BackpackDrop.EndDrag 回调）
function WBP_BackPackCell:OnDragFinished()
    self:SetDropHighlight(false)
end

function WBP_BackPackCell:Destruct()
    BackpackDrop.UnregisterDragCell(self)
    for _, Key in ipairs({ 'SrcComp', 'DropComp' }) do
        local Comp = self[Key]
        if Comp ~= nil and UE.IsValid(Comp) then
            pcall(function() Comp:RemoveFromParent() end)
        end
        self[Key] = nil
    end
end

---设置格子数据；传 nil 表示空格子（显示加号）
---@param InData table|nil 物品/书籍数据
function WBP_BackPackCell:SetItemData(InData)
    self.ItemData = InData

    if InData == nil then
        self.Text_Plus:SetVisibility(ESlateVisibility.HitTestInvisible)
        self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
        self.Image_IconBg:SetVisibility(ESlateVisibility.Collapsed)
        self.Text_Name:SetText('')
        self.Text_Badge:SetVisibility(ESlateVisibility.Collapsed)
        self:RefreshDragData()
        return
    end

    self.Text_Plus:SetVisibility(ESlateVisibility.Collapsed)

    -- 名称与数量同行：手枪弹 ×10
    if (InData.Count or 0) > 1 then
        self.Text_Name:SetText(string.format('%s ×%d', InData.Name or '', InData.Count))
    else
        self.Text_Name:SetText(InData.Name or '')
    end

    -- 图标：有贴图就显示贴图，没有就退回色块占位
    self.Image_IconBg:SetVisibility(ESlateVisibility.HitTestInvisible)
    self.Image_IconBg:SetColorAndOpacity(InData.IsBook and COLOR_ICON_DIM or COLOR_ICON_NORMAL)
    if InData.Icon then
        self.Image_Icon:SetVisibility(ESlateVisibility.HitTestInvisible)
        self.Image_Icon:SetColorAndOpacity({ R = 1, G = 1, B = 1, A = 1 })
        self.Image_Icon:SetBrushImageReference(InData.Icon)
    else
        self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
    end

    -- 角标：待合成 / 已合成 / 未集齐
    if InData.Badge and InData.Badge ~= '' then
        self.Text_Badge:SetText(InData.Badge)
        -- 文本颜色必须传 FSlateColor 结构，普通 {R,G,B,A} 会被转成洋红
        self.Text_Badge:SetColorAndOpacity({ SpecifiedColor = InData.BadgeColor or COLOR_BADGE_PENDING, ColorUseRule = 0 })
        self.Text_Badge:SetVisibility(ESlateVisibility.HitTestInvisible)
    else
        self.Text_Badge:SetVisibility(ESlateVisibility.Collapsed)
    end

    self:RefreshDragData()
end

---选中态
---@param bSelected boolean 是否选中
function WBP_BackPackCell:SetSelected(bSelected)
    self.bSelected = bSelected and true or false
    self.Image_Border:SetColorAndOpacity(self.bSelected and COLOR_BORDER_SELECTED or COLOR_BORDER_NORMAL)
end

---拖拽落点高亮：拖到哪个格子，哪个格子的边框变绿
---@param bHighlight boolean 是否高亮
function WBP_BackPackCell:SetDropHighlight(bHighlight)
    if bHighlight then
        self.Image_Border:SetColorAndOpacity(COLOR_BORDER_DROP)
    else
        self.Image_Border:SetColorAndOpacity(self.bSelected and COLOR_BORDER_SELECTED or COLOR_BORDER_NORMAL)
    end
end

function WBP_BackPackCell:OnCellClicked()
    if self.OwnerPanel then
        self.OwnerPanel:OnCellClicked(self)
    end
end

return WBP_BackPackCell
