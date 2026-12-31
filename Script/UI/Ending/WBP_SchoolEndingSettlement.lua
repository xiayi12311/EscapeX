-- 本文件遵循 EscapeX 项目的授权约定。
-- 学校通关结算主界面：展示通关标题、校门毕业合影（支持点击全屏放大预览）、全队成员名单与返回大厅入口。

---@class WBP_SchoolEndingSettlement_C:UUserWidget
---@field Text_Title UTextBlock
---@field Text_Subtitle UTextBlock
---@field Text_Status UTextBlock
---@field CP_GroupPhoto UCanvasPanel
---@field Img_GroupPhoto UImage
---@field Text_GroupPhotoCaption UTextBlock
---@field Btn_GroupPhotoZoom UButton
---@field Scroll_Players UScrollBox
---@field VB_Players UVerticalBox
---@field Text_EndingNote UTextBlock
---@field Btn_ReturnLobby UButton
---@field CP_GroupPhotoPreview UCanvasPanel
---@field Btn_GroupPhotoPreviewBackdrop UButton
---@field Img_GroupPhotoPreview UImage
---@field Btn_GroupPhotoPreviewClose UButton
--Edit Below--
local EndingConfig = UGCGameSystem.UGCRequire('Script.Gameplay.Ending.EndingConfig')
local Sfx = UGCGameSystem.UGCRequire('Script.Gameplay.SFX.SfxService')
local WBP_SchoolEndingSettlement = {}

-- 校验引擎对象引用当前是否仍然有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 首次构建时绑定合照放大预览与返回大厅按钮委托。
function WBP_SchoolEndingSettlement:Construct()
    if self.bButtonsBound then return end
    self.bButtonsBound = true
    if valid(self.Btn_GroupPhotoZoom) then
        self.Btn_GroupPhotoZoom.OnClicked:Add(self.OpenGroupPhotoPreview, self)
    end
    if valid(self.Btn_GroupPhotoPreviewBackdrop) then
        self.Btn_GroupPhotoPreviewBackdrop.OnClicked:Add(self.CloseGroupPhotoPreview, self)
    end
    if valid(self.Btn_GroupPhotoPreviewClose) then
        self.Btn_GroupPhotoPreviewClose.OnClicked:Add(self.CloseGroupPhotoPreview, self)
    end
    if valid(self.Btn_ReturnLobby) then
        self.Btn_ReturnLobby.OnClicked:Add(self.OnReturnLobbyClicked, self)
    end
end

-- 将本地抓拍的 RenderTarget2D 绑定至合照相框动态材质（参数名 MainTexture），无贴图时保留占位底色。
function WBP_SchoolEndingSettlement:SetGroupPhoto(texture)
    self:CloseGroupPhotoPreview()
    self.CapturedTexture = valid(texture) and texture or nil
    if not valid(self.Img_GroupPhoto) then
        ugcprint('[EndingSettlement] ERROR: Img_GroupPhoto widget missing')
        return false
    end

    local mat = self.PhotoMaterial
    if not valid(mat) then
        local matPath = UGCGameSystem.GetUGCResourcesFullPath(EndingConfig.Assets.PhotoMaterialPath)
        mat = UGCObjectUtility.LoadObject(matPath)
    end
    if not valid(mat) then
        ugcprint('[EndingSettlement] ERROR: cannot load PhotoMaterial ' .. tostring(EndingConfig.Assets.PhotoMaterialPath))
        return false
    end

    if self.CapturedTexture then
        self.Img_GroupPhoto:SetBrushFromMaterial(mat)
        local mid = self.Img_GroupPhoto:GetDynamicMaterial()
        if not valid(mid) then
            ugcprint('[EndingSettlement] ERROR: GetDynamicMaterial failed on Img_GroupPhoto')
            return false
        end
        mid:SetTextureParameterValue('MainTexture', self.CapturedTexture)
        self.GroupPhotoMID = mid
        if valid(self.Text_GroupPhotoCaption) then
            self.Text_GroupPhotoCaption:SetText(EndingConfig.Settlement.PhotoCaptionReady)
        end
        return true
    end

    self.GroupPhotoMID = nil
    if valid(self.Text_GroupPhotoCaption) then
        self.Text_GroupPhotoCaption:SetText(EndingConfig.Settlement.PhotoCaptionMissing)
    end
    return false
end

-- 打开全屏合照放大预览层；未成功抓拍合照时不弹出空白预览。
function WBP_SchoolEndingSettlement:OpenGroupPhotoPreview()
    if not valid(self.GroupPhotoMID) or not valid(self.CP_GroupPhotoPreview) then return end
    Sfx.PlayLocal(self:GetOwningPlayer(), 'S_Tap')
    if valid(self.Img_GroupPhotoPreview) then
        self.Img_GroupPhotoPreview:SetBrushFromMaterial(self.GroupPhotoMID)
    end
    self.CP_GroupPhotoPreview:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
end

-- 关闭全屏合照放大预览层。
function WBP_SchoolEndingSettlement:CloseGroupPhotoPreview()
    if valid(self.CP_GroupPhotoPreview) then
        self.CP_GroupPhotoPreview:SetVisibility(ESlateVisibility.Collapsed)
    end
end

-- 响应「返回大厅」点击，防止玩家连点重复触发退局。
function WBP_SchoolEndingSettlement:OnReturnLobbyClicked()
    if self.bReturnTriggered then return end
    self.bReturnTriggered = true
    Sfx.PlayLocal(self:GetOwningPlayer(), 'S_Tap')
    if self.OnReturnLobby then
        self.OnReturnLobby()
    end
end

-- 用服务端结算快照与本地抓拍合照初始化整张通关结算面板。
-- 参数 snapshot 包含 Players 列表，photoTexture 可为 nil，onReturnLobby 为退局回调。
function WBP_SchoolEndingSettlement:InitUI(snapshot, photoTexture, onReturnLobby)
    self.bReturnTriggered = false
    self.OnReturnLobby = onReturnLobby
    snapshot = snapshot or {}
    local players = snapshot.Players or {}

    if valid(self.Text_Title) then
        self.Text_Title:SetText(EndingConfig.Settlement.Title)
    end
    if valid(self.Text_Subtitle) then
        self.Text_Subtitle:SetText(EndingConfig.Settlement.Subtitle)
    end
    if valid(self.Text_Status) then
        local count = #players
        local status = (count > 0)
            and string.format('✓ %d名同学顺利逃脱', count)
            or EndingConfig.Settlement.DefaultStatus
        self.Text_Status:SetText(status)
    end
    if valid(self.Text_EndingNote) then
        self.Text_EndingNote:SetText(EndingConfig.Settlement.EndingNote)
    end

    self:SetGroupPhoto(photoTexture)

    if not valid(self.VB_Players) then
        ugcprint('[EndingSettlement] ERROR: VB_Players missing')
        return
    end
    self.VB_Players:ClearChildren()
    if valid(self.Scroll_Players) then
        self.Scroll_Players:ScrollToStart()
    end

    local pc = self:GetOwningPlayer() or UGCGameSystem.GetLocalPlayerController()
    local localKey = valid(pc) and UGCGameSystem.GetPlayerKeyByPlayerController(pc) or nil
    local rowClass = self.PlayerRowClass
    if not valid(rowClass) then
        rowClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(EndingConfig.Assets.PlayerRowWidgetPath))
    end
    if not valid(rowClass) then
        ugcprint('[EndingSettlement] ERROR: cannot load PlayerRowClass ' .. tostring(EndingConfig.Assets.PlayerRowWidgetPath))
        return
    end

    for index, row in ipairs(players) do
        local item = UserWidget.NewWidgetObjectBP(pc, rowClass)
        if valid(item) then
            local isLocal = localKey ~= nil and tostring(row.PlayerKey) == tostring(localKey)
            if item.InitRow then
                item:InitRow(index, row, isLocal)
            end
            local slot = self.VB_Players:AddChildToVerticalBox(item)
            if valid(slot) and slot.SetPadding then
                slot:SetPadding({Left = 0, Top = 0, Right = 0, Bottom = 8})
            end
        end
    end
end

-- 销毁时清理预览与回调引用，避免保留外部闭包。
function WBP_SchoolEndingSettlement:Destruct()
    self:CloseGroupPhotoPreview()
    self.GroupPhotoMID = nil
    self.CapturedTexture = nil
    self.OnReturnLobby = nil
end

return WBP_SchoolEndingSettlement
