local _, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- График истории цен предмета на аукционе (Auctionator + слоты времени суток)
-------------------------------------------------------------------------------
local MAX_POINTS = 21
local CHART_W = 326
local CHART_H = 128

local chartFrame = nil
local chartSpecialRegistered = false

local function GetWeekdayLabel(wday)
	local key = "CHART_WDAY_" .. tostring(wday or 0)
	return L[key] or tostring(wday or "?")
end

local function GetTimeSlotLabel(slotIdx)
	local key = "CHART_SLOT_" .. tostring(slotIdx or 1)
	return L[key] or tostring(slotIdx or "?")
end

local function EnsureChartFrame()
	if chartFrame then
		return chartFrame
	end

	local f = CreateFrame("Frame", "TradeFlowPriceChartFrame", UIParent, "BackdropTemplate")
	f:SetSize(432, 314)
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	if f.SetBackdrop then
		f:SetBackdrop({
			bgFile = "Interface\\Buttons\\WHITE8X8",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 12,
			insets = { left = 3, right = 3, top = 3, bottom = 3 },
		})
		f:SetBackdropColor(0.06, 0.055, 0.045, 0.98)
		f:SetBackdropBorderColor(0.55, 0.45, 0.25, 0.95)
	end
	f:Hide()

	f.icon = f:CreateTexture(nil, "ARTWORK")
	f.icon:SetSize(22, 22)
	f.icon:SetPoint("TOPLEFT", 12, -10)
	f.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	f.title:SetPoint("LEFT", f.icon, "RIGHT", 6, 0)
	f.title:SetPoint("RIGHT", -32, 0)
	f.title:SetJustifyH("LEFT")
	f.title:SetWordWrap(false)

	local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	close:SetScript("OnClick", function() f:Hide() end)

	f.summary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.summary:SetPoint("TOPLEFT", 12, -38)
	f.summary:SetPoint("RIGHT", -12, 0)
	f.summary:SetJustifyH("LEFT")
	f.summary:SetWordWrap(false)

	-- Поле графика с осью Y слева и датами снизу
	local canvas = CreateFrame("Frame", nil, f, "BackdropTemplate")
	canvas:SetSize(CHART_W, CHART_H)
	canvas:SetPoint("TOPRIGHT", -14, -60)
	if canvas.SetBackdrop then
		canvas:SetBackdrop({
			bgFile = "Interface\\Buttons\\WHITE8X8",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 8,
			insets = { left = 2, right = 2, top = 2, bottom = 2 },
		})
		canvas:SetBackdropColor(0.03, 0.03, 0.035, 0.95)
		canvas:SetBackdropBorderColor(0.35, 0.30, 0.20, 0.8)
	end
	f.canvas = canvas

	f.yLabels = {}
	f.gridLines = {}
	for i = 1, 3 do
		local frac = (i == 1) and 1 or ((i == 2) and 0.5 or 0)
		local y = 8 + frac * (CHART_H - 16)
		local g = canvas:CreateTexture(nil, "BACKGROUND")
		g:SetPoint("LEFT", canvas, "BOTTOMLEFT", 4, y)
		g:SetPoint("RIGHT", canvas, "BOTTOMRIGHT", -4, y)
		g:SetHeight(1)
		g:SetColorTexture(1, 1, 1, 0.08)
		f.gridLines[i] = g

		local lbl = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		lbl:SetPoint("RIGHT", canvas, "BOTTOMLEFT", -6, y)
		lbl:SetWidth(74)
		lbl:SetJustifyH("RIGHT")
		lbl:SetWordWrap(false)
		f.yLabels[i] = lbl
	end

	-- Горизонтальные ориентиры: средняя цена (жёлтая) и себестоимость крафта (бирюзовая)
	f.avgLine = canvas:CreateTexture(nil, "ARTWORK")
	f.avgLine:SetHeight(1)
	f.avgLine:SetColorTexture(1.0, 0.82, 0.20, 0.65)
	f.avgLine:Hide()

	f.avgTag = canvas:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	f.avgTag:SetTextColor(1.0, 0.85, 0.30)
	f.avgTag:Hide()

	f.craftLine = canvas:CreateTexture(nil, "ARTWORK")
	f.craftLine:SetHeight(1)
	f.craftLine:SetColorTexture(0.30, 0.85, 1.0, 0.65)
	f.craftLine:Hide()

	f.craftTag = canvas:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	f.craftTag:SetTextColor(0.40, 0.88, 1.0)
	f.craftTag:Hide()

	f.xLabels = {}
	for i = 1, 3 do
		local lbl = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		if i == 1 then
			lbl:SetPoint("TOPLEFT", canvas, "BOTTOMLEFT", 2, -3)
			lbl:SetJustifyH("LEFT")
		elseif i == 2 then
			lbl:SetPoint("TOP", canvas, "BOTTOM", 0, -3)
			lbl:SetJustifyH("CENTER")
		else
			lbl:SetPoint("TOPRIGHT", canvas, "BOTTOMRIGHT", -2, -3)
			lbl:SetJustifyH("RIGHT")
		end
		f.xLabels[i] = lbl
	end

	f.emptyText = canvas:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	f.emptyText:SetPoint("CENTER", 0, 0)
	f.emptyText:SetWidth(CHART_W - 24)
	f.emptyText:SetText(L["CHART_NO_DATA"])
	f.emptyText:Hide()

	-- Пул линий, точек, баров (фолбэк) и интерактивных колонок наведения
	f.segments = {}
	f.dots = {}
	f.bars = {}
	f.hitCols = {}
	for i = 1, MAX_POINTS do
		if canvas.CreateLine and i < MAX_POINTS then
			local seg = canvas:CreateLine(nil, "ARTWORK")
			seg:SetThickness(2)
			seg:SetColorTexture(0.35, 0.95, 0.45, 0.92)
			seg:Hide()
			f.segments[i] = seg
		end

		local bar = canvas:CreateTexture(nil, "ARTWORK")
		bar:SetColorTexture(0.35, 0.90, 0.45, 0.22)
		bar:Hide()
		f.bars[i] = bar

		local dot = canvas:CreateTexture(nil, "OVERLAY")
		dot:SetSize(5, 5)
		dot:SetColorTexture(0.45, 1.0, 0.55, 1)
		dot:Hide()
		f.dots[i] = dot

		local col = CreateFrame("Button", nil, canvas)
		col:SetHeight(CHART_H - 4)
		col.hl = col:CreateTexture(nil, "HIGHLIGHT")
		col.hl:SetAllPoints()
		col.hl:SetColorTexture(1, 0.85, 0.3, 0.12)
		col:SetScript("OnEnter", function(self)
			local pt = self.pointData
			local avg = f._avgPrice
			if not pt then
				return
			end
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:SetText(string.format("%s (%s)", pt.label, GetWeekdayLabel(pt.wday)), 1, 0.82, 0)
			GameTooltip:AddLine(string.format(L["CHART_TIP_MIN"], ns.FormatMoney(pt.minPrice)), 0.4, 1, 0.5)
			if pt.maxPrice and pt.maxPrice > pt.minPrice then
				GameTooltip:AddLine(string.format(L["CHART_TIP_MAX"], ns.FormatMoney(pt.maxPrice)), 0.85, 0.85, 0.85)
			end
			if pt.volume and pt.volume > 0 then
				GameTooltip:AddLine(string.format(L["CHART_TIP_VOL"], pt.volume), 0.7, 0.85, 1)
			end
			if avg and avg > 0 then
				local pct = math.floor((pt.minPrice - avg) / avg * 100 + 0.5)
				local sign = (pct > 0) and "+" or ""
				GameTooltip:AddLine(string.format(L["CHART_TIP_VS_AVG"], sign .. tostring(pct)), 1, 1, 1)
			end
			GameTooltip:Show()
		end)
		col:SetScript("OnLeave", GameTooltip_Hide)
		col:Hide()
		f.hitCols[i] = col
	end

	-- Блок рекомендаций внизу окна
	local recBox = CreateFrame("Frame", nil, f, "BackdropTemplate")
	recBox:SetPoint("TOPLEFT", 12, -210)
	recBox:SetPoint("BOTTOMRIGHT", -12, 12)
	if recBox.SetBackdrop then
		recBox:SetBackdrop({
			bgFile = "Interface\\Buttons\\WHITE8X8",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 8,
			insets = { left = 2, right = 2, top = 2, bottom = 2 },
		})
		recBox:SetBackdropColor(0.04, 0.04, 0.04, 0.9)
		recBox:SetBackdropBorderColor(0.35, 0.30, 0.20, 0.7)
	end

	f.recSignal = recBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.recSignal:SetPoint("TOPLEFT", 8, -8)
	f.recSignal:SetPoint("RIGHT", -8, 0)
	f.recSignal:SetJustifyH("LEFT")
	f.recSignal:SetWordWrap(false)

	f.recWday = recBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.recWday:SetPoint("TOPLEFT", 8, -30)
	f.recWday:SetPoint("RIGHT", -8, 0)
	f.recWday:SetJustifyH("LEFT")
	f.recWday:SetWordWrap(false)

	f.recSlot = recBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.recSlot:SetPoint("TOPLEFT", 8, -52)
	f.recSlot:SetPoint("RIGHT", -8, 0)
	f.recSlot:SetJustifyH("LEFT")
	f.recSlot:SetWordWrap(false)

	f.recHint = recBox:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	f.recHint:SetPoint("BOTTOMLEFT", 8, 6)
	f.recHint:SetPoint("RIGHT", -8, 0)
	f.recHint:SetJustifyH("LEFT")
	f.recHint:SetText(L["CHART_LEGEND"])

	if not chartSpecialRegistered then
		chartSpecialRegistered = true
		tinsert(UISpecialFrames, "TradeFlowPriceChartFrame")
	end

	chartFrame = f
	return f
end

local function RenderChart(itemID, craftCost)
	local f = EnsureChartFrame()
	f.itemID = itemID
	f.craftCost = craftCost

	local name, icon, _, _, _, hex = ns:GetItemDisplay(itemID)
	f.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
	f.title:SetText(string.format("%s%s|r", hex or "|cffffffff", name or ("#" .. tostring(itemID))))
	f.emptyText:SetText(L["CHART_NO_DATA"])
	f.recHint:SetText(L["CHART_LEGEND"])

	local analysis = ns.GetItemPriceAnalysis and ns:GetItemPriceAnalysis(itemID, craftCost) or nil
	local pts = (analysis and analysis.points) or {}
	local n = #pts
	f._avgPrice = analysis and analysis.avgPrice or nil

	for i = 1, MAX_POINTS do
		if f.segments[i] then f.segments[i]:Hide() end
		f.bars[i]:Hide()
		f.dots[i]:Hide()
		f.hitCols[i]:Hide()
	end
	f.avgLine:Hide()
	f.avgTag:Hide()
	f.craftLine:Hide()
	f.craftTag:Hide()

	if n == 0 then
		f.summary:SetText(L["CHART_NO_PRICE"])
		f.emptyText:Show()
		for i = 1, 3 do
			f.yLabels[i]:SetText("")
			f.xLabels[i]:SetText("")
		end
		f.recSignal:SetText("|cffaaaaaa" .. L["CHART_NO_DATA"] .. "|r")
		f.recWday:SetText("")
		f.recSlot:SetText("")
		return
	end

	f.emptyText:Hide()
	f.summary:SetText(string.format(
		L["CHART_SUMMARY_FMT"],
		ns.FormatMoney(analysis.currentPrice or 0),
		n,
		ns.FormatMoney(analysis.avgPrice or 0),
		ns.FormatMoney(analysis.minPrice or 0),
		ns.FormatMoney(analysis.maxPrice or 0)
	))

	-- Диапазон Y (включаем себестоимость, если она близка к диапазону цен, чтобы линия была видна)
	local yMin = analysis.minPrice or 1
	local yMax = analysis.maxPrice or yMin
	if craftCost and craftCost > 0 and craftCost >= yMin * 0.4 and craftCost <= yMax * 1.6 then
		if craftCost < yMin then yMin = craftCost end
		if craftCost > yMax then yMax = craftCost end
	end
	if yMax <= yMin then
		local pad = math.max(1, math.floor(yMin * 0.1 + 0.5))
		yMin = math.max(0, yMin - pad)
		yMax = yMax + pad
	else
		local pad = math.max(1, math.floor((yMax - yMin) * 0.08 + 0.5))
		yMin = math.max(0, yMin - pad)
		yMax = yMax + pad
	end
	local ySpan = math.max(1, yMax - yMin)
	local padX = 12
	local padY = 10
	local plotW = CHART_W - padX * 2
	local plotH = CHART_H - padY * 2

	local function PriceToY(p)
		return padY + ((p - yMin) / ySpan) * plotH
	end

	f.yLabels[1]:SetText(ns.FormatMoney(yMax))
	f.yLabels[2]:SetText(ns.FormatMoney(math.floor((yMin + yMax) / 2 + 0.5)))
	f.yLabels[3]:SetText(ns.FormatMoney(yMin))

	f.xLabels[1]:SetText(pts[1].label)
	f.xLabels[2]:SetText((n >= 3) and pts[math.ceil(n / 2)].label or "")
	f.xLabels[3]:SetText((n >= 2) and pts[n].label or "")

	if analysis.avgPrice and analysis.avgPrice >= yMin and analysis.avgPrice <= yMax then
		local ay = PriceToY(analysis.avgPrice)
		f.avgLine:ClearAllPoints()
		f.avgLine:SetPoint("LEFT", f.canvas, "BOTTOMLEFT", 4, ay)
		f.avgLine:SetPoint("RIGHT", f.canvas, "BOTTOMRIGHT", -4, ay)
		f.avgLine:Show()
		f.avgTag:ClearAllPoints()
		f.avgTag:SetPoint("BOTTOMRIGHT", f.canvas, "BOTTOMRIGHT", -6, ay + 2)
		f.avgTag:SetText(L["CHART_AVG_SHORT"])
		f.avgTag:Show()
	end

	if craftCost and craftCost > 0 and craftCost >= yMin and craftCost <= yMax then
		local cy = PriceToY(craftCost)
		f.craftLine:ClearAllPoints()
		f.craftLine:SetPoint("LEFT", f.canvas, "BOTTOMLEFT", 4, cy)
		f.craftLine:SetPoint("RIGHT", f.canvas, "BOTTOMRIGHT", -4, cy)
		f.craftLine:Show()
		f.craftTag:ClearAllPoints()
		f.craftTag:SetPoint("BOTTOMLEFT", f.canvas, "BOTTOMLEFT", 6, cy + 2)
		f.craftTag:SetText(L["CHART_CRAFT_SHORT"])
		f.craftTag:Show()
	end

	local colW = math.max(10, math.floor(plotW / math.max(1, n)))
	local prevX, prevY = nil, nil
	for i = 1, n do
		local pt = pts[i]
		local x = (n == 1) and (padX + plotW / 2) or (padX + ((i - 1) / (n - 1)) * plotW)
		local y = PriceToY(pt.minPrice)

		local bar = f.bars[i]
		bar:ClearAllPoints()
		bar:SetPoint("BOTTOMLEFT", f.canvas, "BOTTOMLEFT", x - math.max(2, colW * 0.25), 4)
		bar:SetSize(math.max(4, colW * 0.5), math.max(2, y - 4))
		bar:Show()

		local dot = f.dots[i]
		dot:ClearAllPoints()
		dot:SetPoint("CENTER", f.canvas, "BOTTOMLEFT", x, y)
		if pt.isToday then
			dot:SetColorTexture(1.0, 0.85, 0.25, 1)
		else
			dot:SetColorTexture(0.40, 1.0, 0.55, 1)
		end
		dot:Show()

		if prevX and f.segments[i - 1] then
			local seg = f.segments[i - 1]
			seg:SetStartPoint("BOTTOMLEFT", f.canvas, prevX, prevY)
			seg:SetEndPoint("BOTTOMLEFT", f.canvas, x, y)
			seg:Show()
		end
		prevX, prevY = x, y

		local col = f.hitCols[i]
		col.pointData = pt
		col:ClearAllPoints()
		col:SetPoint("CENTER", f.canvas, "BOTTOMLEFT", x, CHART_H / 2)
		col:SetWidth(colW)
		col:Show()
	end

	-- Рекомендация 1: текущий момент vs средняя
	local sign = (analysis.diffPct > 0) and "+" or ""
	if n < 2 then
		f.recSignal:SetText("|cffaaaaaa" .. L["CHART_REC_NEED_MORE"] .. "|r")
	elseif analysis.signal == "sell_now" then
		f.recSignal:SetText("|cff40ff60" .. string.format(L["CHART_REC_SELL_NOW"], sign .. tostring(analysis.diffPct), n) .. "|r")
	elseif analysis.signal == "hold" then
		f.recSignal:SetText("|cffff9940" .. string.format(L["CHART_REC_HOLD"], tostring(analysis.diffPct), n) .. "|r")
	else
		f.recSignal:SetText("|cffffffff" .. string.format(L["CHART_REC_NORMAL"], n, sign .. tostring(analysis.diffPct)) .. "|r")
	end

	-- Рекомендация 2: лучший/худший день недели
	if analysis.bestWday ~= nil and analysis.worstWday ~= nil then
		local bSign = (analysis.bestWdayPct and analysis.bestWdayPct > 0) and "+" or ""
		local wSign = (analysis.worstWdayPct and analysis.worstWdayPct > 0) and "+" or ""
		f.recWday:SetText(string.format(
			L["CHART_REC_WDAY"],
			GetWeekdayLabel(analysis.bestWday), bSign .. tostring(analysis.bestWdayPct or 0),
			GetWeekdayLabel(analysis.worstWday), wSign .. tostring(analysis.worstWdayPct or 0)
		))
	else
		f.recWday:SetText("|cff888888" .. L["CHART_REC_WDAY_WAIT"] .. "|r")
	end

	-- Рекомендация 3: лучшее время суток (из 4-слотовой статистики TradeFlow)
	if analysis.bestSlot ~= nil then
		local sSign = (analysis.bestSlotPct and analysis.bestSlotPct > 0) and "+" or ""
		f.recSlot:SetText(string.format(
			L["CHART_REC_SLOT"],
			GetTimeSlotLabel(analysis.bestSlot),
			sSign .. tostring(analysis.bestSlotPct or 0),
			GetTimeSlotLabel(analysis.worstSlot or analysis.bestSlot)
		))
	else
		f.recSlot:SetText("|cff888888" .. string.format(L["CHART_REC_SLOT_WAIT"], analysis.slotCount or 0) .. "|r")
	end
end

function ns:TogglePriceChart(itemID, craftCost, anchorFrame)
	if not (itemID and itemID > 0) then
		return
	end
	local f = EnsureChartFrame()
	if f:IsShown() and f.itemID == itemID then
		f:Hide()
		return
	end
	f:ClearAllPoints()
	if anchorFrame and anchorFrame.IsVisible and anchorFrame:IsVisible() then
		f:SetPoint("TOPLEFT", anchorFrame, "TOPRIGHT", 8, 0)
	elseif self.mainFrame and self.mainFrame:IsVisible() then
		f:SetPoint("TOPLEFT", self.mainFrame, "TOPRIGHT", 8, 0)
	else
		f:SetPoint("CENTER")
	end
	RenderChart(itemID, craftCost)
	f:Show()
end

function ns:UpdatePriceChartIfShown(itemID, craftCost)
	if chartFrame and chartFrame:IsShown() and itemID and itemID > 0 then
		RenderChart(itemID, craftCost)
	end
end

function ns:HidePriceChart()
	if chartFrame and chartFrame:IsShown() then
		chartFrame:Hide()
	end
end
