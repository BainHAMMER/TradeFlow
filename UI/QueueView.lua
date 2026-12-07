local _, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- Нижняя правая панель: вкладки «Очередь крафта» и «Список покупок»
-------------------------------------------------------------------------------
local ROW_H = 25
local VISIBLE_ROWS = 6

function ns.CreateTabButton(parent, width, height, text)
	local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
	btn:SetSize(width, height)
	btn:SetBackdrop({
		bgFile = "Interface\\Buttons\\WHITE8X8",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 10,
		insets = { left = 2, right = 2, top = 2, bottom = 2 },
	})
	btn.hl = btn:CreateTexture(nil, "HIGHLIGHT")
	btn.hl:SetPoint("TOPLEFT", 2, -2)
	btn.hl:SetPoint("BOTTOMRIGHT", -2, 2)
	btn.hl:SetColorTexture(1, 0.82, 0.2, 0.12)

	btn.activeBar = btn:CreateTexture(nil, "ARTWORK")
	btn.activeBar:SetHeight(2)
	btn.activeBar:SetPoint("BOTTOMLEFT", 3, 2)
	btn.activeBar:SetPoint("BOTTOMRIGHT", -3, 2)
	btn.activeBar:SetColorTexture(0.95, 0.78, 0.22, 0.95)
	btn.activeBar:Hide()

	btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	btn.label:SetPoint("LEFT", 6, 0)
	btn.label:SetPoint("RIGHT", -6, 0)
	btn.label:SetJustifyH("CENTER")
	btn.label:SetWordWrap(false)
	if text then
		btn.label:SetText(text)
	end
	btn.SetText = function(self, t)
		self.label:SetText(t)
	end
	return btn
end

function ns.SetTabButtonActive(btn, active)
	if not btn then
		return
	end
	if active then
		btn:SetBackdropColor(0.22, 0.17, 0.08, 0.98)
		btn:SetBackdropBorderColor(0.85, 0.68, 0.22, 1.0)
		btn.label:SetTextColor(1.0, 0.86, 0.28)
		btn.activeBar:Show()
	else
		btn:SetBackdropColor(0.08, 0.075, 0.065, 0.85)
		btn:SetBackdropBorderColor(0.32, 0.27, 0.18, 0.75)
		btn.label:SetTextColor(0.68, 0.64, 0.56)
		btn.activeBar:Hide()
	end
end

function ns:CreateQueueAndShoppingView(parent)
	local f = CreateFrame("Frame", nil, parent)
	f:SetAllPoints()

	-- Кнопки переключения вкладок (Очередь крафта / Список покупок)
	local tabQueue = ns.CreateTabButton(f, 175, 22)
	tabQueue:SetPoint("TOPLEFT", 8, -6)
	f.tabQueue = tabQueue

	local tabShop = ns.CreateTabButton(f, 175, 22)
	tabShop:SetPoint("LEFT", tabQueue, "RIGHT", 6, 0)
	f.tabShop = tabShop

	f.activeMode = "queue" -- "queue" | "shopping"
	ns.SetTabButtonActive(tabQueue, true)
	ns.SetTabButtonActive(tabShop, false)

	local function SelectMode(mode)
		f.activeMode = mode
		f.offset = 0
		ns.SetTabButtonActive(tabQueue, mode == "queue")
		ns.SetTabButtonActive(tabShop, mode == "shopping")
		ns:RefreshQueueAndShoppingView()
	end
	tabQueue:SetScript("OnClick", function() SelectMode("queue") end)
	tabShop:SetScript("OnClick", function() SelectMode("shopping") end)

	-- Область прокрутки строк
	local listBox = CreateFrame("Frame", nil, f, "BackdropTemplate")
	listBox:SetPoint("TOPLEFT", 8, -32)
	listBox:SetPoint("BOTTOMRIGHT", -8, 34)
	ns.StylePanel(listBox, 0.05, 0.05, 0.05, 0.85, 0.42, 0.35, 0.22, 0.9)
	listBox:EnableMouseWheel(true)

	f.offset = 0
	f.rows = {}

	local function ScrollQueueByDelta(delta)
		local count = (f.activeMode == "queue") and #ns:GetQueue() or #(f.shoppingCache or {})
		local maxOff = math.max(0, count - VISIBLE_ROWS)
		f.offset = math.max(0, math.min(maxOff, f.offset - delta))
		ns:RenderQueueOrShoppingRows()
	end

	listBox:SetScript("OnMouseWheel", function(_, delta)
		ScrollQueueByDelta(delta)
	end)

	f.scrollBar = ns.CreateListScrollBar(listBox, {
		onWheel = ScrollQueueByDelta,
		onValueChanged = function(newOff)
			local count = (f.activeMode == "queue") and #ns:GetQueue() or #(f.shoppingCache or {})
			local maxOff = math.max(0, count - VISIBLE_ROWS)
			newOff = math.max(0, math.min(maxOff, newOff))
			if newOff ~= f.offset then
				f.offset = newOff
				ns:RenderQueueOrShoppingRows()
			end
		end,
	})

	f.emptyLabel = listBox:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	f.emptyLabel:SetPoint("CENTER", 0, 0)
	f.emptyLabel:SetWidth(420)

	for i = 1, VISIBLE_ROWS do
		local row = CreateFrame("Button", nil, listBox)
		row:SetHeight(ROW_H)
		row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * ROW_H)
		row:SetPoint("TOPRIGHT", -16, -4 - (i - 1) * ROW_H)

		row.bg = row:CreateTexture(nil, "BACKGROUND")
		row.bg:SetAllPoints()
		row.bg:SetColorTexture(0.14, 0.12, 0.09, (i % 2 == 0) and 0.45 or 0.22)

		row.hl = row:CreateTexture(nil, "HIGHLIGHT")
		row.hl:SetAllPoints()
		row.hl:SetColorTexture(1, 0.82, 0.2, 0.14)

		row.icon = row:CreateTexture(nil, "ARTWORK")
		row.icon:SetSize(21, 21)
		row.icon:SetPoint("LEFT", 4, 0)
		row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

		row.title = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		row.title:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -1)
		row.title:SetPoint("RIGHT", -130, 0)
		row.title:SetJustifyH("LEFT")
		row.title:SetWordWrap(false)

		row.sub = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.sub:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 6, 1)
		row.sub:SetPoint("RIGHT", -90, 0)
		row.sub:SetJustifyH("LEFT")
		row.sub:SetWordWrap(false)

		row.delBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
		row.delBtn:SetSize(20, 20)
		row.delBtn:SetPoint("RIGHT", -4, 0)
		row.delBtn:SetText("X")
		row.delBtn:SetScript("OnClick", function(self)
			local idx = self:GetParent().queueIndex
			if idx then
				ns:QueueRemoveIndex(idx)
			end
		end)

		row.downBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
		row.downBtn:SetSize(20, 20)
		row.downBtn:SetPoint("RIGHT", row.delBtn, "LEFT", -2, 0)
		row.downBtn:SetText("v")
		ns.AttachTooltip(row.downBtn, nil, L["QUEUE_STEP_DOWN_TIP"])
		row.downBtn:SetScript("OnClick", function(self)
			local idx = self:GetParent().queueIndex
			if idx then
				ns:QueueMove(idx, 1)
			end
		end)

		row.upBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
		row.upBtn:SetSize(20, 20)
		row.upBtn:SetPoint("RIGHT", row.downBtn, "LEFT", -2, 0)
		row.upBtn:SetText("^")
		ns.AttachTooltip(row.upBtn, nil, L["QUEUE_STEP_UP_TIP"])
		row.upBtn:SetScript("OnClick", function(self)
			local idx = self:GetParent().queueIndex
			if idx then
				ns:QueueMove(idx, -1)
			end
		end)
		ns.AttachTooltip(row.delBtn, nil, L["QUEUE_STEP_DEL_TIP"])

		row.rightText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.rightText:SetPoint("RIGHT", row.upBtn, "LEFT", -6, 0)
		row.rightText:SetJustifyH("RIGHT")
		row.rightText:SetWordWrap(false)

		row.timeText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.timeText:SetPoint("BOTTOMRIGHT", row.upBtn, "BOTTOMLEFT", -6, -1)
		row.timeText:SetJustifyH("RIGHT")
		row.timeText:SetWordWrap(false)

		row:SetScript("OnClick", function(self)
			if IsModifiedClick and (IsModifiedClick("CHATLINK") or IsModifiedClick("DRESSUP") or IsShiftKeyDown() or IsControlKeyDown()) then
				if self.itemID and ns:HandleItemClick(self.itemID, self.recipeID) then
					return
				end
				if self.recipeID and ns:HandleItemClick(nil, self.recipeID) then
					return
				end
			end
			if self.recipeID and ns.SelectRecipeID then
				ns:SelectRecipeID(self.recipeID)
			elseif self.itemID and f.activeMode == "shopping" and MerchantFrame and MerchantFrame:IsShown() and ns.BuyVendorShoppingList then
				ns:BuyVendorShoppingList(self.itemID)
			end
		end)
		row:SetScript("OnEnter", function(self)
			if self.recipeID then
				ns:ShowRecipeTooltip(self, self.recipeID)
			elseif self.itemID then
				ns:ShowItemTooltip(self, self.itemID)
			end
		end)
		row:SetScript("OnLeave", GameTooltip_Hide)

		f.rows[i] = row
	end

	-- Нижняя панель кнопок режима «Очередь» (безопасное переключение профессии через TradeFlowSecureProfProxy на UIParent)
	local processBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	processBtn:SetSize(168, 24)
	processBtn:SetPoint("BOTTOMLEFT", 8, 5)
	processBtn:RegisterForClicks("AnyUp")
	processBtn:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(self:GetText() or L["QUEUE_PROCESS"], 1, 0.82, 0)
		GameTooltip:AddLine(L["QUEUE_PROCESS_TIP"], 0.9, 0.9, 0.9, true)
		GameTooltip:Show()
		if self.pendingSkillLine and ns.AttachSecureProfProxy then
			ns:AttachSecureProfProxy(self, self.pendingSkillLine)
		end
	end)
	processBtn:SetScript("OnLeave", function(self)
		if not (ns.IsSecureProfProxyOwner and ns:IsSecureProfProxyOwner(self)) then
			GameTooltip_Hide()
		end
	end)
	processBtn:SetScript("OnClick", function(self)
		if self.pendingSkillLine then
			ns:SwitchToProfession(self.pendingSkillLine)
			local attached = ns.AttachSecureProfProxy and ns:AttachSecureProfProxy(self, self.pendingSkillLine)
			if ((InCombatLockdown and InCombatLockdown()) or not attached) and ns.Print then
				ns:Print(string.format(L["CRAFT_OPEN_PROF_MSG"], ns:GetProfessionName(self.pendingSkillLine)))
			end
		else
			ns:ProcessQueue()
		end
	end)
	f.processBtn = processBtn

	local clearBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	clearBtn:SetSize(80, 24)
	clearBtn:SetPoint("LEFT", processBtn, "RIGHT", 6, 0)
	clearBtn:SetText(L["QUEUE_CLEAR"])
	ns.AttachTooltip(clearBtn, L["QUEUE_CLEAR"], L["QUEUE_CLEAR_TIP"])
	clearBtn:SetScript("OnClick", function()
		ns:QueueClear()
	end)
	f.clearBtn = clearBtn

	local queueTotal = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	queueTotal:SetPoint("LEFT", clearBtn, "RIGHT", 8, 0)
	queueTotal:SetPoint("RIGHT", f, "BOTTOMRIGHT", -10, 17)
	queueTotal:SetJustifyH("RIGHT")
	queueTotal:SetWordWrap(false)
	f.queueTotal = queueTotal

	-- Нижняя панель кнопок режима «Список покупок»
	local shopTotal = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	shopTotal:SetPoint("BOTTOMLEFT", 10, 11)
	shopTotal:SetJustifyH("LEFT")
	f.shopTotal = shopTotal

	local searchAHBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	searchAHBtn:SetSize(110, 24)
	searchAHBtn:SetPoint("BOTTOMRIGHT", -8, 5)
	searchAHBtn:SetText(L["BTN_SEARCH_AH"])
	ns.AttachTooltip(searchAHBtn, L["BTN_SEARCH_AH"], L["SHOP_SEARCH_AH_TIP"])
	searchAHBtn:SetScript("OnClick", function()
		ns:SearchShoppingListOnAH()
	end)
	f.searchAHBtn = searchAHBtn

	local syncAtrBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	syncAtrBtn:SetSize(145, 24)
	syncAtrBtn:SetPoint("RIGHT", searchAHBtn, "LEFT", -4, 0)
	syncAtrBtn:SetText(L["BTN_SYNC_ATR"])
	ns.AttachTooltip(syncAtrBtn, L["BTN_SYNC_ATR"], L["SHOP_SYNC_ATR_TIP"])
	syncAtrBtn:SetScript("OnClick", function()
		ns:SyncAuctionatorShoppingList(false)
	end)
	f.syncAtrBtn = syncAtrBtn

	local buyVendorBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	buyVendorBtn:SetSize(145, 24)
	buyVendorBtn:SetPoint("RIGHT", syncAtrBtn, "LEFT", -4, 0)
	buyVendorBtn:SetText(L["VENDOR_BUY_BTN"])
	buyVendorBtn:SetScript("OnClick", function()
		if ns.BuyVendorShoppingList then
			ns:BuyVendorShoppingList()
		end
	end)
	buyVendorBtn:Hide()
	f.buyVendorBtn = buyVendorBtn

	local withdrawBankBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	withdrawBankBtn:SetSize(145, 24)
	withdrawBankBtn:SetPoint("RIGHT", syncAtrBtn, "LEFT", -4, 0)
	withdrawBankBtn:SetText(L["BANK_WITHDRAW_BTN"])
	withdrawBankBtn:SetScript("OnClick", function()
		if ns.WithdrawBankShoppingList then
			ns:WithdrawBankShoppingList()
		end
	end)
	withdrawBankBtn:Hide()
	f.withdrawBankBtn = withdrawBankBtn

	local learnTrainerBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	learnTrainerBtn:SetSize(155, 24)
	learnTrainerBtn:SetPoint("BOTTOMRIGHT", -8, 5)
	learnTrainerBtn:SetText(L["TRAINER_LEARN_BTN"])
	learnTrainerBtn:SetScript("OnClick", function()
		if ns.LearnQueuedTrainerRecipes then
			ns:LearnQueuedTrainerRecipes()
		end
	end)
	learnTrainerBtn:Hide()
	f.learnTrainerBtn = learnTrainerBtn

	f:RegisterEvent("PLAYER_REGEN_ENABLED")
	f:SetScript("OnEvent", function(_, ev)
		if ev == "PLAYER_REGEN_ENABLED" and f:IsVisible() then
			ns:RefreshQueueAndShoppingView()
		end
	end)

	self.queueView = f
	return f
end

function ns:RenderQueueOrShoppingRows()
	local f = self.queueView
	if not f then
		return
	end

	if f.activeMode == "queue" then
		local queue = self:GetQueue()
		if f.scrollBar then
			f.scrollBar:Sync(#queue, VISIBLE_ROWS, f.offset)
		end
		f.emptyLabel:SetText(L["QUEUE_EMPTY"])
		f.emptyLabel:SetShown(#queue == 0)

		for i = 1, VISIBLE_ROWS do
			local row = f.rows[i]
			local qIdx = i + f.offset
			local step = queue[qIdx]
			row.queueIndex = step and qIdx or nil
			row.recipeID = step and step.recipeID or nil
			row.itemID = nil

			if step then
				row:Show()
				if row._layoutMode ~= "queue" then
					row._layoutMode = "queue"
					row.upBtn:Show()
					row.downBtn:Show()
					row.delBtn:Show()
					row.rightText:ClearAllPoints()
					row.rightText:SetPoint("TOPRIGHT", row.upBtn, "TOPLEFT", -6, 1)
					row.timeText:ClearAllPoints()
					row.timeText:SetPoint("BOTTOMRIGHT", row.upBtn, "BOTTOMLEFT", -6, -1)
					row.timeText:Show()
					row.title:ClearAllPoints()
					row.title:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -1)
					row.title:SetPoint("RIGHT", row.rightText, "LEFT", -6, 0)
					row.sub:ClearAllPoints()
					row.sub:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 6, 1)
					row.sub:SetPoint("RIGHT", row.timeText, "LEFT", -6, 0)
				end

				local name, icon, outItemID, _, _, hex = self:GetRecipeDisplay(step.recipeID)
				row.itemID = outItemID
				row.icon:SetTexture(icon)

				local prefix = step.isSubcraft and L["QUEUE_SUBCRAFT_BADGE"] or ""
				local altTag = (step.forAlt and step.forAlt ~= "")
					and (" " .. string.format(L["QUEUE_FOR_ALT_BADGE"], step.forAlt)) or ""
				row.title:SetText(string.format("%s%s%s|r |cffffd100x%d|r%s", prefix, hex or "|cffffffff", name, step.count or 1, altTag))

				local rec = self:GetRecipeRecord(step.recipeID)
				local stepSL = (rec and rec.skillLine) or step.skillLine
				if stepSL then
					step.skillLine = stepSL
				end
				local readyCrafts, state, extra = self:GetQueueStepStatus(step)
				local statusStr
				if state == "ready" then
					statusStr = string.format(L["QUEUE_STATUS_READY"], readyCrafts)
				elseif state == "partial" then
					statusStr = string.format(L["QUEUE_STATUS_PARTIAL"], readyCrafts, step.count)
				elseif state == "other_prof" then
					statusStr = string.format(L["QUEUE_STATUS_OTHER_PROF"], self:GetProfessionName(stepSL))
				elseif state == "unlearned" then
					statusStr = L["QUEUE_STATUS_UNLEARNED"]
				elseif state == "cooldown" then
					statusStr = string.format(L["QUEUE_STATUS_COOLDOWN"], ns.FormatCooldown(extra or 0))
				else
					statusStr = L["QUEUE_STATUS_WAIT"]
				end
				row.sub:SetText(statusStr)
				row.rightText:SetText(self:GetProfessionName(stepSL))
				local castSec = self.GetRecipeCastTime and self:GetRecipeCastTime(step.recipeID)
				if castSec then
					row.timeText:SetText("|cff88ccff" .. ns.FormatDuration(castSec * (step.count or 1)) .. "|r")
				else
					row.timeText:SetText("")
				end
			else
				row:Hide()
			end
		end
	else
		local list = f.shoppingCache or {}
		if f.scrollBar then
			f.scrollBar:Sync(#list, VISIBLE_ROWS, f.offset)
		end
		f.emptyLabel:SetText(f.shoppingBankOnly and L["SHOPPING_ONLY_BANK"] or L["SHOPPING_EMPTY"])
		f.emptyLabel:SetShown(#list == 0)

		for i = 1, VISIBLE_ROWS do
			local row = f.rows[i]
			local item = list[i + f.offset]
			row.queueIndex = nil
			row.recipeID = nil
			row.itemID = item and item.itemID or nil

			if item then
				row:Show()
				if row._layoutMode ~= "shopping" then
					row._layoutMode = "shopping"
					row.upBtn:Hide()
					row.downBtn:Hide()
					row.delBtn:Hide()
					row.timeText:SetText("")
					row.timeText:Hide()
					row.rightText:ClearAllPoints()
					row.rightText:SetPoint("RIGHT", -8, 0)
					row.title:ClearAllPoints()
					row.title:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -1)
					row.title:SetPoint("RIGHT", row.rightText, "LEFT", -6, 0)
					row.sub:ClearAllPoints()
					row.sub:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 6, 1)
					row.sub:SetPoint("RIGHT", row.rightText, "LEFT", -6, 0)
				end

				-- Отображение реального предмета из клиента по его itemID
				local name, icon, _, _, _, hex = self:GetItemDisplay(item.itemID)
				row.icon:SetTexture(icon)
				local buyCount = (item.toBuy ~= nil) and item.toBuy or item.missing
				local isAltOnly = (buyCount <= 0 and item.altQueued and item.altQueued > 0)
				if isAltOnly then
					row.title:SetText(string.format("%s%s|r |cff66ccffx%d|r", hex or "|cffffffff", name, item.altQueued))
				else
					row.title:SetText(string.format("%s%s|r |cffff6666x%d|r", hex or "|cffffffff", name, buyCount))
				end

				local extraText = ""
				if item.inMail and item.inMail > 0 then
					extraText = extraText .. string.format(L["SHOPPING_MAIL_INFO"], item.inMail)
				end
				local includeAlts = ns.db and ns.db.options and ns.db.options.profitIncludeAlts == true
				if includeAlts and item.altQueued and item.altQueued > 0 and item.altQueueChar then
					extraText = extraText .. string.format(L["SHOPPING_ALT_QUEUE_INFO"], item.altQueued, item.altQueueChar)
				end
				if includeAlts and item.altTotal and item.altTotal > 0 and item.alts and item.alts[1] then
					extraText = extraText .. string.format(L["SHOPPING_ALT_INFO"], item.altTotal, item.alts[1].name)
				end
				local srcLabel = (item.source == "vendor" and ("|cff40ff40" .. L["SOURCE_VENDOR"] .. "|r"))
					or (item.source == "ah" and ("|cffffd100" .. L["SOURCE_AH"] .. "|r"))
					or ("|cffaaaaaa" .. L["SOURCE_UNKNOWN"] .. "|r")

				row.sub:SetText(string.format(
					L["SHOPPING_ROW_DETAIL"],
					item.need,
					item.inBags,
					item.inBank,
					extraText,
					srcLabel,
					ns.FormatMoney(item.unitPrice)
				))
				if isAltOnly and item.altQueueChar then
					row.rightText:SetText("|cff66ccff[" .. item.altQueueChar .. "]|r")
				else
					row.rightText:SetText(ns.FormatMoney(item.totalCost))
				end
			else
				row:Hide()
			end
		end
	end
end

function ns:RefreshQueueAndShoppingView()
	local f = self.queueView
	if not f or not f:IsVisible() then
		return
	end

	local queue = self:GetQueue()
	local fullShopping, totalShopCost = self:GetShoppingList()
	local shopping = {}
	for _, item in ipairs(fullShopping) do
		local buyQty = item.toBuy ~= nil and item.toBuy or item.missing
		if buyQty > 0 or (item.altQueued and item.altQueued > 0) then
			shopping[#shopping + 1] = item
		end
	end
	f.shoppingCache = shopping
	f.shoppingBankOnly = (#shopping == 0 and #fullShopping > 0)

	f.tabQueue:SetText(string.format(L["TAB_QUEUE"], #queue))
	f.tabShop:SetText(string.format(L["TAB_SHOPPING"], #shopping))
	ns.SetTabButtonActive(f.tabQueue, f.activeMode == "queue")
	ns.SetTabButtonActive(f.tabShop, f.activeMode == "shopping")

	local isQueue = (f.activeMode == "queue")
	local activeCount = isQueue and #queue or #shopping
	local maxOff = math.max(0, activeCount - VISIBLE_ROWS)
	if f.offset > maxOff then
		f.offset = maxOff
	end
	local vendorMatches = (self.GetMerchantShoppingMatches and self:GetMerchantShoppingMatches()) or {}
	local hasVendorMatches = (#vendorMatches > 0)
	local bankMatches = (self.GetBankShoppingMatches and self:GetBankShoppingMatches()) or {}
	local hasBankMatches = (#bankMatches > 0)
	local trainerMatches = (self.GetTrainerQueueMatches and self:GetTrainerQueueMatches()) or {}
	local hasTrainerMatches = (#trainerMatches > 0)

	f.processBtn:SetShown(isQueue)
	f.clearBtn:SetShown(isQueue)
	f.shopTotal:SetShown(not isQueue)
	f.syncAtrBtn:SetShown(not isQueue)
	f.searchAHBtn:SetShown(not isQueue)

	if f.buyVendorBtn then
		f.buyVendorBtn:ClearAllPoints()
		if isQueue then
			f.buyVendorBtn:SetPoint("BOTTOMRIGHT", -8, 5)
		else
			f.buyVendorBtn:SetPoint("RIGHT", f.syncAtrBtn, "LEFT", -4, 0)
		end
		f.buyVendorBtn:SetShown(hasVendorMatches)
	end

	if f.withdrawBankBtn then
		f.withdrawBankBtn:ClearAllPoints()
		if isQueue then
			f.withdrawBankBtn:SetPoint("BOTTOMRIGHT", -8, 5)
		else
			f.withdrawBankBtn:SetPoint("RIGHT", f.syncAtrBtn, "LEFT", -4, 0)
		end
		f.withdrawBankBtn:SetShown(hasBankMatches and not hasVendorMatches)
	end

	if f.learnTrainerBtn then
		f.learnTrainerBtn:ClearAllPoints()
		if isQueue then
			f.learnTrainerBtn:SetPoint("BOTTOMRIGHT", -8, 5)
		else
			f.learnTrainerBtn:SetPoint("RIGHT", f.syncAtrBtn, "LEFT", -4, 0)
		end
		f.learnTrainerBtn:SetShown(hasTrainerMatches and not hasVendorMatches and not hasBankMatches)
	end

	if isQueue then
		local switchProf = nil
		local canCraftAny = false
		local activeClientSL = self.GetActiveClientSkillLine and self:GetActiveClientSkillLine() or nil
		for _, step in ipairs(queue) do
			local ready, state = self:GetQueueStepStatus(step)
			if ready > 0 then
				local stepSL = step.skillLine or (self:GetRecipeRecord(step.recipeID) or {}).skillLine
				if stepSL and activeClientSL ~= stepSL then
					switchProf = stepSL
				elseif state == "ready" or state == "partial" or state == "other_prof" then
					canCraftAny = true
				end
				break
			end
		end
		if switchProf then
			f.processBtn:SetText(string.format(L["QUEUE_SWITCH_PROF"], self:GetProfessionName(switchProf)))
			f.processBtn.pendingSkillLine = switchProf
			f.processBtn:SetEnabled(true)
		else
			f.processBtn:SetText(L["QUEUE_PROCESS"])
			f.processBtn.pendingSkillLine = nil
			f.processBtn:SetEnabled(canCraftAny)
		end
		f.clearBtn:SetEnabled(#queue > 0)
		if f.queueTotal then
			if #queue > 0 then
				local totalSec, hasKnown = 0, false
				for _, step in ipairs(queue) do
					local castSec = self.GetRecipeCastTime and self:GetRecipeCastTime(step.recipeID)
					if castSec then
						hasKnown = true
						totalSec = totalSec + castSec * (step.count or 1)
					end
				end
				if hasKnown then
					local rightBtn = (hasVendorMatches and f.buyVendorBtn)
						or (hasBankMatches and not hasVendorMatches and f.withdrawBankBtn)
						or (hasTrainerMatches and not hasVendorMatches and not hasBankMatches and f.learnTrainerBtn)
						or nil
					f.queueTotal:ClearAllPoints()
					f.queueTotal:SetPoint("LEFT", f.clearBtn, "RIGHT", 8, 0)
					if rightBtn then
						f.queueTotal:SetPoint("RIGHT", rightBtn, "LEFT", -6, 0)
						f.queueTotal:SetJustifyH("CENTER")
						f.queueTotal:SetText("|cffffd100" .. ns.FormatDuration(totalSec) .. "|r")
					else
						f.queueTotal:SetPoint("RIGHT", f, "BOTTOMRIGHT", -10, 17)
						f.queueTotal:SetJustifyH("RIGHT")
						f.queueTotal:SetText(string.format(L["QUEUE_TOTAL_TIME"], ns.FormatDuration(totalSec)))
					end
					f.queueTotal:Show()
				else
					f.queueTotal:Hide()
				end
			else
				f.queueTotal:Hide()
			end
		end
	else
		if f.queueTotal then
			f.queueTotal:Hide()
		end
		local leftMostBtn = (hasVendorMatches and f.buyVendorBtn)
			or (hasBankMatches and not hasVendorMatches and f.withdrawBankBtn)
			or (hasTrainerMatches and not hasVendorMatches and not hasBankMatches and f.learnTrainerBtn)
			or (f.syncAtrBtn and f.syncAtrBtn:IsShown() and f.syncAtrBtn)
			or (f.searchAHBtn and f.searchAHBtn:IsShown() and f.searchAHBtn)
			or nil
		f.shopTotal:ClearAllPoints()
		f.shopTotal:SetPoint("BOTTOMLEFT", 10, 11)
		if leftMostBtn then
			f.shopTotal:SetPoint("RIGHT", leftMostBtn, "LEFT", -6, 0)
		else
			f.shopTotal:SetPoint("RIGHT", -10, 0)
		end
		f.shopTotal:SetJustifyH("LEFT")
		f.shopTotal:SetWordWrap(false)
		f.shopTotal:SetText(string.format(L["SHOPPING_TOTAL"], ns.FormatMoney(totalShopCost)))
	end

	self:RenderQueueOrShoppingRows()
	if self.SyncHoveredProfProxy then
		self:SyncHoveredProfProxy()
	end
end

