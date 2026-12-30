local _, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- Модуль «Анализатор спроса»: периодический батч-замер объёма и цен на АХ
-- для избранных и отслеживаемых рецептов (горячие позиции vs висящие лоты)
-------------------------------------------------------------------------------
local MAX_DEMAND_ITEMS = 200
local MAX_HISTORY_ENTRIES = 45
local MIN_WINDOW_SEC = 30
local MAX_WINDOW_SEC = 2400
local AUTO_SCAN_INTERVAL = 60
local BATCH_CHUNK_SIZE = 100

local DemandMod = {
	id = "demand",
	optionKey = "modDemandEnabled",
	settingsLabelKey = "OPT_MOD_DEMAND",
	settingsTipKey = "OPT_MOD_DEMAND_TIP",
	defaultEnabled = true,
}

local activeDemandBatch = nil
local demandBatchToken = 0
local autoScanTimer = nil
local autoScanGen = 0
local lastDemandScanAt = 0
local autoFillCache = nil

-- Чужие поиски на АХ (окно Blizzard, Auctionator, другие аддоны-сканеры) перезаписывают тот же
-- список результатов браузера, что и наш SearchForItemKeys. Пока они идут, автоскан ждёт,
-- а замер, во время которого пришёл чужой поиск, отбрасывается целиком.
local FOREIGN_SEARCH_QUIET_SEC = 30
local INFLIGHT_EXTERNAL_BROWSE_SEC = 3.0
local MAX_THROTTLE_RETRIES = 12
local sendingOwnQuery = false
local lastForeignSearchAt = -FOREIGN_SEARCH_QUIET_SEC
local lastExternalBrowseSentAt = -10
local ahOpenedAt = -10
local lastForeignWasFavorites = false

local function IsDemandEnabled()
	return ns.IsModuleEnabled and ns:IsModuleEnabled("demand")
end

local function BumpDemandRev()
	ns.demandRev = (ns.demandRev or 0) + 1
end

function ns:BumpDemandRev()
	BumpDemandRev()
end

local function IsNeutralBlocked()
	return (ns.IsNeutralAuctionOpen and ns.IsNeutralAuctionOpen()) == true
		and not (ns.IsNeutralSeparateDBEnabled and ns:IsNeutralSeparateDBEnabled())
end

local function OnForeignAuctionSearch(replacesBrowseResults, isFavorites)
	if sendingOwnQuery then
		return
	end
	local now = GetTime and GetTime() or 0
	local isOwnSnipe = (ns.IsSnipeQueryActive and ns:IsSnipeQueryActive())
		or (ns.IsSnipeBatchActive and ns:IsSnipeBatchActive())
	local isOpenFav = isFavorites and ((now - ahOpenedAt) < 0.5)
	if not isOwnSnipe and not isOpenFav then
		lastForeignSearchAt = now
		lastForeignWasFavorites = isFavorites and true or false
	end
	if replacesBrowseResults then
		lastExternalBrowseSentAt = now
		if activeDemandBatch then
			activeDemandBatch.foreign = true
		end
	end
end

if hooksecurefunc and C_AuctionHouse then
	for _, fn in ipairs({ "SendBrowseQuery", "SearchForItemKeys", "SearchForFavorites", "RequestMoreBrowseResults" }) do
		if C_AuctionHouse[fn] then
			local isFav = (fn == "SearchForFavorites")
			hooksecurefunc(C_AuctionHouse, fn, function() OnForeignAuctionSearch(true, isFav) end)
		end
	end
	-- Поиск лотов одного предмета список браузера не трогает, но значит, что игрок сейчас покупает
	for _, fn in ipairs({ "SendSearchQuery", "SendSellSearchQuery" }) do
		if C_AuctionHouse[fn] then
			hooksecurefunc(C_AuctionHouse, fn, function() OnForeignAuctionSearch(false, false) end)
		end
	end
end

local function CallOwnAuctionQuery(fn, ...)
	sendingOwnQuery = true
	local ok = pcall(fn, ...)
	sendingOwnQuery = false
	return ok
end

local function IsAuctionHouseBusy()
	local now = GetTime and GetTime() or 0
	if now - lastForeignSearchAt < FOREIGN_SEARCH_QUIET_SEC then
		return true
	end
	if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
		local dm = AuctionHouseFrame.displayMode
		local modes = AuctionHouseFrameDisplayMode
		if modes and dm and (dm == modes.ItemBuy or dm == modes.CommoditiesBuy) then
			return true
		end
	end
	return false
end

local function EnsureDemandDBForMarket(isNeutral)
	local mdb
	if isNeutral == true then
		if not (ns.IsNeutralSeparateDBEnabled and ns:IsNeutralSeparateDBEnabled()) or not ns.realmDB then
			return nil, nil
		end
		ns.realmDB.neutral = ns.realmDB.neutral or { ahStock = {} }
		mdb = ns.realmDB.neutral
	elseif isNeutral == false then
		mdb = ns.realmDB
	else
		mdb = (ns.IsNeutralMarketActive and ns:IsNeutralMarketActive() and ns.GetMarketDB and ns:GetMarketDB()) or ns.realmDB
	end
	if not mdb then
		return {}, {}
	end
	mdb.demandStats = mdb.demandStats or {}
	mdb.demandWatch = mdb.demandWatch or {}
	return mdb.demandStats, mdb.demandWatch
end

local function EnsureDemandDB()
	return EnsureDemandDBForMarket(nil)
end

local function BuildPinnedSet(watch)
	local pinned = {}
	if type(watch) == "table" then
		for itemID, meta in pairs(watch) do
			if type(itemID) == "number" and type(meta) == "table" then
				pinned[itemID] = true
			end
		end
	end
	local function AddFavorites(favs)
		if type(favs) ~= "table" then
			return
		end
		for recipeID, isFav in pairs(favs) do
			if isFav == true and type(recipeID) == "number" then
				local rec = ns.GetRecipeRecord and ns:GetRecipeRecord(recipeID)
				local outID = rec and rec.outputItemID
				if outID and outID > 0 and (not watch or watch[outID] ~= false) then
					pinned[outID] = true
				end
			end
		end
	end
	if ns.charDB then
		AddFavorites(ns.charDB.favorites)
	end
	if ns.realmDB and type(ns.realmDB.chars) == "table" then
		for _, cData in pairs(ns.realmDB.chars) do
			if type(cData) == "table" then
				AddFavorites(cData.favorites)
			end
		end
	end
	return pinned
end

local function PruneDemandStats(stats, watch)
	if type(stats) ~= "table" then
		return
	end
	local count = 0
	for _ in pairs(stats) do
		count = count + 1
	end
	if count <= MAX_DEMAND_ITEMS then
		return
	end
	if not watch then
		_, watch = EnsureDemandDB()
	end
	local pinned = BuildPinnedSet(watch)
	local arr = {}
	for id, st in pairs(stats) do
		if not pinned[id] then
			arr[#arr + 1] = { id = id, ts = (type(st) == "table" and tonumber(st.lastUpdated)) or 0 }
		end
	end
	table.sort(arr, function(a, b) return a.ts < b.ts end)
	local toDrop = math.min(#arr, count - MAX_DEMAND_ITEMS)
	for i = 1, toDrop do
		stats[arr[i].id] = nil
	end
end

local function IsOnAuctionSellTab()
	if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
		local dm = AuctionHouseFrame.displayMode
		local modes = AuctionHouseFrameDisplayMode
		if modes and dm and (dm == modes.ItemSell or dm == modes.CommoditiesSell or dm == modes.Auctions) then
			return true
		end
	end
	if AuctionatorSellingFrame and AuctionatorSellingFrame:IsVisible() then
		return true
	end
	return false
end

function ns:IsDemandScanActive()
	return activeDemandBatch ~= nil
end

function ns:IsDemandAutoScanEnabled()
	return IsDemandEnabled() and (not self.db or not self.db.options or self.db.options.demandAutoScan ~= false)
end

local function CancelAutoScanTimer()
	autoScanGen = autoScanGen + 1
	if autoScanTimer and autoScanTimer.Cancel then
		autoScanTimer:Cancel()
	end
	autoScanTimer = nil
end

local function ScheduleNextDemandAutoScan(delayOverride)
	CancelAutoScanTimer()
	if not ns:IsDemandAutoScanEnabled() or not (ns.IsAuctionHouseOpen and ns.IsAuctionHouseOpen()) or IsNeutralBlocked() then
		return
	end
	if not (C_Timer and C_Timer.NewTimer) then
		return
	end
	local delay = tonumber(delayOverride) or AUTO_SCAN_INTERVAL
	local gen = autoScanGen
	autoScanTimer = C_Timer.NewTimer(delay, function()
		if gen ~= autoScanGen then
			return
		end
		autoScanTimer = nil
		if not ns:IsDemandAutoScanEnabled() or not (ns.IsAuctionHouseOpen and ns.IsAuctionHouseOpen()) or IsNeutralBlocked() then
			return
		end
		if IsOnAuctionSellTab() or IsAuctionHouseBusy() or (ns.IsSnipeBatchActive and ns:IsSnipeBatchActive()) or (InCombatLockdown and InCombatLockdown()) then
			ScheduleNextDemandAutoScan(4)
			return
		end
		ns:RunDemandScan(true)
	end)
end

local function ScheduleInitialDemandScanOnAhOpen()
	local now = time and time() or 0
	local elapsed = now - (lastDemandScanAt or 0)
	if elapsed >= MIN_WINDOW_SEC then
		ScheduleNextDemandAutoScan(1.8)
	else
		ScheduleNextDemandAutoScan(math.max(4, MIN_WINDOW_SEC - elapsed + 1))
	end
end

function ns:SetDemandAutoScanEnabled(enabled)
	if self.db and self.db.options then
		self.db.options.demandAutoScan = enabled and true or false
	end
	if enabled then
		ScheduleInitialDemandScanOnAhOpen()
	else
		CancelAutoScanTimer()
	end
	local pMod = self.modules and self.modules.byId and self.modules.byId["profit"]
	if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
		pMod:OnRefresh()
	end
end

-- Собирает список отслеживаемых предметов: избранное + ручной список + авто-добор топ профитных рецептов АХ (до 100 шт. в 1 батч)
function ns:GetDemandTrackedItems(useCachedAuto)
	local _, watch = EnsureDemandDB()
	local byItem = {}
	local list = {}
	local counts = { fav = 0, manual = 0, auto = 0 }

	local function AddItem(itemID, recipeID, sourceKind)
		if not (itemID and itemID > 0) then
			return
		end
		local existing = byItem[itemID]
		if not existing then
			local entry = {
				itemID = itemID,
				recipeID = recipeID,
				isFavorite = (sourceKind == "fav"),
				isManual = (sourceKind == "manual"),
				isAuto = (sourceKind == "auto"),
			}
			byItem[itemID] = entry
			list[#list + 1] = entry
			counts[sourceKind] = (counts[sourceKind] or 0) + 1
		else
			if sourceKind == "fav" then
				existing.isFavorite = true
			end
			if not existing.recipeID and recipeID then
				existing.recipeID = recipeID
			end
		end
	end

	-- 1. Явно добавленные вручную (наивысший приоритет, никогда не вытесняются и не затираются)
	for itemID, meta in pairs(watch) do
		if type(itemID) == "number" and itemID > 0 and type(meta) == "table" then
			AddItem(itemID, meta.recipeID, "manual")
		end
	end

	-- 2. Избранные рецепты текущего персонажа
	if self.charDB and self.charDB.favorites then
		for recipeID, isFav in pairs(self.charDB.favorites) do
			if isFav == true and type(recipeID) == "number" then
				local rec = self.GetRecipeRecord and self:GetRecipeRecord(recipeID)
				if rec and rec.outputItemID and rec.outputItemID > 0 and watch[rec.outputItemID] ~= false then
					AddItem(rec.outputItemID, recipeID, "fav")
				end
			end
		end
	end

	-- 3. Авто-добор прибыльных рецептов АХ до лимита 1 батч-запроса (100 позиций)
	if #list < BATCH_CHUNK_SIZE and self.BuildProfitList then
		local pMod = self.modules and self.modules.byId and self.modules.byId["profit"]
		local base = (pMod and pMod.GetFilters and pMod:GetFilters()) or {}
		local fKey = (base.includeAlts and "1" or "0")
			.. (base.includeTrainer and "1" or "0")
			.. (base.includeVendor and "1" or "0")
			.. (base.includeOther and "1" or "0")
		local pRev = self.GetPriceRevision and self:GetPriceRevision() or 0
		local profitRev = self.profitCacheRev or 0
		local nowT = GetTime and GetTime() or 0
		local profList
		if autoFillCache and autoFillCache.watch == watch and autoFillCache.fKey == fKey
			and autoFillCache.profitRev == profitRev
			and (autoFillCache.pRev == pRev or (useCachedAuto and (nowT - (autoFillCache.ts or 0)) < 15))
		then
			profList = autoFillCache.list
		else
			profList = self:BuildProfitList({
				channel = "ah",
				sortBy = "profit",
				profFilter = 0,
				onlyOwned = false,
				onlyHot = false,
				includeAlts = base.includeAlts == true,
				freshOnly = false,
				includeTrainer = base.includeTrainer == true,
				includeVendor = base.includeVendor == true,
				includeOther = base.includeOther == true,
			}) or {}
			autoFillCache = { watch = watch, fKey = fKey, pRev = pRev, profitRev = profitRev, ts = nowT, list = profList }
		end
		for _, e in ipairs(profList) do
			if #list >= BATCH_CHUNK_SIZE then
				break
			end
			local iid = e.outItemID
			if iid and iid > 0 and (e.profit or 0) > 0 and watch[iid] ~= false and not byItem[iid] then
				AddItem(iid, e.recipeID, "auto")
			end
		end
	end

	return list, byItem, counts
end

function ns:ClearDemandWatchExclusion(itemID)
	if not (itemID and itemID > 0) then
		return
	end
	local _, watch = EnsureDemandDB()
	if watch and watch[itemID] == false then
		watch[itemID] = nil
		BumpDemandRev()
	end
end

function ns:AddDemandWatchItem(itemID, recipeID)
	if not (itemID and itemID > 0) then
		return false
	end
	local _, watch = EnsureDemandDB()
	if type(watch[itemID]) ~= "table" then
		watch[itemID] = {
			recipeID = recipeID,
			addedAt = time and time() or 0,
		}
		return true
	end
	return false
end

function ns:AddManualDemandWatchItem(itemInput, explicitItemID, onDone)
	local function CompleteWithID(itemID)
		if not itemID or itemID <= 0 or (C_Item and C_Item.DoesItemExistByID and not C_Item.DoesItemExistByID(itemID)) then
			if self.Print then
				self:Print(L["DEMAND_ADD_NOT_FOUND"])
			end
			return false
		end
		local _, byItem = self:GetDemandTrackedItems()
		local name, _, _, link, _, hex = self:GetItemDisplay(itemID)
		local label = link or ((hex or "|cffffffff") .. (name or ("#" .. itemID)) .. "|r")
		if byItem[itemID] and byItem[itemID].isManual then
			if self.Print then
				self:Print(string.format(L["DEMAND_ADD_ALREADY"], label))
			end
			if onDone then
				onDone(itemID)
			end
			return true
		end
		local recipeID = (self.FindBestLearnedProducer and self:FindBestLearnedProducer(itemID))
			or (self.ItemProducedBy and self.ItemProducedBy[itemID] and self.ItemProducedBy[itemID][1])
			or nil
		self:AddDemandWatchItem(itemID, recipeID)
		if self.Print then
			self:Print(string.format(L["DEMAND_ADD_DONE"], label))
		end
		local pMod = self.modules and self.modules.byId and self.modules.byId["profit"]
		if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
			pMod:OnRefresh()
		end
		if onDone then
			onDone(itemID)
		end
		return true
	end

	if type(explicitItemID) == "number" and explicitItemID > 0 then
		return CompleteWithID(explicitItemID)
	end
	local uncached = {}
	local syncID = self.ResolveItemIDFromInput and self:ResolveItemIDFromInput(itemInput, uncached)
	if syncID then
		return CompleteWithID(syncID)
	end
	local s = tostring(itemInput or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s ~= "" and #uncached > 0 and self.ResolveItemIDFromInputAsync then
		if self.Print and L["ITEM_RESOLVE_SEARCHING"] then
			self:Print(string.format(L["ITEM_RESOLVE_SEARCHING"], s))
		end
		self:ResolveItemIDFromInputAsync(itemInput, function(foundID)
			CompleteWithID(foundID)
		end, uncached)
		return false
	end
	return CompleteWithID(nil)
end

function ns:RemoveDemandWatchItem(itemID)
	if not (itemID and itemID > 0) then
		return false
	end
	local stats, watch = EnsureDemandDB()
	watch[itemID] = false
	if stats[itemID] then
		stats[itemID] = nil
	end
	BumpDemandRev()
	return true
end

function ns:ImportTopProfitToDemand(limit)
	limit = limit or 20
	local pMod = self.modules and self.modules.byId and self.modules.byId["profit"]
	local base = (pMod and pMod.GetFilters and pMod:GetFilters()) or { sortBy = "profit", freshOnly = true }
	local filters = {}
	for k, v in pairs(base) do
		filters[k] = v
	end
	filters.channel = "ah"
	filters.onlyHot = false
	local list = self.BuildProfitList and self:BuildProfitList(filters) or {}
	local _, watch = EnsureDemandDB()
	local added = 0
	for _, e in ipairs(list) do
		if e.outItemID and e.outItemID > 0 and (e.profit or 0) > 0 and (not watch or watch[e.outItemID] ~= false) then
			if self:AddDemandWatchItem(e.outItemID, e.recipeID) then
				added = added + 1
				if added >= limit then
					break
				end
			end
		end
	end
	if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
		pMod:OnRefresh()
	end
	return added
end

function ns:ClearDemandStats(clearManual)
	local mdb = (self.IsNeutralMarketActive and self:IsNeutralMarketActive() and self.GetMarketDB and self:GetMarketDB()) or self.realmDB
	if mdb then
		mdb.demandStats = {}
		if clearManual then
			mdb.demandWatch = {}
		elseif type(mdb.demandWatch) == "table" then
			-- Удаляем только флаги скрытия авто-предметов (false), сохраняя все ручные позиции (table)
			for k, v in pairs(mdb.demandWatch) do
				if v == false then
					mdb.demandWatch[k] = nil
				end
			end
		end
	end
	autoFillCache = nil
	BumpDemandRev()
	local pMod = self.modules and self.modules.byId and self.modules.byId["profit"]
	if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
		pMod:OnRefresh()
	end
end

-- Запись подтверждённой собственной продажи из ProfitLog (100% достоверный сигнал спроса)
function ns:RecordDemandOwnSale(itemID, qty, isNeutralSale)
	if not IsDemandEnabled() or not (itemID and itemID > 0 and qty and qty > 0) then
		return
	end
	local stats, watch = EnsureDemandDBForMarket(isNeutralSale)
	if not stats then
		return
	end
	local now = time and time() or 0
	local st = stats[itemID]
	if type(st) ~= "table" then
		st = { scans = 0, elapsedSec = 0, unitsOut = 0, stagnantSec = 0, undercuts = 0, ownSoldUnits = 0 }
		stats[itemID] = st
	end
	st.ownSoldUnits = (st.ownSoldUnits or 0) + qty
	st.lastUpdated = now
	PruneDemandStats(stats, watch)
	BumpDemandRev()
end

local function EstimatePriorDropScans(st)
	local scans = st.scans or 0
	if scans <= 0 then
		return 0
	end
	local fromHist = 0
	if type(st.history) == "table" then
		for _, h in ipairs(st.history) do
			if type(h) == "table" and h.kind == "drop" then
				fromHist = fromHist + 1
			end
		end
	end
	local fromTime = 0
	local elapsed = st.elapsedSec or 0
	if elapsed > 0 then
		local activeSec = math.max(0, elapsed - (st.stagnantSec or 0))
		fromTime = math.floor((activeSec / elapsed) * scans + 0.5)
	end
	return math.max(fromHist, fromTime)
end

local function AppendDemandHistory(st, entry)
	st.history = st.history or {}
	st.history[#st.history + 1] = entry
	while #st.history > MAX_HISTORY_ENTRIES do
		table.remove(st.history, 1)
	end
end

local function RecordBrowseObservation(itemID, curQty, curPrice, now)
	local stats = EnsureDemandDB()
	local st = stats[itemID]
	if type(st) ~= "table" then
		st = { scans = 0, elapsedSec = 0, unitsOut = 0, stagnantSec = 0, undercuts = 0, ownSoldUnits = 0 }
		stats[itemID] = st
	end

	curQty = math.max(0, tonumber(curQty) or 0)
	curPrice = (tonumber(curPrice) and curPrice > 0) and curPrice or nil

	local histEntry
	if st.lastTs and st.lastTs > 0 and st.lastQty ~= nil then
		local dt = now - st.lastTs
		if dt < MIN_WINDOW_SEC then
			-- Не сбрасываем базовый таймер и базовую цену при частых ручных кликах; обновляем только отображаемый остаток
			st.liveQty = curQty
			st.lastUpdated = now
			return
		end
		if dt <= MAX_WINDOW_SEC then
			if st.dropScans == nil then
				st.dropScans = EstimatePriorDropScans(st)
			end
			local delta = curQty - st.lastQty
			st.scans = (st.scans or 0) + 1
			st.samples = (st.samples or 1) + 1
			st.elapsedSec = (st.elapsedSec or 0) + dt
			local undercut = (st.lastQty > 0 and curQty > 0 and curPrice and st.lastPrice and curPrice < st.lastPrice) or false
			if undercut then
				st.undercuts = (st.undercuts or 0) + 1
			end
			if delta < 0 then
				st.dropScans = (st.dropScans or 0) + 1
				local rawDrop = -delta
				local counted = rawDrop
				local clamped = false
				-- Защита от ложного всплеска при отмене огромного стека одним продавцом
				if st.lastQty >= 20 and rawDrop > math.max(15, st.lastQty * 0.65)
					and (not curPrice or not st.lastPrice or curPrice <= st.lastPrice)
				then
					counted = math.min(rawDrop, math.max(10, math.floor(st.lastQty * 0.25)))
					clamped = true
				end
				st.unitsOut = (st.unitsOut or 0) + counted
				histEntry = { ts = now, dt = dt, qty = curQty, price = curPrice, delta = delta, counted = counted, clamped = clamped or nil, undercut = undercut or nil, kind = "drop" }
			elseif curQty > 0 then
				st.stagnantSec = (st.stagnantSec or 0) + dt
				histEntry = { ts = now, dt = dt, qty = curQty, price = curPrice, delta = delta, undercut = undercut or nil, kind = "flat" }
			else
				histEntry = { ts = now, dt = dt, qty = curQty, price = curPrice, delta = delta, kind = "empty" }
			end
		else
			-- Прошло больше 40 мин: снимаем новую базовую точку
			st.samples = (st.samples or 0) + 1
			histEntry = { ts = now, dt = dt, qty = curQty, price = curPrice, kind = "reset" }
		end
	else
		st.samples = (st.samples or 0) + 1
		histEntry = { ts = now, qty = curQty, price = curPrice, kind = "init" }
	end

	if histEntry then
		AppendDemandHistory(st, histEntry)
	end
	st.lastQty = curQty
	st.liveQty = curQty
	st.lastPrice = (curQty > 0) and curPrice or nil
	st.lastTs = now
	st.lastUpdated = now
end

-- Оценка ликвидности предмета для бейджей и вкладки «Спрос»
function ns:GetDemandInfo(itemID)
	if not IsDemandEnabled() or not (itemID and itemID > 0) then
		return nil
	end
	local stats = EnsureDemandDB()
	local st = stats[itemID]
	if type(st) ~= "table" then
		return {
			tier = "none",
			rank = 0,
			label = L["DEMAND_TIER_NONE"],
			shortTag = "",
			colorHex = "|cff888888",
			ratePerHour = 0,
			scans = 0,
			elapsedSec = 0,
			unitsOut = 0,
			ownSoldUnits = 0,
			undercuts = 0,
			lastQty = nil,
			lastPrice = nil,
			lastTs = nil,
		}
	end

	local scans = st.scans or 0
	local samples = st.samples or ((st.lastTs and 1 or 0) + scans)
	local elapsedSec = st.elapsedSec or 0
	local unitsOut = st.unitsOut or 0
	local ownSold = st.ownSoldUnits or 0
	local undercuts = st.undercuts or 0
	local curQty = (st.liveQty ~= nil) and st.liveQty or st.lastQty
	local hours = math.max(0.25, elapsedSec / 3600)
	local rate = (elapsedSec > 0) and ((unitsOut + ownSold * 1.5) / hours) or 0

	local histDrops, histWindows = 0, 0
	if type(st.history) == "table" then
		for _, h in ipairs(st.history) do
			if type(h) == "table" and h.kind ~= "init" and h.kind ~= "reset" then
				histWindows = histWindows + 1
				if h.kind == "drop" then
					histDrops = histDrops + 1
				end
			end
		end
	end
	local timeDropRatio = (elapsedSec > 0) and math.max(0, (elapsedSec - (st.stagnantSec or 0)) / elapsedSec) or 0
	local histDropRatio = (histWindows > 0) and (histDrops / histWindows) or 0
	local countDropRatio = (scans > 0 and st.dropScans) and (st.dropScans / scans) or 0
	local dropRatio = math.max(timeDropRatio, histDropRatio, countDropRatio)
	local effectiveDropRatio = (scans < 4) and math.max(dropRatio, (unitsOut > 0) and 0.25 or 0) or dropRatio
	local turnover = rate / math.max(5, tonumber(curQty) or 0)

	local tier, rank, label, shortTag, hex
	if scans < 1 and ownSold == 0 then
		tier, rank = "none", 0
		label = L["DEMAND_TIER_NONE"]
		shortTag = ""
		hex = "|cff888888"
	elseif (unitsOut == 0 and ownSold == 0)
		or (scans >= 5 and ownSold == 0 and dropRatio < 0.12 and turnover < 0.04)
	then
		tier, rank = "cold", 1
		label = L["DEMAND_TIER_COLD"]
		shortTag = L["DEMAND_TAG_COLD"]
		hex = "|cffff6666"
	elseif ownSold >= 5
		or (rate >= 4 and effectiveDropRatio >= 0.25 and (turnover >= 0.08 or (rate >= 50 and effectiveDropRatio >= 0.35)))
	then
		tier, rank = "hot", 4
		label = L["DEMAND_TIER_HOT"]
		shortTag = L["DEMAND_TAG_HOT"]
		hex = "|cff40ff40"
	elseif ownSold >= 2
		or (rate >= 1.5 and effectiveDropRatio >= 0.18 and (turnover >= 0.04 or rate >= 25))
	then
		tier, rank = "warm", 3
		label = L["DEMAND_TIER_WARM"]
		shortTag = L["DEMAND_TAG_WARM"]
		hex = "|cffffd100"
	elseif rate >= 0.2 or ownSold >= 1 then
		tier, rank = "slow", 2
		label = L["DEMAND_TIER_SLOW"]
		shortTag = L["DEMAND_TAG_SLOW"]
		hex = "|cffff9944"
	else
		tier, rank = "cold", 1
		label = L["DEMAND_TIER_COLD"]
		shortTag = L["DEMAND_TAG_COLD"]
		hex = "|cffff6666"
	end

	return {
		tier = tier,
		rank = rank,
		label = label,
		shortTag = shortTag,
		colorHex = hex,
		ratePerHour = rate,
		scans = scans,
		samples = samples,
		elapsedSec = elapsedSec,
		unitsOut = unitsOut,
		ownSoldUnits = ownSold,
		undercuts = undercuts,
		lastQty = (st.liveQty ~= nil) and st.liveQty or st.lastQty,
		lastPrice = st.lastPrice,
		lastTs = st.lastTs,
	}
end

local function FinishDemandBatch(aborted, noReschedule)
	local b = activeDemandBatch
	activeDemandBatch = nil
	if b and b.warmupJob and b.warmupJob.Cancel then
		b.warmupJob:Cancel()
		b.warmupJob = nil
	end
	if b and b.timeoutTimer and b.timeoutTimer.Cancel then
		b.timeoutTimer:Cancel()
	end
	if b and not aborted then
		local now = time and time() or 0
		lastDemandScanAt = now
		for itemID in pairs(b.expected) do
			local res = b.results[itemID]
			if res then
				RecordBrowseObservation(itemID, res.qty, res.price, now)
			else
				RecordBrowseObservation(itemID, 0, nil, now)
			end
		end
		local stats, watch = EnsureDemandDB()
		PruneDemandStats(stats, watch)
		BumpDemandRev()
	elseif b and b.foreign and not b.silent and ns.Print then
		ns:Print(L["DEMAND_BUSY_FOREIGN"])
	end
	local pMod = ns.modules and ns.modules.byId and ns.modules.byId["profit"]
	if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
		pMod:OnRefresh()
	end
	if not noReschedule and ns:IsDemandAutoScanEnabled() then
		ScheduleNextDemandAutoScan()
	end
end

local SendNextDemandChunk

local function ScheduleThrottleRetry(b, fn)
	b.throttleRetries = (b.throttleRetries or 0) + 1
	if b.throttleRetries > MAX_THROTTLE_RETRIES or not (C_Timer and C_Timer.After) then
		FinishDemandBatch(true)
		return
	end
	local tok = b.token
	local idx = b.chunkIdx
	C_Timer.After(0.35, function()
		if activeDemandBatch and activeDemandBatch.token == tok and activeDemandBatch.chunkIdx == idx then
			fn()
		end
	end)
end

local function IsBrowseChannelReady()
	local now = GetTime and GetTime() or 0
	if (now - lastExternalBrowseSentAt) < INFLIGHT_EXTERNAL_BROWSE_SEC then
		return false
	end
	if C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
		return false
	end
	return true
end

SendNextDemandChunk = function()
	local b = activeDemandBatch
	if not b then
		return
	end
	if b.foreign then
		FinishDemandBatch(true)
		return
	end
	if not (ns.IsAuctionHouseOpen and ns.IsAuctionHouseOpen()) or not (C_AuctionHouse and C_AuctionHouse.SearchForItemKeys) then
		FinishDemandBatch(true)
		return
	end
	local nextChunk = b.chunks[b.chunkIdx + 1]
	if not nextChunk then
		FinishDemandBatch(false)
		return
	end
	b.awaitingResults = false
	if b.warmupJob then
		return
	end
	if ns.IsItemInfoCached and ns.WarmItemDataBatch and b.warmedChunkIdx ~= (b.chunkIdx + 1) then
		local tok = b.token
		local targetIdx = b.chunkIdx + 1
		local job = ns:WarmItemDataBatch(nextChunk, nil, function()
			if activeDemandBatch == b and b.token == tok and (b.chunkIdx + 1) == targetIdx then
				b.warmupJob = nil
				b.warmedChunkIdx = targetIdx
				SendNextDemandChunk()
			end
		end)
		if job and activeDemandBatch == b and (b.chunkIdx + 1) == targetIdx then
			b.warmupJob = job
		end
		return
	end
	if not IsBrowseChannelReady() then
		ScheduleThrottleRetry(b, SendNextDemandChunk)
		return
	end
	b.throttleRetries = 0
	b.chunkIdx = b.chunkIdx + 1
	local keys = {}
	local chunkSet = {}
	for _, id in ipairs(nextChunk) do
		if not (C_Item and C_Item.IsItemDataCachedByID) or (ns.IsItemInfoCached and ns:IsItemInfoCached(id)) then
			chunkSet[id] = true
			if C_AuctionHouse.MakeItemKey then
				keys[#keys + 1] = C_AuctionHouse.MakeItemKey(id)
			else
				keys[#keys + 1] = { itemID = id }
			end
		elseif b.expected then
			b.expected[id] = nil
		end
	end
	if #keys == 0 then
		SendNextDemandChunk()
		return
	end
	b.chunkSet = chunkSet
	b.gotInitialUpdate = false
	b.awaitingResults = true
	if not CallOwnAuctionQuery(C_AuctionHouse.SearchForItemKeys, keys, {}) then
		FinishDemandBatch(true)
	end
end

local function AbsorbBrowseResults(results, isFullSnapshot)
	local b = activeDemandBatch
	if not b or not b.chunkSet or type(results) ~= "table" then
		return
	end
	if isFullSnapshot then
		for id in pairs(b.chunkSet) do
			b.results[id] = nil
		end
	end
	for _, r in ipairs(results) do
		local id = r and r.itemKey and r.itemKey.itemID
		if id and not b.chunkSet[id] then
			-- SearchForItemKeys возвращает только предметы текущего чанка: это выдача чужого поиска
			b.foreign = true
		elseif id then
			local prev = b.results[id]
			local qty = tonumber(r.totalQuantity) or 0
			local price = (tonumber(r.minPrice) and r.minPrice > 0) and r.minPrice or nil
			if not prev then
				b.results[id] = { qty = qty, price = price }
			else
				prev.qty = prev.qty + qty
				if price and (not prev.price or price < prev.price) then
					prev.price = price
				end
			end
		end
	end
end

local function ContinueDemandBatch()
	local b = activeDemandBatch
	if not b then
		return
	end
	if b.foreign then
		-- Список браузера перезаписал чужой поиск: часть предметов пропала бы из выдачи и
		-- записалась бы как распроданная. Такой замер отбрасываем целиком.
		FinishDemandBatch(true)
		return
	end
	if C_AuctionHouse and C_AuctionHouse.HasFullBrowseResults and not C_AuctionHouse.HasFullBrowseResults() and C_AuctionHouse.RequestMoreBrowseResults then
		if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
			ScheduleThrottleRetry(b, ContinueDemandBatch)
			return
		end
		b.throttleRetries = 0
		CallOwnAuctionQuery(C_AuctionHouse.RequestMoreBrowseResults)
	else
		b.awaitingResults = false
		SendNextDemandChunk()
	end
end

function ns:RunDemandScan(silent)
	if not IsDemandEnabled() then
		return false
	end
	if activeDemandBatch then
		return false
	end
	if not (self.IsAuctionHouseOpen and self.IsAuctionHouseOpen()) then
		if not silent and self.Print then
			self:Print(L["DEMAND_NEED_AH"])
		end
		return false
	end
	if IsNeutralBlocked() then
		if not silent and self.Print then
			self:Print(L["DEMAND_NEUTRAL_SKIP"])
		end
		return false
	end
	local liveNeutral = (self.IsNeutralAuctionOpen and self.IsNeutralAuctionOpen() == true) or false
	local viewNeutral = (self.IsNeutralMarketActive and self:IsNeutralMarketActive() == true) or false
	if liveNeutral ~= viewNeutral then
		if silent then
			return false
		end
		if self.SetNeutralMarketView then
			self:SetNeutralMarketView(liveNeutral)
		end
	end
	if self.IsSnipeBatchActive and self:IsSnipeBatchActive() then
		if not silent and self.Print then
			self:Print(L["DEMAND_BUSY_SNIPER"])
		end
		return false
	end
	if self.IsAhScanActive and self:IsAhScanActive() then
		return false
	end
	if not (C_AuctionHouse and C_AuctionHouse.SearchForItemKeys) then
		return false
	end

	local tracked = self:GetDemandTrackedItems()
	if #tracked == 0 then
		if not silent and self.Print then
			self:Print(L["DEMAND_NO_ITEMS"])
		end
		return false
	end

	local expected = {}
	local chunks = {}
	local cur = {}
	for _, entry in ipairs(tracked) do
		expected[entry.itemID] = true
		cur[#cur + 1] = entry.itemID
		if #cur >= BATCH_CHUNK_SIZE then
			chunks[#chunks + 1] = cur
			cur = {}
		end
	end
	if #cur > 0 then
		chunks[#chunks + 1] = cur
	end

	demandBatchToken = demandBatchToken + 1
	local tok = demandBatchToken
	activeDemandBatch = {
		token = tok,
		expected = expected,
		chunks = chunks,
		chunkIdx = 0,
		results = {},
		silent = silent and true or false,
	}
	if C_Timer and C_Timer.NewTimer then
		activeDemandBatch.timeoutTimer = C_Timer.NewTimer(12, function()
			if activeDemandBatch and activeDemandBatch.token == tok then
				-- Ответ не пришёл (или пришёл не весь): без него отсутствие предмета в выдаче
				-- нельзя считать нулевым остатком, иначе весь список выглядит распроданным.
				FinishDemandBatch(true)
			end
		end)
	end
	SendNextDemandChunk()
	return true
end

local evFrame = CreateFrame("Frame")
for _, ev in ipairs({
	"AUCTION_HOUSE_SHOW",
	"AUCTION_HOUSE_CLOSED",
	"AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
	"AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
}) do
	pcall(evFrame.RegisterEvent, evFrame, ev)
end

evFrame:SetScript("OnEvent", function(_, event, arg1)
	if event == "AUCTION_HOUSE_SHOW" then
		local now = GetTime and GetTime() or 0
		ahOpenedAt = now
		if lastForeignWasFavorites and (now - lastForeignSearchAt) < 0.5 then
			lastForeignSearchAt = -FOREIGN_SEARCH_QUIET_SEC
			lastForeignWasFavorites = false
		end
		if ns:IsDemandAutoScanEnabled() then
			ScheduleInitialDemandScanOnAhOpen()
		end
	elseif event == "AUCTION_HOUSE_CLOSED" then
		lastExternalBrowseSentAt = -10
		CancelAutoScanTimer()
		if activeDemandBatch then
			FinishDemandBatch(true, true)
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
		if activeDemandBatch and activeDemandBatch.awaitingResults then
			activeDemandBatch.gotInitialUpdate = true
			if C_AuctionHouse and C_AuctionHouse.GetBrowseResults then
				AbsorbBrowseResults(C_AuctionHouse.GetBrowseResults(), true)
			end
			ContinueDemandBatch()
		else
			lastExternalBrowseSentAt = -10
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" and activeDemandBatch and activeDemandBatch.awaitingResults and activeDemandBatch.gotInitialUpdate and type(arg1) == "table" then
		AbsorbBrowseResults(arg1, false)
		ContinueDemandBatch()
	end
end)

function ns:AbortActiveDemandScan()
	if activeDemandBatch then
		FinishDemandBatch(true, true)
	end
end

function ns:OnNeutralModeChanged()
	autoFillCache = nil
	CancelAutoScanTimer()
	if activeDemandBatch then
		FinishDemandBatch(true)
	elseif self:IsDemandAutoScanEnabled() and self.IsAuctionHouseOpen and self.IsAuctionHouseOpen() and not IsNeutralBlocked() then
		ScheduleInitialDemandScanOnAhOpen()
	end
	if self.RefreshAhScanBar then
		self:RefreshAhScanBar()
	end
	BumpDemandRev()
end

function DemandMod:OnEnable()
	autoFillCache = nil
	BumpDemandRev()
	if ns:IsDemandAutoScanEnabled() and ns.IsAuctionHouseOpen and ns.IsAuctionHouseOpen() then
		ScheduleInitialDemandScanOnAhOpen()
	end
	local pMod = ns.modules and ns.modules.byId and ns.modules.byId["profit"]
	if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
		pMod:OnRefresh()
	end
end

function DemandMod:OnDisable()
	autoFillCache = nil
	BumpDemandRev()
	CancelAutoScanTimer()
	if activeDemandBatch then
		FinishDemandBatch(true, true)
	end
	local pMod = ns.modules and ns.modules.byId and ns.modules.byId["profit"]
	if pMod and pMod.view and pMod.view:IsVisible() and pMod.OnRefresh then
		pMod:OnRefresh()
	end
end

ns:RegisterModule(DemandMod)
