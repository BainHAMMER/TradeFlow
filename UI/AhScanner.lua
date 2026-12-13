local _, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- Встроенный сканер цен АХ (отвязка от Auctionator + раздельная БД для нейтрального АХ)
-- Режим 1: «Скан крафта» (C_AuctionHouse.SearchForItemKeys, чанки по 50 без BoP, без 15-мин КД)
-- Режим 2: «Полный АХ» (C_AuctionHouse.ReplicateItems, КД 15 мин, разбор батчами без фриза)
-------------------------------------------------------------------------------
local BATCH_CHUNK_SIZE = 50
local CRAFT_CHUNK_DELAY = 0.25
local FULL_SCAN_COOLDOWN = 900
local MAX_THROTTLE_RETRIES = 18
local REPLICATE_SLICE_SIZE = 2500

local vendorScrollItemSet = nil

local function GetVendorScrollItemSet()
	if not vendorScrollItemSet then
		vendorScrollItemSet = {}
		for _, info in pairs(ns.VendorRecipeScrolls or {}) do
			local scrollID = type(info) == "table" and info[1] or nil
			if type(scrollID) == "number" and scrollID > 0 then
				vendorScrollItemSet[scrollID] = true
			end
		end
	end
	return vendorScrollItemSet
end

local function GetNonAuctionableCache()
	if ns.db then
		ns.db.nonAuctionableItems = ns.db.nonAuctionableItems or {}
		return ns.db.nonAuctionableItems
	end
	return nil
end

local function IsNonAuctionableBindType(bindType)
	-- 1 = BoP (OnAcquire), 4 = Quest, 7 = WoWAccount, 8 = BNetAccount
	return bindType == 1 or bindType == 4 or bindType == 7 or bindType == 8
end

local function IsNonAuctionableItem(id, requireCached)
	if type(id) ~= "number" or id <= 0 then
		return true
	end
	if ns.IsVendorItem and ns:IsVendorItem(id) then
		return true
	end
	if GetVendorScrollItemSet()[id] then
		return true
	end
	local cache = GetNonAuctionableCache()
	if cache and cache[id] then
		return true
	end
	if ns.IsItemLoadFailed and ns:IsItemLoadFailed(id) then
		return true
	end
	if C_Item and C_Item.DoesItemExistByID and not C_Item.DoesItemExistByID(id) then
		return true
	end
	local isCached = not (C_Item and C_Item.IsItemDataCachedByID) or C_Item.IsItemDataCachedByID(id)
	if not isCached then
		-- Не дёргаем GetItemInfo вхолостую на некешированных ID, чтобы не забивать очередь запросов клиента
		return requireCached == true
	end
	if C_Item and C_Item.GetItemInfo then
		local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(C_Item.GetItemInfo, id)
		if not ok or name == nil then
			return requireCached == true
		end
		if bindType ~= nil and IsNonAuctionableBindType(bindType) then
			if cache then
				cache[id] = true
			end
			return true
		end
	end
	return false
end

local function LearnNonAuctionableFromSet(idSet)
	if type(idSet) ~= "table" or not (C_Item and C_Item.GetItemInfo) then
		return
	end
	local cache = GetNonAuctionableCache()
	if not cache then
		return
	end
	for id in pairs(idSet) do
		if not cache[id] then
			local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(C_Item.GetItemInfo, id)
			if ok and bindType ~= nil and IsNonAuctionableBindType(bindType) then
				cache[id] = true
			end
		end
	end
end

local scanBar = nil
local activeScan = nil
local scanToken = 0
local lastFullScanByMarket = {} -- ["F"|"N"] = ts
local cdRefreshTicker = nil

local function IsAuctionHouseOpen()
	return ns.IsAuctionHouseOpen and ns.IsAuctionHouseOpen()
end

function ns:IsAhScanActive()
	return activeScan ~= nil
end

local function FormatAgeShort(ts)
	local now = time and time() or 0
	if not ts or ts <= 0 or now <= 0 then
		return nil
	end
	local diff = math.max(0, now - ts)
	if diff < 60 then
		return L["AHSCAN_AGE_NOW"]
	elseif diff < 3600 then
		return string.format(L["AHSCAN_AGE_MIN"], math.floor(diff / 60))
	elseif diff < 86400 then
		return string.format(L["AHSCAN_AGE_HOUR"], math.floor(diff / 3600))
	end
	return string.format(L["AHSCAN_AGE_DAY"], math.floor(diff / 86400))
end

local function GetFullScanCooldownRemaining(targetDB, marketKey)
	local now = time and time() or 0
	if now <= 0 then
		return 0
	end
	local lastTs = math.max(
		tonumber(lastFullScanByMarket[marketKey]) or 0,
		(type(targetDB) == "table" and tonumber(targetDB.lastFullScanTs)) or 0
	)
	if lastTs <= 0 then
		return 0
	end
	return math.max(0, FULL_SCAN_COOLDOWN - (now - lastTs))
end

local function GetLiveMarketContext()
	local isNeutral = ns.IsNeutralAuctionOpen and ns.IsNeutralAuctionOpen() == true
	local sepEnabled = ns.IsNeutralSeparateDBEnabled and ns:IsNeutralSeparateDBEnabled() == true
	local targetDB = ns.GetLiveAuctionMarketDB and ns:GetLiveAuctionMarketDB() or ns.realmDB
	local marketKey = isNeutral and "N" or "F"
	local blocked = isNeutral and not sepEnabled
	return targetDB, isNeutral, blocked, marketKey
end

function ns:RefreshAhScanBar()
	local ah = AuctionHouseFrame
	if not (ah and ah:IsShown()) then
		if scanBar then
			scanBar:Hide()
		end
		if cdRefreshTicker and cdRefreshTicker.Cancel then
			cdRefreshTicker:Cancel()
			cdRefreshTicker = nil
		end
		return
	end

	if not scanBar then
		scanBar = CreateFrame("Frame", "TradeFlowAhScanBar", ah, "BackdropTemplate")
		scanBar:SetHeight(32)
		scanBar:SetPoint("BOTTOMLEFT", ah, "TOPLEFT", 0, 2)
		scanBar:SetPoint("BOTTOMRIGHT", ah, "TOPRIGHT", 0, 2)
		scanBar:SetFrameStrata("HIGH")
		ns.StylePanel(scanBar, 0.08, 0.075, 0.065, 0.96, 0.72, 0.58, 0.25, 0.9)

		scanBar.status = scanBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		scanBar.status:SetPoint("LEFT", 10, 0)
		scanBar.status:SetPoint("RIGHT", -240, 0)
		scanBar.status:SetJustifyH("LEFT")
		scanBar.status:SetWordWrap(false)

		local fullBtn = CreateFrame("Button", nil, scanBar, "UIPanelButtonTemplate")
		fullBtn:SetSize(108, 22)
		fullBtn:SetPoint("RIGHT", -8, 0)
		fullBtn:SetScript("OnClick", function()
			if activeScan then
				ns:StopAhScan(false)
			else
				ns:StartFullAhScan()
			end
		end)
		fullBtn:SetScript("OnEnter", function(self)
			local targetDB, _, _, marketKey = GetLiveMarketContext()
			local cd = GetFullScanCooldownRemaining(targetDB, marketKey)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(L["AHSCAN_FULL_BTN"], 1, 0.82, 0)
			GameTooltip:AddLine(L["AHSCAN_FULL_TIP"], 0.9, 0.9, 0.9, true)
			if cd > 0 then
				GameTooltip:AddLine(string.format(L["AHSCAN_FULL_CD_TIP"], math.ceil(cd / 60)), 1, 0.45, 0.45, true)
			end
			GameTooltip:Show()
		end)
		fullBtn:SetScript("OnLeave", GameTooltip_Hide)
		scanBar.fullBtn = fullBtn

		local craftBtn = CreateFrame("Button", nil, scanBar, "UIPanelButtonTemplate")
		craftBtn:SetSize(116, 22)
		craftBtn:SetPoint("RIGHT", fullBtn, "LEFT", -6, 0)
		craftBtn:SetScript("OnClick", function()
			if activeScan then
				ns:StopAhScan(false)
			else
				ns:StartCraftPriceScan(false)
			end
		end)
		craftBtn:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(L["AHSCAN_CRAFT_BTN"], 1, 0.82, 0)
			GameTooltip:AddLine(L["AHSCAN_CRAFT_TIP"], 0.9, 0.9, 0.9, true)
			GameTooltip:Show()
		end)
		craftBtn:SetScript("OnLeave", GameTooltip_Hide)
		scanBar.craftBtn = craftBtn
	end

	local targetDB, isNeutral, blocked, marketKey = GetLiveMarketContext()
	local marketTag = isNeutral
		and ("|cffffd100" .. L["HEADER_MARKET_NEUTRAL"] .. "|r")
		or ("|cff88ff88" .. L["HEADER_MARKET_FACTION"] .. "|r")

	local hasReplicate = (C_AuctionHouse and C_AuctionHouse.ReplicateItems and C_AuctionHouse.GetNumReplicateItems and C_AuctionHouse.GetReplicateItemInfo) ~= nil
	scanBar.fullBtn:SetShown(hasReplicate)
	scanBar.craftBtn:ClearAllPoints()
	if hasReplicate then
		scanBar.craftBtn:SetPoint("RIGHT", scanBar.fullBtn, "LEFT", -6, 0)
		scanBar.status:SetPoint("RIGHT", -240, 0)
	else
		scanBar.craftBtn:SetPoint("RIGHT", -8, 0)
		scanBar.status:SetPoint("RIGHT", -132, 0)
	end

	if activeScan then
		scanBar.craftBtn:SetText(L["AHSCAN_STOP_BTN"])
		scanBar.craftBtn:SetEnabled(true)
		scanBar.fullBtn:SetText(L["AHSCAN_FULL_BTN"])
		scanBar.fullBtn:SetEnabled(false)
		if activeScan.mode == "full" then
			if activeScan.totalLots and activeScan.totalLots > 0 then
				scanBar.status:SetText(string.format(
					L["AHSCAN_STATUS_FULL_PARSE"],
					marketTag,
					activeScan.parsedLots or 0,
					activeScan.totalLots
				))
			else
				scanBar.status:SetText(string.format(L["AHSCAN_STATUS_FULL_WAIT"], marketTag))
			end
		elseif activeScan.phase == "warmup" then
			scanBar.status:SetText(string.format(
				L["AHSCAN_STATUS_WARMUP"],
				marketTag,
				activeScan.warmupDone or 0,
				activeScan.warmupTotal or 0
			))
		else
			scanBar.status:SetText(string.format(
				L["AHSCAN_STATUS_CRAFT"],
				marketTag,
				activeScan.chunkIdx or 0,
				#(activeScan.chunks or {}),
				activeScan.foundCount or 0
			))
		end
	else
		scanBar.craftBtn:SetText(L["AHSCAN_CRAFT_BTN"])
		scanBar.craftBtn:SetEnabled(not blocked)
		local cd = hasReplicate and GetFullScanCooldownRemaining(targetDB, marketKey) or 0
		if hasReplicate then
			if cd > 0 then
				scanBar.fullBtn:SetText(string.format(L["AHSCAN_FULL_CD_BTN"], math.ceil(cd / 60)))
				scanBar.fullBtn:SetEnabled(false)
			else
				scanBar.fullBtn:SetText(L["AHSCAN_FULL_BTN"])
				scanBar.fullBtn:SetEnabled(not blocked)
			end
		end
		if blocked then
			scanBar.status:SetText(string.format(L["AHSCAN_STATUS_NEUTRAL_OFF"], marketTag))
		else
			local cnt, lastTs = 0, 0
			if ns.GetNativePriceStats then
				cnt, lastTs = ns:GetNativePriceStats(targetDB)
			end
			if cnt > 0 then
				local ageStr = FormatAgeShort(lastTs)
				if ageStr then
					scanBar.status:SetText(string.format(L["AHSCAN_STATUS_READY"], marketTag, cnt, ageStr))
				else
					scanBar.status:SetText(string.format(L["AHSCAN_STATUS_READY_NOAGE"], marketTag, cnt))
				end
			else
				scanBar.status:SetText(string.format(L["AHSCAN_STATUS_EMPTY"], marketTag))
			end
		end
		if hasReplicate and cd > 0 and not cdRefreshTicker and C_Timer and C_Timer.NewTicker then
			cdRefreshTicker = C_Timer.NewTicker(15, function()
				if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
					if cdRefreshTicker and cdRefreshTicker.Cancel then
						cdRefreshTicker:Cancel()
						cdRefreshTicker = nil
					end
					return
				end
				ns:RefreshAhScanBar()
			end)
		elseif cd <= 0 and cdRefreshTicker and cdRefreshTicker.Cancel then
			cdRefreshTicker:Cancel()
			cdRefreshTicker = nil
		end
	end

	scanBar:Show()
end

local function CollectCraftScanItemIDs(onlyMyProfs)
	local seen = {}
	local list = {}
	local function Add(id)
		if type(id) == "number" and id > 0 and not seen[id] and not IsNonAuctionableItem(id) then
			seen[id] = true
			list[#list + 1] = id
		end
	end

	local allowedSkills = nil
	if onlyMyProfs then
		allowedSkills = {}
		if ns.currentSkillLine then
			allowedSkills[ns.currentSkillLine] = true
		end
		for sl in pairs(ns.playerProfessions or {}) do
			allowedSkills[sl] = true
		end
		local includeAlts = ns.db and ns.db.options and ns.db.options.profitIncludeAlts == true
		if includeAlts and ns.realmDB and ns.realmDB.chars then
			for _, cData in pairs(ns.realmDB.chars) do
				if type(cData) == "table" and type(cData.professions) == "table" then
					for sl in pairs(cData.professions) do
						allowedSkills[sl] = true
					end
				end
			end
		end
		if not next(allowedSkills) then
			allowedSkills = nil
		end
	end

	local function AddRecipe(rec, isLive)
		if type(rec) ~= "table" then
			return
		end
		if allowedSkills and rec.skillLine and not allowedSkills[rec.skillLine] then
			return
		end
		if isLive then
			Add(rec.outputItemID)
		elseif rec.output then
			Add(rec.output.itemID)
		end
		if rec.reagents then
			for _, r in ipairs(rec.reagents) do
				Add(r.itemID)
			end
		end
	end

	for _, rec in pairs(ns.RecipeData or {}) do
		AddRecipe(rec, false)
	end
	for _, live in pairs(ns.liveRecipes or {}) do
		AddRecipe(live, true)
	end
	if not allowedSkills or allowedSkills[333] then
		for id in pairs(ns.DisenchantMatIDs or {}) do
			Add(id)
		end
	end
	if not allowedSkills then
		for _, sc in pairs(ns.RecipeScrolls or {}) do
			if sc and sc[1] then
				Add(sc[1])
			end
		end
	end
	if ns.GetSnipeTargets then
		for id in pairs(ns:GetSnipeTargets() or {}) do
			Add(id)
		end
	end
	local targetDB = GetLiveMarketContext()
	if type(targetDB) == "table" and type(targetDB.demandWatch) == "table" then
		for id, v in pairs(targetDB.demandWatch) do
			if type(v) == "table" then
				Add(id)
			end
		end
	end

	table.sort(list)
	return list
end

local function FinishAhScan(aborted, quiet)
	local s = activeScan
	if not s then
		return
	end
	activeScan = nil
	if s.warmupJob and s.warmupJob.Cancel then
		s.warmupJob:Cancel()
		s.warmupJob = nil
	end
	if s.timeoutTimer and s.timeoutTimer.Cancel then
		s.timeoutTimer:Cancel()
	end
	if s.chunkSet then
		LearnNonAuctionableFromSet(s.chunkSet)
	end
	local savedCount = 0
	if s.results and next(s.results) ~= nil and ns.RecordScannedPrices then
		local now = time and time() or 0
		savedCount = ns:RecordScannedPrices(s.results, s.targetDB, now, s.mode == "full" and not aborted)
	end
	if not quiet and ns.Print then
		local mLabel = s.isNeutral and L["HEADER_MARKET_NEUTRAL"] or L["HEADER_MARKET_FACTION"]
		if aborted and savedCount > 0 then
			ns:Print(string.format(L["AHSCAN_STOPPED_SAVED"], mLabel, savedCount))
		elseif not aborted then
			ns:Print(string.format(L["AHSCAN_DONE_MSG"], mLabel, savedCount))
		end
	end
	ns:RefreshAhScanBar()
	if ns.RefreshVisibleUI then
		ns:RefreshVisibleUI()
	end
end

function ns:StopAhScan(quiet)
	if activeScan then
		FinishAhScan(true, quiet)
	end
end

local SendNextCraftChunk

local function ScheduleScanThrottleRetry(s, fn)
	s.throttleRetries = (s.throttleRetries or 0) + 1
	if s.throttleRetries > MAX_THROTTLE_RETRIES or not (C_Timer and C_Timer.After) then
		FinishAhScan(true, false)
		return
	end
	s.pendingThrottleFn = fn
	local tok = s.token
	local idx = s.chunkIdx
	C_Timer.After(1.0, function()
		if activeScan == s and s.token == tok and s.chunkIdx == idx and s.pendingThrottleFn == fn then
			s.pendingThrottleFn = nil
			fn()
		end
	end)
end

local function CollectChunkBrowseResults(s, results, isFullSnapshot)
	if type(results) ~= "table" or not s.chunkSet then
		return
	end
	if isFullSnapshot then
		for id in pairs(s.chunkSet) do
			if s.results[id] then
				s.results[id] = nil
				s.foundCount = math.max(0, (s.foundCount or 0) - 1)
			end
		end
	end
	for _, r in ipairs(results) do
		local id = r and r.itemKey and r.itemKey.itemID
		if id and s.chunkSet[id] then
			local qty = tonumber(r.totalQuantity) or 0
			local price = (tonumber(r.minPrice) and r.minPrice > 0) and r.minPrice or nil
			if price then
				local naCache = GetNonAuctionableCache()
				if naCache and naCache[id] then
					naCache[id] = nil
				end
				local prev = s.results[id]
				if not prev then
					s.results[id] = { price = price, qty = qty }
					s.foundCount = (s.foundCount or 0) + 1
				else
					prev.qty = (prev.qty or 0) + qty
					if price < prev.price then
						prev.price = price
					end
				end
			end
		end
	end
end

local function ContinueCraftChunk()
	local s = activeScan
	if not (s and s.mode == "craft") then
		return
	end
	if C_AuctionHouse and C_AuctionHouse.HasFullBrowseResults and not C_AuctionHouse.HasFullBrowseResults() and C_AuctionHouse.RequestMoreBrowseResults then
		if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
			ScheduleScanThrottleRetry(s, ContinueCraftChunk)
			return
		end
		s.throttleRetries = 0
		s.pendingThrottleFn = nil
		pcall(C_AuctionHouse.RequestMoreBrowseResults)
	else
		s.awaitingResults = false
		if s.timeoutTimer and s.timeoutTimer.Cancel then
			s.timeoutTimer:Cancel()
			s.timeoutTimer = nil
		end
		LearnNonAuctionableFromSet(s.chunkSet)
		if not s.chunks[s.chunkIdx + 1] then
			FinishAhScan(false, false)
			return
		end
		if C_Timer and C_Timer.After then
			local tok = s.token
			local idx = s.chunkIdx
			C_Timer.After(CRAFT_CHUNK_DELAY, function()
				if activeScan == s and s.token == tok and s.chunkIdx == idx then
					LearnNonAuctionableFromSet(s.chunkSet)
					SendNextCraftChunk()
				end
			end)
		else
			SendNextCraftChunk()
		end
	end
end

SendNextCraftChunk = function()
	local s = activeScan
	if not (s and s.mode == "craft") then
		return
	end
	if not IsAuctionHouseOpen() or not (C_AuctionHouse and C_AuctionHouse.SearchForItemKeys) then
		FinishAhScan(true, false)
		return
	end
	local nextChunk = s.chunks[s.chunkIdx + 1]
	if not nextChunk then
		FinishAhScan(false, false)
		return
	end
	if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
		ScheduleScanThrottleRetry(s, SendNextCraftChunk)
		return
	end
	s.throttleRetries = 0
	s.pendingThrottleFn = nil
	s.chunkIdx = s.chunkIdx + 1
	s.chunkSet = {}
	local keys = {}
	for _, id in ipairs(nextChunk) do
		s.chunkSet[id] = true
		if C_AuctionHouse.MakeItemKey then
			keys[#keys + 1] = C_AuctionHouse.MakeItemKey(id)
		else
			keys[#keys + 1] = { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
		end
	end
	s.awaitingResults = true
	s.gotInitialUpdate = false
	if s.timeoutTimer and s.timeoutTimer.Cancel then
		s.timeoutTimer:Cancel()
	end
	local tok = s.token
	local curIdx = s.chunkIdx
	if C_Timer and C_Timer.NewTimer then
		s.timeoutTimer = C_Timer.NewTimer(8, function()
			if activeScan == s and s.token == tok and s.chunkIdx == curIdx then
				s.awaitingResults = false
				SendNextCraftChunk()
			end
		end)
	end
	ns:RefreshAhScanBar()
	local ok = pcall(C_AuctionHouse.SearchForItemKeys, keys, {})
	if not ok then
		FinishAhScan(true, false)
	end
end

function ns:StartCraftPriceScan(onlyMyProfs)
	if activeScan then
		return false
	end
	if not IsAuctionHouseOpen() or not (C_AuctionHouse and C_AuctionHouse.SearchForItemKeys) then
		if self.Print then
			self:Print(L["AHSCAN_NEED_AH"])
		end
		return false
	end
	local targetDB, isNeutral, blocked, marketKey = GetLiveMarketContext()
	if blocked then
		if self.Print then
			self:Print(L["AHSCAN_NEUTRAL_NEED_DB"])
		end
		return false
	end
	if self.CancelActiveSnipeScan then
		self:CancelActiveSnipeScan()
	end
	if self.AbortActiveDemandScan then
		self:AbortActiveDemandScan()
	end

	local candidateIDs = CollectCraftScanItemIDs(onlyMyProfs == true)
	if #candidateIDs == 0 then
		return false
	end

	scanToken = scanToken + 1
	local tok = scanToken
	local s = {
		token = tok,
		mode = "craft",
		phase = "warmup",
		warmupDone = 0,
		warmupTotal = #candidateIDs,
		targetDB = targetDB,
		isNeutral = isNeutral,
		marketKey = marketKey,
		chunks = {},
		chunkIdx = 0,
		results = {},
		foundCount = 0,
	}
	activeScan = s
	ns:RefreshAhScanBar()

	local function BeginChunkedCraftScan()
		if activeScan ~= s or s.token ~= tok then
			return
		end
		s.warmupJob = nil
		if not IsAuctionHouseOpen() then
			FinishAhScan(true, false)
			return
		end
		local chunks = {}
		local cur = {}
		for _, id in ipairs(candidateIDs) do
			if not IsNonAuctionableItem(id, true) then
				cur[#cur + 1] = id
				if #cur >= BATCH_CHUNK_SIZE then
					chunks[#chunks + 1] = cur
					cur = {}
				end
			end
		end
		if #cur > 0 then
			chunks[#chunks + 1] = cur
		end
		if #chunks == 0 then
			FinishAhScan(false, false)
			return
		end
		s.chunks = chunks
		s.phase = "scan"
		ns:RefreshAhScanBar()
		SendNextCraftChunk()
	end

	if self.WarmItemDataBatch then
		local job = self:WarmItemDataBatch(candidateIDs, function(done, total)
			if activeScan == s and s.token == tok then
				s.warmupDone = done
				s.warmupTotal = total
				ns:RefreshAhScanBar()
			end
		end, BeginChunkedCraftScan)
		if job and activeScan == s and s.phase == "warmup" then
			s.warmupJob = job
		end
	else
		BeginChunkedCraftScan()
	end
	return true
end

local function ProcessReplicateSlice(s)
	if activeScan ~= s or s.mode ~= "full" then
		return
	end
	local getInfo = C_AuctionHouse and C_AuctionHouse.GetReplicateItemInfo
	if not getInfo then
		FinishAhScan(true, false)
		return
	end
	local stopIdx = math.min(s.totalLots - 1, s.nextIdx + REPLICATE_SLICE_SIZE - 1)
	for i = s.nextIdx, stopIdx do
		local _, _, count, _, _, _, _, _, _, buyoutPrice, _, _, _, _, _, _, itemID = getInfo(i)
		local id = tonumber(itemID)
		local bp = tonumber(buyoutPrice) or 0
		local cnt = math.max(1, tonumber(count) or 1)
		if id and id > 0 and bp > 0 then
			local unitP = (cnt > 1) and math.max(1, math.floor(bp / cnt + 0.5)) or bp
			local prev = s.results[id]
			if not prev then
				s.results[id] = { price = unitP, qty = cnt }
				s.foundCount = (s.foundCount or 0) + 1
			else
				prev.qty = (prev.qty or 0) + cnt
				if unitP < prev.price then
					prev.price = unitP
				end
			end
		end
	end
	s.nextIdx = stopIdx + 1
	s.parsedLots = math.min(s.totalLots, s.nextIdx)
	ns:RefreshAhScanBar()
	if s.nextIdx < s.totalLots then
		if C_Timer and C_Timer.After then
			local tok = s.token
			C_Timer.After(0.01, function()
				if activeScan == s and s.token == tok then
					ProcessReplicateSlice(s)
				end
			end)
		else
			ProcessReplicateSlice(s)
		end
	else
		FinishAhScan(false, false)
	end
end

function ns:StartFullAhScan()
	if activeScan then
		return false
	end
	if not IsAuctionHouseOpen() or not (C_AuctionHouse and C_AuctionHouse.ReplicateItems and C_AuctionHouse.GetNumReplicateItems and C_AuctionHouse.GetReplicateItemInfo) then
		if self.Print then
			self:Print(L["AHSCAN_NEED_AH"])
		end
		return false
	end
	local targetDB, isNeutral, blocked, marketKey = GetLiveMarketContext()
	if blocked then
		if self.Print then
			self:Print(L["AHSCAN_NEUTRAL_NEED_DB"])
		end
		return false
	end
	local cd = GetFullScanCooldownRemaining(targetDB, marketKey)
	if cd > 0 then
		if self.Print then
			self:Print(string.format(L["AHSCAN_FULL_CD_TIP"], math.ceil(cd / 60)))
		end
		return false
	end
	if self.CancelActiveSnipeScan then
		self:CancelActiveSnipeScan()
	end
	if self.AbortActiveDemandScan then
		self:AbortActiveDemandScan()
	end

	scanToken = scanToken + 1
	local tok = scanToken
	local now = time and time() or 0
	local prevFullTs = lastFullScanByMarket[marketKey]
	lastFullScanByMarket[marketKey] = now
	activeScan = {
		token = tok,
		mode = "full",
		targetDB = targetDB,
		isNeutral = isNeutral,
		marketKey = marketKey,
		results = {},
		foundCount = 0,
		totalLots = 0,
		parsedLots = 0,
		nextIdx = 0,
	}
	if C_Timer and C_Timer.NewTimer then
		activeScan.timeoutTimer = C_Timer.NewTimer(25, function()
			if activeScan and activeScan.token == tok and (activeScan.totalLots or 0) == 0 then
				FinishAhScan(true, false)
			end
		end)
	end
	ns:RefreshAhScanBar()
	local ok = pcall(C_AuctionHouse.ReplicateItems)
	if not ok then
		lastFullScanByMarket[marketKey] = prevFullTs
		FinishAhScan(true, false)
		return false
	end
	return true
end

local scanFrame = CreateFrame("Frame")
for _, ev in ipairs({
	"AUCTION_HOUSE_SHOW",
	"AUCTION_HOUSE_CLOSED",
	"AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
	"AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
	"AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
	"REPLICATE_ITEM_LIST_UPDATE",
}) do
	pcall(scanFrame.RegisterEvent, scanFrame, ev)
end

scanFrame:SetScript("OnEvent", function(_, event, arg1)
	if event == "AUCTION_HOUSE_SHOW" then
		ns:RefreshAhScanBar()
		if C_Timer and C_Timer.After then
			C_Timer.After(0.1, function()
				ns:RefreshAhScanBar()
			end)
		end
	elseif event == "AUCTION_HOUSE_CLOSED" then
		if activeScan then
			FinishAhScan(true, false)
		else
			ns:RefreshAhScanBar()
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
		local s = activeScan
		if s and s.mode == "craft" and s.awaitingResults and C_AuctionHouse and C_AuctionHouse.GetBrowseResults then
			s.gotInitialUpdate = true
			CollectChunkBrowseResults(s, C_AuctionHouse.GetBrowseResults(), true)
			ContinueCraftChunk()
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
		local s = activeScan
		if s and s.mode == "craft" and s.awaitingResults and s.gotInitialUpdate and type(arg1) == "table" then
			CollectChunkBrowseResults(s, arg1, false)
			ContinueCraftChunk()
		end
	elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
		local s = activeScan
		if s and s.mode == "craft" and s.pendingThrottleFn then
			local fn = s.pendingThrottleFn
			s.pendingThrottleFn = nil
			fn()
		end
	elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
		local s = activeScan
		if s and s.mode == "full" and (s.totalLots or 0) == 0 and C_AuctionHouse and C_AuctionHouse.GetNumReplicateItems then
			if s.timeoutTimer and s.timeoutTimer.Cancel then
				s.timeoutTimer:Cancel()
				s.timeoutTimer = nil
			end
			local n = tonumber(C_AuctionHouse.GetNumReplicateItems()) or 0
			if n <= 0 then
				FinishAhScan(false, false)
				return
			end
			s.totalLots = n
			s.nextIdx = 0
			s.parsedLots = 0
			ProcessReplicateSlice(s)
		end
	end
end)
