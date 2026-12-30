local ADDON_NAME, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- Снайпер материалов: целевые пороги цен, пассивный перехват сканов AH и плашка
-------------------------------------------------------------------------------
local MAX_SNIPE_STOCK_AGE = 3600 -- не сигналим по вчерашнему кэшу (> 1 часа)
local DEFAULT_SNIPE_MAX_SPEND = 100000 -- 10g по умолчанию за 1 клик выкупа
local DEFAULT_SNIPE_MAX_QTY = 200
local DEFAULT_SNIPE_MIN_RESERVE = 0
local DEFAULT_SNIPE_AUTOSCAN_INTERVAL = 5
local MIN_SNIPE_AUTOSCAN_INTERVAL = 1
local MAX_SNIPE_AUTOSCAN_INTERVAL = 15
local DEFAULT_SNIPE_DISCOUNT_PCT = 20
local MIN_SNIPE_DISCOUNT_PCT = 5
local MAX_SNIPE_DISCOUNT_PCT = 80
local EMA_SAMPLE_INTERVAL = 15
local EMA_ALPHA = 0.25
local EMA_LOW_STREAK_THRESHOLD = 4
local EMA_MAX_UP_MULT = 1.5
local EXTERNAL_AH_PAUSE_SEC = 6
local snipeBar = nil
local sniperSettingsFrame = nil
local sniperSettingsAnchorKind = nil
local sniperSettingsSpecialRegistered = false
local lastSoundAt = -10
local lastAutoScanAt = -30
local lastExternalAhActivityAt = -30
local autoScanTimerToken = 0
local lastChatHitAt = {}
local legacySnipeListCleaned = false
local pendingUiRefresh = false
local hookedAuctionFrames = {}
local pendingBuy = nil
local pendingSnipeBid = nil
local buyTokenCounter = 0
local SNIPE_BATCH_CHUNK_SIZE = 100
local SNIPE_BATCH_TIMEOUT = 6.0
local activeSnipeBatch = nil

function ns:IsSnipeBatchActive()
	return activeSnipeBatch ~= nil
end
local snipeBatchToken = 0
local pendingSnipeDetailItemID = nil
local pendingSnipeDetailQueued = nil
local detailQueryToken = 0
local lastDetailQueryAt = {}

function ns:GetActiveSnipeBatchSet()
	return activeSnipeBatch and activeSnipeBatch.chunkSet or nil
end

function ns:GetSnipeAutoScanInterval()
	local opts = self.db and self.db.options
	local v = opts and tonumber(opts.snipeAutoScanInterval)
	if not v then
		return DEFAULT_SNIPE_AUTOSCAN_INTERVAL
	end
	v = math.floor(v + 0.5)
	if v < MIN_SNIPE_AUTOSCAN_INTERVAL then
		return MIN_SNIPE_AUTOSCAN_INTERVAL
	elseif v > MAX_SNIPE_AUTOSCAN_INTERVAL then
		return MAX_SNIPE_AUTOSCAN_INTERVAL
	end
	return v
end

function ns:GetSnipeDiscountPct()
	local opts = self.db and self.db.options
	local v = opts and tonumber(opts.snipeDiscountPct)
	if not v then
		return DEFAULT_SNIPE_DISCOUNT_PCT
	end
	v = math.floor(v + 0.5)
	if v < MIN_SNIPE_DISCOUNT_PCT then
		return MIN_SNIPE_DISCOUNT_PCT
	elseif v > MAX_SNIPE_DISCOUNT_PCT then
		return MAX_SNIPE_DISCOUNT_PCT
	end
	return v
end

function ns:GetSnipeDiscountRatio()
	return (100 - self:GetSnipeDiscountPct()) / 100
end

local function ParseSnipeDiscountPct(text)
	if text == nil then
		return DEFAULT_SNIPE_DISCOUNT_PCT
	end
	local s = tostring(text):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%%$", "")
	if s == "" then
		return DEFAULT_SNIPE_DISCOUNT_PCT
	end
	if not s:match("^%d+$") then
		return nil
	end
	local n = tonumber(s)
	if not n or n < MIN_SNIPE_DISCOUNT_PCT or n > MAX_SNIPE_DISCOUNT_PCT then
		return nil
	end
	return n
end

function ns:IsSnipeTargetEnabled(target)
	return target ~= nil and target.enabled ~= false
end

function ns:GetSnipeLiveMarketPrice(itemID)
	if not itemID or itemID <= 0 then
		return nil, nil
	end
	local mdb = self.GetMarketDB and self:GetMarketDB() or self.realmDB
	local stock = mdb and mdb.ahStock and mdb.ahStock[itemID]
	local now = time and time() or 0
	if stock and stock.price and stock.price > 0 then
		if not stock.ts or stock.ts <= 0 or now <= 0 or (now - stock.ts) <= MAX_SNIPE_STOCK_AGE then
			return stock.price, "live"
		end
	end
	local p, src = self:GetAuctionPrice(itemID)
	return p, src
end

local function UpdateSnipeMarketEMA(target, livePrice, now, stockTs)
	if not (target and livePrice and livePrice > 0) then
		return false
	end
	if (ns.IsNeutralAuctionOpen and ns.IsNeutralAuctionOpen())
		or (ns.IsNeutralMarketActive and ns:IsNeutralMarketActive())
	then
		return false
	end
	local opts = ns.db and ns.db.options
	if opts and opts.snipeAutoReprice == false then
		return false
	end
	if target.manual == true then
		return false
	end
	if stockTs and stockTs > 0 and (target.lastEmaStockTs or 0) >= stockTs then
		return false
	end
	local lastAt = target.lastEmaAt or 0
	if now > 0 and lastAt > 0 and (now - lastAt) < EMA_SAMPLE_INTERVAL then
		return false
	end
	if stockTs and stockTs > 0 then
		target.lastEmaStockTs = stockTs
	end
	local ratio = ns:GetSnipeDiscountRatio()
	if not target.emaPrice or target.emaPrice <= 0 then
		target.emaPrice = livePrice
		target.lastEmaAt = now
		target.lowStreak = 0
		-- При первичной инициализации якоря не сбиваем уже сработавший хит вниз
		if livePrice > (target.maxPrice or 0) then
			local newMax = math.max(1, math.floor(target.emaPrice * ratio + 0.5))
			if newMax ~= target.maxPrice then
				target.maxPrice = newMax
				target.ts = now
				return true
			end
		end
		return false
	end

	if livePrice <= (target.maxPrice or 0) then
		-- Похоже на дешёвый лот: игнорируем разовые выбросы, тянем якорь вниз только при устойчивом падении рынка
		target.lowStreak = (target.lowStreak or 0) + 1
		target.lastEmaAt = now
		if target.lowStreak < EMA_LOW_STREAK_THRESHOLD then
			return false
		end
		target.emaPrice = math.max(1, math.floor(target.emaPrice * (1 - EMA_ALPHA) + livePrice * EMA_ALPHA + 0.5))
	else
		target.lowStreak = 0
		target.lastEmaAt = now
		local capped = math.min(livePrice, math.max(1, math.floor(target.emaPrice * EMA_MAX_UP_MULT + 0.5)))
		target.emaPrice = math.max(1, math.floor(target.emaPrice * (1 - EMA_ALPHA) + capped * EMA_ALPHA + 0.5))
	end

	local newMax = math.max(1, math.floor(target.emaPrice * ratio + 0.5))
	if newMax ~= target.maxPrice then
		target.maxPrice = newMax
		target.ts = now
		return true
	end
	return false
end

local function ParseAutoScanInterval(text)
	if text == nil then
		return DEFAULT_SNIPE_AUTOSCAN_INTERVAL
	end
	local s = tostring(text):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then
		return DEFAULT_SNIPE_AUTOSCAN_INTERVAL
	end
	if not s:match("^%d+$") then
		return nil
	end
	local n = tonumber(s)
	if not n or n < MIN_SNIPE_AUTOSCAN_INTERVAL or n > MAX_SNIPE_AUTOSCAN_INTERVAL then
		return nil
	end
	return n
end

local function EnsureSnipeDB()
	if not ns.realmDB then
		return {}
	end
	ns.realmDB.snipeTargets = ns.realmDB.snipeTargets or {}
	return ns.realmDB.snipeTargets
end

local IsAuctionHouseOpen = ns.IsAuctionHouseOpen

local function GetActiveAuctionFrame()
	if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
		return AuctionHouseFrame
	end
	if AuctionFrame and AuctionFrame:IsShown() then
		return AuctionFrame
	end
	return nil
end

local function StopSnipeAutoScan()
	autoScanTimerToken = autoScanTimerToken + 1
end

local ScheduleNextSnipeAutoScan

function ns:SetSnipeAutoScanEnabled(on)
	local enabled = (on == true)
	if self.db and self.db.options then
		self.db.options.snipeAutoScan = enabled
	end
	if snipeBar and snipeBar.autoScanCb then
		snipeBar.autoScanCb:SetChecked(enabled)
	end
	if sniperSettingsFrame and sniperSettingsFrame.cbAutoScan then
		sniperSettingsFrame.cbAutoScan:SetChecked(enabled)
	end
	if enabled then
		ScheduleNextSnipeAutoScan(0.1)
	else
		StopSnipeAutoScan()
	end
	self:RefreshSnipeUI()
end

ScheduleNextSnipeAutoScan = function(delayOverride)
	autoScanTimerToken = autoScanTimerToken + 1
	local tok = autoScanTimerToken
	if not (C_Timer and C_Timer.After) then
		return
	end
	if not (C_AuctionHouse and C_AuctionHouse.SearchForItemKeys) then
		return
	end
	if not IsAuctionHouseOpen() then
		return
	end
	if not (ns.IsModuleEnabled and ns:IsModuleEnabled("profit")) then
		return
	end
	if not (ns.db and ns.db.options and ns.db.options.snipeAutoScan == true) then
		return
	end
	if #ns:GetActiveSnipeTargetList() == 0 then
		return
	end
	local delay = delayOverride or ns:GetSnipeAutoScanInterval()
	if delay < 0.1 then
		delay = 0.1
	end
	C_Timer.After(delay, function()
		if tok ~= autoScanTimerToken then
			return
		end
		if not IsAuctionHouseOpen() then
			return
		end
		if not (ns.IsModuleEnabled and ns:IsModuleEnabled("profit")) then
			return
		end
		if not (ns.db and ns.db.options and ns.db.options.snipeAutoScan == true) then
			return
		end
		if #ns:GetActiveSnipeTargetList() == 0 then
			return
		end
		if activeSnipeBatch then
			return
		end
		if ns.IsDemandScanActive and ns:IsDemandScanActive() then
			ScheduleNextSnipeAutoScan(2.0)
			return
		end
		if pendingBuy then
			ScheduleNextSnipeAutoScan(2.0)
			return
		end
		if ns.IsAhScanActive and ns:IsAhScanActive() then
			ScheduleNextSnipeAutoScan(2.0)
			return
		end
		-- Пауза, если игрок на вкладке выставления лотов (Blizzard Sell или Auctionator Selling)
		local onSellTab = (AuctionatorSellingFrame and AuctionatorSellingFrame:IsVisible())
			or (AuctionHouseFrame and AuctionHouseFrame.displayMode and Enum and Enum.AuctionHouseDisplayMode
				and (AuctionHouseFrame.displayMode == Enum.AuctionHouseDisplayMode.ItemSell
					or AuctionHouseFrame.displayMode == Enum.AuctionHouseDisplayMode.CommoditiesSell))
		if onSellTab then
			ScheduleNextSnipeAutoScan(3.0)
			return
		end
		local now = GetTime and GetTime() or 0
		local sinceExt = now - lastExternalAhActivityAt
		if sinceExt >= 0 and sinceExt < EXTERNAL_AH_PAUSE_SEC then
			ScheduleNextSnipeAutoScan(math.max(0.5, EXTERNAL_AH_PAUSE_SEC - sinceExt + 0.2))
			return
		end
		if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
			ScheduleNextSnipeAutoScan(0.6)
			return
		end
		lastAutoScanAt = now
		ns:SearchSnipeTargetsOnAH()
	end)
end

local QUEUE_PENDING_MAX_AGE = 30 * 86400

local function EnsureQueuePendingDB()
	if not ns.charDB then
		return {}
	end
	ns.charDB.snipeQueuePending = ns.charDB.snipeQueuePending or {}
	return ns.charDB.snipeQueuePending
end

local function GetOwnedBagAndBankCount(itemID)
	if not itemID or itemID <= 0 then
		return 0
	end
	local inBags = ns.GetBagCount and ns:GetBagCount(itemID) or 0
	local inBank = ns.GetBankCount and ns:GetBankCount(itemID) or 0
	return inBags + inBank
end

function ns:GetPendingMailCount(itemID)
	if not itemID or itemID <= 0 then
		return 0
	end
	local pending = EnsureQueuePendingDB()
	local entry = pending[itemID]
	if type(entry) == "table" then
		return math.max(0, tonumber(entry.qty) or 0)
	end
	return 0
end

function ns:IsSnipeQueueCapEnabled()
	return (self.db and self.db.options and self.db.options.snipeLimitByQueue == true)
end

function ns:OnSnipeQueueAhPurchase(itemID, qty)
	if not (itemID and itemID > 0 and qty and qty > 0) then
		return
	end
	local pending = EnsureQueuePendingDB()
	local now = time and time() or 0
	local curHave = GetOwnedBagAndBankCount(itemID)
	local entry = pending[itemID]
	if type(entry) == "table" then
		local prevHave = tonumber(entry.lastHave) or curHave
		if curHave > prevHave then
			entry.qty = math.max(0, (tonumber(entry.qty) or 0) - (curHave - prevHave))
		end
		entry.qty = (tonumber(entry.qty) or 0) + qty
		entry.lastHave = curHave
		entry.ts = now
	else
		pending[itemID] = {
			qty = qty,
			lastHave = curHave,
			ts = now,
		}
	end
	self.snipePendingRev = (self.snipePendingRev or 0) + 1
	if self:IsSnipeQueueCapEnabled() then
		self:RefreshSnipeUI()
	end
	if self.RefreshQueueAndShoppingView then
		self:RefreshQueueAndShoppingView()
	end
end

function ns:ReconcileSnipeQueuePending(rescanBags)
	if rescanBags and self.ScanBagsNow then
		self:ScanBagsNow(true)
	end
	local pending = EnsureQueuePendingDB()
	local now = time and time() or 0
	local changed = false
	for itemID, entry in pairs(pending) do
		if type(entry) ~= "table" or (tonumber(entry.qty) or 0) <= 0
			or (now > 0 and (tonumber(entry.ts) or 0) > 0 and (now - entry.ts) > QUEUE_PENDING_MAX_AGE)
		then
			pending[itemID] = nil
			changed = true
		else
			local curHave = GetOwnedBagAndBankCount(itemID)
			local prevHave = tonumber(entry.lastHave) or 0
			if curHave > prevHave then
				local newQty = math.max(0, (tonumber(entry.qty) or 0) - (curHave - prevHave))
				if newQty ~= entry.qty then
					changed = true
				end
				entry.qty = newQty
			end
			entry.lastHave = curHave
			if (entry.qty or 0) <= 0 then
				pending[itemID] = nil
				changed = true
			end
		end
	end
	if changed then
		self.snipePendingRev = (self.snipePendingRev or 0) + 1
	end
	return changed
end

local function ReconcileSnipeQueuePendingWithInbox()
	local pending = EnsureQueuePendingDB()
	if next(pending) == nil or not GetInboxNumItems then
		return false
	end
	local changed = ns:ReconcileSnipeQueuePending(false)
	if next(pending) == nil then
		return changed
	end
	local numItems, totalItems = GetInboxNumItems()
	numItems = tonumber(numItems) or 0
	totalItems = tonumber(totalItems) or numItems
	if totalItems > numItems then
		return changed
	end
	local inboxCounts = {}
	local maxAtt = ATTACHMENTS_MAX_RECEIVE or 12
	for i = 1, numItems do
		for a = 1, maxAtt do
			local itemID, count = nil, nil
			if GetInboxItem then
				local _, id, _, cnt = GetInboxItem(i, a)
				if type(id) == "number" and id > 0 then
					itemID = id
					count = tonumber(cnt) or 1
				end
			end
			if not itemID and GetInboxItemLink then
				local link = GetInboxItemLink(i, a)
				local id = link and tonumber(link:match("item:(%d+)"))
				if id and id > 0 then
					itemID = id
					count = count or 1
				end
			end
			if itemID and itemID > 0 then
				inboxCounts[itemID] = (inboxCounts[itemID] or 0) + math.max(1, count or 1)
			end
		end
	end
	for itemID, entry in pairs(pending) do
		local inMail = inboxCounts[itemID] or 0
		if (tonumber(entry.qty) or 0) > inMail then
			changed = true
			if inMail > 0 then
				entry.qty = inMail
			else
				pending[itemID] = nil
			end
		end
	end
	if changed then
		ns.snipePendingRev = (ns.snipePendingRev or 0) + 1
	end
	return changed
end

local function GetFactionSnipeReferencePrice(itemID)
	if not ((ns.IsNeutralAuctionOpen and ns.IsNeutralAuctionOpen())
		or (ns.IsNeutralMarketActive and ns:IsNeutralMarketActive()))
	then
		return ns:GetSnipeLiveMarketPrice(itemID)
	end
	local stock = ns.realmDB and ns.realmDB.ahStock and ns.realmDB.ahStock[itemID]
	local now = time and time() or 0
	if stock and stock.price and stock.price > 0 then
		if not stock.ts or stock.ts <= 0 or now <= 0 or (now - stock.ts) <= MAX_SNIPE_STOCK_AGE then
			return stock.price
		end
	end
	return ns.GetAuctionPrice and (ns:GetAuctionPrice(itemID, true)) or nil
end

local function ExpandLearnedRawReagents(itemID, parentMaxPrice, ratio, outFn, visited, depth)
	depth = depth or 0
	if depth >= 3 or not (itemID and itemID > 0) then
		return
	end
	visited = visited or {}
	local prodID, rec = ns.FindBestLearnedProducer and ns:FindBestLearnedProducer(itemID, visited)
	if not (prodID and rec) then
		return
	end
	visited[prodID] = true
	local numMade = math.max(1, rec.numMade or 1)
	local vendorCost = 0
	local ahReagents = {}
	local totalOtherAhCost = 0
	for _, rg in ipairs(rec.reagents) do
		if rg.itemID and rg.itemID > 0 and (rg.quantity or 0) > 0 then
			if ns.IsVendorItem and ns:IsVendorItem(rg.itemID) then
				local vp = ns.GetVendorPrice and ns:GetVendorPrice(rg.itemID) or 0
				vendorCost = vendorCost + vp * rg.quantity
			else
				local curP = GetFactionSnipeReferencePrice(rg.itemID)
				ahReagents[#ahReagents + 1] = {
					itemID = rg.itemID,
					qty = rg.quantity,
					curP = curP,
				}
				if curP and curP > 0 then
					totalOtherAhCost = totalOtherAhCost + curP * rg.quantity
				end
			end
		end
	end
	local ahBudget = (parentMaxPrice and parentMaxPrice > 0) and (parentMaxPrice * numMade - vendorCost) or nil
	for _, rg in ipairs(ahReagents) do
		if rg.curP and rg.curP > 0 then
			local targetP = math.max(1, math.floor(rg.curP * ratio + 0.5))
			if ahBudget and ahBudget > 0 then
				local otherCost = (#ahReagents > 1) and math.max(0, totalOtherAhCost - rg.curP * rg.qty) or 0
				local availForThis = ahBudget - otherCost
				if availForThis > 0 then
					local capP = math.max(1, math.floor(availForThis / math.max(1, rg.qty)))
					if capP < targetP then
						targetP = capP
					end
				end
			end
			outFn(rg.itemID, rg.curP, targetP, prodID)
			ExpandLearnedRawReagents(rg.itemID, targetP, ratio, outFn, visited, depth + 1)
		end
	end
	visited[prodID] = nil
end

local function ComputeIndirectRawNeed(shopping, pending, targetItemID)
	local totalNeed = 0
	local function Walk(parentID, neededOut, visited, depth)
		if depth >= 3 or neededOut <= 0 then
			return
		end
		local prodID, rec = ns.FindBestLearnedProducer and ns:FindBestLearnedProducer(parentID, visited)
		if not (prodID and rec) then
			return
		end
		visited[prodID] = true
		local crafts = math.ceil(neededOut / math.max(1, rec.numMade or 1))
		for _, rg in ipairs(rec.reagents) do
			if rg.itemID and rg.itemID > 0 and (rg.quantity or 0) > 0 then
				local rgNeed = crafts * rg.quantity
				if rg.itemID == targetItemID then
					totalNeed = totalNeed + rgNeed
				elseif not (ns.IsVendorItem and ns:IsVendorItem(rg.itemID)) then
					local pEntry = pending[rg.itemID]
					local rgPending = (type(pEntry) == "table" and tonumber(pEntry.qty)) or 0
					local rgOwned = GetOwnedBagAndBankCount(rg.itemID)
					local rgShort = math.max(0, rgNeed - rgOwned - math.max(0, rgPending))
					if rgShort > 0 then
						Walk(rg.itemID, rgShort, visited, depth + 1)
					end
				end
			end
		end
		visited[prodID] = nil
	end
	for _, sItem in ipairs(shopping or {}) do
		local sRem = math.max(0, tonumber(sItem.toBuy) or 0)
		if sItem.itemID and sItem.itemID ~= targetItemID and sRem > 0 then
			Walk(sItem.itemID, sRem, {}, 0)
		end
	end
	return totalNeed
end

local snipeQueueRemCache = nil

function ns:GetSnipeQueueRemaining(itemID)
	if not self:IsSnipeQueueCapEnabled() then
		return nil, 0, 0
	end
	if not itemID or itemID <= 0 then
		return 0, 0, 0
	end
	local invRev = self.invRev or 0
	local queueRev = self.queueRev or 0
	local priceRev = (self.GetPriceRevision and self:GetPriceRevision()) or 0
	local pendRev = self.snipePendingRev or 0
	if not snipeQueueRemCache
		or snipeQueueRemCache.invRev ~= invRev
		or snipeQueueRemCache.queueRev ~= queueRev
		or snipeQueueRemCache.priceRev ~= priceRev
		or snipeQueueRemCache.pendRev ~= pendRev
	then
		local shopping = self.GetShoppingList and self:GetShoppingList() or {}
		local directByItem = {}
		for _, item in ipairs(shopping) do
			if item.itemID then
				directByItem[item.itemID] = item
			end
		end
		local subcraftOutByItem = {}
		local queueConsumerNeedByItem = {}
		local nonSubProdByItem = {}
		if self.GetQueue and self.GetRecipeRecord then
			for _, cmd in ipairs(self:GetQueue()) do
				if cmd.recipeID and (cmd.count or 0) > 0 then
					local rec = self:GetRecipeRecord(cmd.recipeID)
					if rec then
						for _, rg in ipairs(rec.reagents or {}) do
							if rg.itemID and (rg.quantity or 0) > 0 then
								queueConsumerNeedByItem[rg.itemID] = (queueConsumerNeedByItem[rg.itemID] or 0) + (rg.quantity * cmd.count)
							end
						end
						if rec.outputItemID and rec.outputItemID > 0 then
							local outQty = cmd.count * math.max(1, rec.numMade or 1)
							if cmd.isSubcraft then
								subcraftOutByItem[rec.outputItemID] = (subcraftOutByItem[rec.outputItemID] or 0) + outQty
							else
								nonSubProdByItem[rec.outputItemID] = (nonSubProdByItem[rec.outputItemID] or 0) + outQty
							end
						end
					end
				end
			end
		end
		snipeQueueRemCache = {
			invRev = invRev,
			queueRev = queueRev,
			priceRev = priceRev,
			pendRev = pendRev,
			shopping = shopping,
			directByItem = directByItem,
			subcraftOutByItem = subcraftOutByItem,
			queueConsumerNeedByItem = queueConsumerNeedByItem,
			nonSubProdByItem = nonSubProdByItem,
			byItem = {},
		}
	end
	local cached = snipeQueueRemCache.byItem[itemID]
	if cached then
		return cached[1], cached[2], cached[3]
	end

	local shopping = snipeQueueRemCache.shopping
	local directEntry = snipeQueueRemCache.directByItem[itemID]
	local subOutNeed = snipeQueueRemCache.subcraftOutByItem[itemID] or 0
	local pending = EnsureQueuePendingDB()
	local pendingQty = (type(pending[itemID]) == "table" and tonumber(pending[itemID].qty)) or 0
	pendingQty = math.max(0, pendingQty)
	local indirectNeed = ComputeIndirectRawNeed(shopping, pending, itemID)
	local rem, toBuy
	if directEntry then
		local directToBuy = math.max(0, tonumber(directEntry.toBuy) or 0)
		local excessOwned = math.max(0, ((directEntry.inBank or 0) + (directEntry.inMail or 0)) - (directEntry.missing or 0))
		rem = directToBuy + math.max(0, indirectNeed - excessOwned)
		toBuy = rem + pendingQty
	elseif subOutNeed > 0 then
		local owned = GetOwnedBagAndBankCount(itemID)
		local consumerNeed = snipeQueueRemCache.queueConsumerNeedByItem[itemID] or 0
		local nonSubProd = snipeQueueRemCache.nonSubProdByItem[itemID] or 0
		local subNeed = math.min(subOutNeed, math.max(0, consumerNeed - nonSubProd - owned))
		local indNeed = math.max(0, indirectNeed - owned)
		toBuy = math.max(subNeed, indNeed)
		rem = math.max(0, toBuy - pendingQty)
	else
		local owned = GetOwnedBagAndBankCount(itemID)
		rem = math.max(0, indirectNeed - owned - pendingQty)
		toBuy = math.max(0, indirectNeed - owned)
	end
	snipeQueueRemCache.byItem[itemID] = { rem, toBuy, pendingQty }
	return rem, toBuy, pendingQty
end

function ns:GetSnipeTargets()
	return EnsureSnipeDB()
end

function ns:GetSnipeTargetList()
	local targets = EnsureSnipeDB()
	local list = {}
	for _, t in pairs(targets) do
		list[#list + 1] = t
	end
	table.sort(list, function(a, b)
		return (a.itemID or 0) < (b.itemID or 0)
	end)
	return list
end

function ns:GetActiveSnipeTargetList()
	local targets = EnsureSnipeDB()
	local capByQueue = self:IsSnipeQueueCapEnabled()
	local list = {}
	for _, t in pairs(targets) do
		if t and t.enabled ~= false then
			if (not capByQueue) or ((self:GetSnipeQueueRemaining(t.itemID) or 0) > 0) then
				list[#list + 1] = t
			end
		end
	end
	table.sort(list, function(a, b)
		return (a.itemID or 0) < (b.itemID or 0)
	end)
	return list
end

function ns:SetSnipeTargetEnabled(itemID, enabled)
	local targets = EnsureSnipeDB()
	local t = targets[itemID]
	if not t then
		return
	end
	t.enabled = (enabled == true)
	if not t.enabled then
		if self.snipeHits then
			self.snipeHits[itemID] = nil
		end
	else
		self:EvaluateSnipeItem(itemID, true)
		if not activeSnipeBatch then
			ScheduleNextSnipeAutoScan()
		end
	end
	self:RefreshSnipeUI()
end

function ns:AddSnipeTarget(itemID, maxPrice, recipeID, deferSync, isManual)
	if not itemID or itemID <= 0 or not maxPrice or maxPrice <= 0 then
		return false
	end
	local targets = EnsureSnipeDB()
	local prev = targets[itemID]
	local now = time and time() or 0
	local liveP = GetFactionSnipeReferencePrice(itemID)
	targets[itemID] = {
		itemID = itemID,
		maxPrice = math.max(1, math.floor(maxPrice + 0.5)),
		recipeID = recipeID or (prev and prev.recipeID),
		ts = now,
		enabled = (prev and prev.enabled == false) and false or true,
		manual = (isManual == true),
		emaPrice = (liveP and liveP > 0) and liveP or (prev and prev.emaPrice) or nil,
		lastEmaAt = (liveP and liveP > 0) and now or (prev and prev.lastEmaAt) or 0,
		lowStreak = 0,
	}
	self:EvaluateSnipeItem(itemID, true)
	if not deferSync then
		self:RefreshSnipeUI()
		if not activeSnipeBatch then
			ScheduleNextSnipeAutoScan()
		end
	end
	return true
end

local function NormalizeMoneyString(s)
	return s:gsub(",", ".")
		:gsub("Г", "g"):gsub("г", "g")
		:gsub("З", "g"):gsub("з", "g")
		:gsub("С", "s"):gsub("с", "s")
		:gsub("М", "c"):gsub("м", "c")
		:gsub("G", "g"):gsub("S", "s"):gsub("C", "c")
		:gsub("%s+", "")
end

function ns.ParseMoneyInput(text)
	if text == nil then
		return nil
	end
	local s = tostring(text):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then
		return nil
	end
	s = NormalizeMoneyString(s)
	local gStr = s:match("(%d*%.?%d+)g")
	local sStr = s:match("(%d*%.?%d+)s")
	local cStr = s:match("(%d*%.?%d+)c")
	if gStr or sStr or cStr then
		local rem = s
		if gStr then rem = rem:gsub(gStr:gsub("%.", "%%.") .. "g", "", 1) end
		if sStr then rem = rem:gsub(sStr:gsub("%.", "%%.") .. "s", "", 1) end
		if cStr then rem = rem:gsub(cStr:gsub("%.", "%%.") .. "c", "", 1) end
		if rem ~= "" then
			return nil
		end
		local total = (tonumber(gStr) or 0) * 10000 + (tonumber(sStr) or 0) * 100 + (tonumber(cStr) or 0)
		total = math.floor(total + 0.5)
		return (total > 0) and total or nil
	end
	local num = tonumber(s)
	if not num or num <= 0 then
		return nil
	end
	return math.max(1, math.floor(num * 10000 + 0.5))
end

function ns.FormatMoneyPlain(copper)
	local c = math.max(0, math.floor(tonumber(copper) or 0))
	if c <= 0 then
		return ""
	end
	local g = math.floor(c / 10000)
	local s = math.floor((c % 10000) / 100)
	local m = c % 100
	local parts = {}
	if g > 0 then parts[#parts + 1] = g .. "g" end
	if s > 0 then parts[#parts + 1] = s .. "s" end
	if m > 0 or #parts == 0 then parts[#parts + 1] = m .. "c" end
	return table.concat(parts, " ")
end

function ns:GetSnipeBuyLimits()
	local opts = self.db and self.db.options
	local maxSpend = (opts and opts.snipeMaxSpend ~= nil) and tonumber(opts.snipeMaxSpend) or DEFAULT_SNIPE_MAX_SPEND
	local maxQty = (opts and opts.snipeMaxQty ~= nil) and tonumber(opts.snipeMaxQty) or DEFAULT_SNIPE_MAX_QTY
	local minReserve = (opts and opts.snipeMinReserve ~= nil) and tonumber(opts.snipeMinReserve) or DEFAULT_SNIPE_MIN_RESERVE
	maxSpend = math.max(0, math.floor((maxSpend or 0) + 0.5))
	maxQty = math.max(0, math.floor((maxQty or 0) + 0.5))
	minReserve = math.max(0, math.floor((minReserve or 0) + 0.5))
	return maxSpend, maxQty, minReserve
end

function ns:FormatSnipeLimitsSummary()
	local maxSpend, maxQty, minReserve = self:GetSnipeBuyLimits()
	local parts = {}
	if maxSpend > 0 then
		parts[#parts + 1] = "<= " .. self.FormatMoney(maxSpend)
	end
	if minReserve > 0 then
		parts[#parts + 1] = L["SNIPE_LIMIT_MIN_RESERVE"] .. " " .. self.FormatMoney(minReserve)
	end
	if maxQty > 0 then
		parts[#parts + 1] = "x" .. maxQty
	end
	if self:IsSnipeQueueCapEnabled() then
		parts[#parts + 1] = L["SNIPE_LIMIT_QUEUE_SHORT"]
	end
	if #parts == 0 then
		return L["SNIPE_LIMIT_UNLIMITED"]
	end
	return table.concat(parts, " | ")
end

local function ComputeAvailableSnipeBudget(money)
	local maxSpend, maxQty, minReserve = ns:GetSnipeBuyLimits()
	local m = math.max(0, tonumber(money) or 0)
	local avail = math.max(0, m - minReserve)
	local budget = (maxSpend > 0) and math.min(avail, maxSpend) or avail
	return budget, maxQty, maxSpend, minReserve
end

local function ClassifyBudgetBlock(money, price, maxSpend, minReserve)
	local m = math.max(0, tonumber(money) or 0)
	if m < price then
		return "nomoney"
	end
	if minReserve > 0 and (m - minReserve) < price then
		return "reserve"
	end
	if maxSpend > 0 and price > maxSpend then
		return "budget"
	end
	return "nomoney"
end

local function ValidateBuyoutSpend(totalPrice, money)
	local tp = tonumber(totalPrice) or 0
	local m = math.max(0, tonumber(money) or 0)
	if tp <= 0 then
		return true, nil
	end
	local maxSpend, _, minReserve = ns:GetSnipeBuyLimits()
	if tp > m then
		return false, L["SNIPE_BUY_NOMONEY"]
	end
	if minReserve > 0 and (m - tp) < minReserve then
		return false, string.format(L["SNIPE_BUY_RESERVE_CAP"], ns.FormatMoney(minReserve))
	end
	if maxSpend > 0 and tp > maxSpend then
		return false, string.format(L["SNIPE_BUY_BUDGET_CAP"], ns.FormatMoney(tp), ns.FormatMoney(maxSpend))
	end
	return true, nil
end

local function ParseOptionalMoneyLimit(text)
	local s = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" or s == "0" then
		return 0
	end
	local norm = NormalizeMoneyString(s)
	if norm == "0.0"
		or norm:match("^0+[gsc]$")
		or norm:match("^0+g0+s$")
		or norm:match("^0+g0+s0+c$")
		or norm:match("^0+s0+c$")
	then
		return 0
	end
	return ns.ParseMoneyInput(s)
end

local function ParseOptionalQtyLimit(text)
	local s = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then
		return 0
	end
	local n = tonumber(s:match("^(%d+)$"))
	if n == nil or n < 0 then
		return nil
	end
	return math.floor(n)
end

function ns:ResolveItemIDFromInput(input, collectUncached)
	if input == nil then
		return nil
	end
	local s = tostring(input):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then
		return nil
	end
	local fromLink = tonumber(s:match("item:(%d+)"))
	if fromLink and fromLink > 0 then
		if C_Item and C_Item.DoesItemExistByID and not C_Item.DoesItemExistByID(fromLink) then
			return nil
		end
		return fromLink
	end
	local pureID = tonumber(s:match("^(%d+)$"))
	if pureID and pureID > 0 then
		if C_Item and C_Item.DoesItemExistByID and not C_Item.DoesItemExistByID(pureID) then
			return nil
		end
		return pureID
	end
	if C_Item and C_Item.GetItemInfoInstant then
		local ok, id = pcall(C_Item.GetItemInfoInstant, s)
		if ok and type(id) == "number" and id > 0 then
			return id
		end
	end
	if C_Item and C_Item.GetItemInfo then
		local ok, _, link = pcall(C_Item.GetItemInfo, s)
		local id = ok and link and tonumber(link:match("item:(%d+)"))
		if id and id > 0 then
			return id
		end
	end

	-- Поиск по известным TradeFlow предметам (только по локальному кэшу GetItemNameByID, без флуда запросов на сервер)
	local qLow = ns.Utf8Lower(s)
	local getNameByID = C_Item and C_Item.GetItemNameByID
	local checked = {}
	local subMatchID, subMatchLen = nil, math.huge
	local function CheckItem(id, trackUncached)
		if not (type(id) == "number" and id > 0) or checked[id] then
			return nil
		end
		checked[id] = true
		local itemName = getNameByID and getNameByID(id) or nil
		if type(itemName) == "string" and itemName ~= "" then
			local itemLow = ns.Utf8Lower(itemName)
			if itemName == s or itemLow == qLow then
				return id
			end
			if itemLow:find(qLow, 1, true) and #itemName < subMatchLen then
				subMatchID = id
				subMatchLen = #itemName
			end
		elseif trackUncached and collectUncached then
			collectUncached[#collectUncached + 1] = id
		end
		return nil
	end
	local function CheckTableKeys(tbl, trackUncached)
		if type(tbl) ~= "table" then
			return nil
		end
		for id in pairs(tbl) do
			if type(id) == "number" and CheckItem(id, trackUncached) then
				return id
			end
		end
		return nil
	end

	local hit = CheckTableKeys(EnsureSnipeDB(), true)
	if hit then return hit end
	if self.charDB then
		hit = CheckTableKeys(self.charDB.bags, true) or CheckTableKeys(self.charDB.bank, true)
		if hit then return hit end
	end
	if self.realmDB then
		for _, cData in pairs(self.realmDB.chars or {}) do
			if type(cData) == "table" then
				hit = CheckTableKeys(cData.bags, true) or CheckTableKeys(cData.bank, true)
				if hit then return hit end
			end
		end
		hit = CheckTableKeys(self.realmDB.ahStock, true)
			or CheckTableKeys(self.realmDB.demandStats, true)
			or CheckTableKeys(self.realmDB.demandWatch, true)
		if hit then return hit end
		if type(self.realmDB.neutral) == "table" then
			hit = CheckTableKeys(self.realmDB.neutral.ahStock, true)
				or CheckTableKeys(self.realmDB.neutral.demandStats, true)
				or CheckTableKeys(self.realmDB.neutral.demandWatch, true)
			if hit then return hit end
		end
	end
	hit = CheckTableKeys(self.DisenchantMatIDs, true) or CheckTableKeys(self.VendorPrices, true)
	if hit then return hit end
	for _, sc in pairs(self.RecipeScrolls or {}) do
		if sc and sc[1] and CheckItem(sc[1], true) then return sc[1] end
	end
	for _, live in pairs(self.liveRecipes or {}) do
		if type(live) == "table" then
			if live.outputItemID and CheckItem(live.outputItemID, true) then
				return live.outputItemID
			end
			if live.reagents then
				for _, r in ipairs(live.reagents) do
					if r.itemID and CheckItem(r.itemID, true) then
						return r.itemID
					end
				end
			end
		end
	end
	for _, rec in pairs(self.RecipeData or {}) do
		if rec.output and rec.output.itemID and CheckItem(rec.output.itemID, true) then
			return rec.output.itemID
		end
		if rec.reagents then
			for _, r in ipairs(rec.reagents) do
				if r.itemID and CheckItem(r.itemID, true) then
					return r.itemID
				end
			end
		end
	end
	-- Дополнительно ищем по уже загруженной базе Auctionator (только синхронно, без серверных запросов)
	local atrDb = Auctionator and Auctionator.Database and Auctionator.Database.db
	if type(atrDb) == "table" then
		for k in pairs(atrDb) do
			local id = tonumber(k)
			if id and id > 0 and CheckItem(id, false) then
				return id
			end
		end
	end
	return subMatchID
end

local itemResolveFrame = CreateFrame("Frame")
local activeItemResolve = nil
local itemResolveToken = 0

local function FinishAsyncItemResolve(foundID)
	local st = activeItemResolve
	if not st then
		return
	end
	activeItemResolve = nil
	pcall(itemResolveFrame.UnregisterEvent, itemResolveFrame, "ITEM_DATA_LOAD_RESULT")
	if st.cb then
		st.cb(foundID)
	end
end

local function CheckResolvedName(st, id)
	local getNameByID = C_Item and C_Item.GetItemNameByID
	local itemName = getNameByID and getNameByID(id) or nil
	if type(itemName) == "string" and itemName ~= "" then
		local itemLow = ns.Utf8Lower(itemName)
		if itemName == st.raw or itemLow == st.qLow then
			return true, id
		end
		if itemLow:find(st.qLow, 1, true) and #itemName < st.subMatchLen then
			st.subMatchID = id
			st.subMatchLen = #itemName
		end
	end
	return false, nil
end

itemResolveFrame:SetScript("OnEvent", function(_, event, rawItemID, success)
	if event ~= "ITEM_DATA_LOAD_RESULT" then
		return
	end
	local st = activeItemResolve
	if not st then
		return
	end
	if issecretvalue and issecretvalue(rawItemID) then
		return
	end
	local id = tonumber(rawItemID)
	if not (id and st.pending[id]) then
		return
	end
	st.pending[id] = nil
	if success then
		local exact, hitID = CheckResolvedName(st, id)
		if exact then
			FinishAsyncItemResolve(hitID)
			return
		end
	end
	if st.doneSending and not next(st.pending) then
		FinishAsyncItemResolve(st.subMatchID)
	end
end)

-- Асинхронный поиск предмета по имени с плавным догрузом холодного кэша клиента
-- (порциями по 50 ID через RequestLoadItemDataByID, чтобы не ловить троттлинг сервера).
function ns:ResolveItemIDFromInputAsync(input, callback, precollectedUncached)
	if type(callback) ~= "function" then
		return false
	end
	local uncached = precollectedUncached
	if not uncached then
		uncached = {}
		local syncID = self:ResolveItemIDFromInput(input, uncached)
		if syncID then
			callback(syncID)
			return true
		end
	end
	local s = tostring(input or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" or #uncached == 0 or not (C_Item and C_Item.RequestLoadItemDataByID and C_Timer and C_Timer.After) then
		callback(nil)
		return false
	end

	itemResolveToken = itemResolveToken + 1
	local tok = itemResolveToken
	local st = {
		token = tok,
		raw = s,
		qLow = ns.Utf8Lower(s),
		queue = uncached,
		idx = 1,
		pending = {},
		doneSending = false,
		subMatchID = nil,
		subMatchLen = math.huge,
		cb = callback,
	}
	activeItemResolve = st
	pcall(itemResolveFrame.RegisterEvent, itemResolveFrame, "ITEM_DATA_LOAD_RESULT")

	local BATCH_SIZE = 50
	local function PumpChunk()
		if activeItemResolve ~= st or st.token ~= tok then
			return
		end
		local stopIdx = math.min(#st.queue, st.idx + BATCH_SIZE - 1)
		for i = st.idx, stopIdx do
			local id = st.queue[i]
			local exact, hitID = CheckResolvedName(st, id)
			if exact then
				FinishAsyncItemResolve(hitID)
				return
			end
			if not (C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) then
				st.pending[id] = true
				pcall(C_Item.RequestLoadItemDataByID, id)
			end
		end
		st.idx = stopIdx + 1
		if st.idx <= #st.queue then
			C_Timer.After(0.05, PumpChunk)
		else
			st.doneSending = true
			if not next(st.pending) then
				FinishAsyncItemResolve(st.subMatchID)
			else
				C_Timer.After(0.45, function()
					if activeItemResolve ~= st or st.token ~= tok then
						return
					end
					for id in pairs(st.pending) do
						local exact, hitID = CheckResolvedName(st, id)
						if exact then
							FinishAsyncItemResolve(hitID)
							return
						end
					end
					FinishAsyncItemResolve(st.subMatchID)
				end)
			end
		end
	end

	C_Timer.After(6.5, function()
		if activeItemResolve == st and st.token == tok then
			FinishAsyncItemResolve(st.subMatchID)
		end
	end)
	PumpChunk()
	return "pending"
end

function ns:AddManualSnipeTarget(itemInput, priceInput, explicitItemID, onDone)
	local function CompleteWithID(itemID)
		if not itemID or itemID <= 0 or (C_Item and C_Item.DoesItemExistByID and not C_Item.DoesItemExistByID(itemID)) then
			if self.Print then
				self:Print(L["SNIPE_ADD_NOT_FOUND"])
			end
			return false
		end
		local priceStr = tostring(priceInput or ""):gsub("^%s+", ""):gsub("%s+$", "")
		local maxPrice
		if priceStr ~= "" then
			maxPrice = ns.ParseMoneyInput(priceStr)
			if not maxPrice then
				if self.Print then
					self:Print(L["SNIPE_ADD_BAD_PRICE"])
				end
				return false
			end
		else
			local curAh = GetFactionSnipeReferencePrice(itemID)
			if curAh and curAh > 0 then
				maxPrice = math.max(1, math.floor(curAh * self:GetSnipeDiscountRatio() + 0.5))
			else
				if self.Print then
					self:Print(L["SNIPE_ADD_NEED_PRICE"])
				end
				return false
			end
		end
		if not self:AddSnipeTarget(itemID, maxPrice, nil, false, priceStr ~= "") then
			return false
		end
		local name, _, _, link, _, hex = self:GetItemDisplay(itemID)
		local label = link or ((hex or "|cffffffff") .. (name or ("#" .. itemID)) .. "|r")
		if self.Print then
			self:Print(string.format(L["SNIPE_ADD_DONE"], label, ns.FormatMoney(maxPrice)))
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
	local syncID = self:ResolveItemIDFromInput(itemInput, uncached)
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

function ns:GetRecipeSnipePreview(recipeID, discountRatio, craftPlan)
	local items = {}
	local newCount = 0
	if not recipeID then
		return items, 0, 0
	end
	local ratio = discountRatio or self:GetSnipeDiscountRatio()
	local targets = EnsureSnipeDB()
	local seenItems = {}
	local visitedRecipes = {}

	local function AddAhReagent(itemID, curPrice, customMaxP)
		if not (itemID and curPrice and curPrice > 0) or seenItems[itemID] then
			return nil
		end
		seenItems[itemID] = true
		local maxP = (customMaxP and customMaxP > 0) and customMaxP or math.max(1, math.floor(curPrice * ratio + 0.5))
		local watched = targets[itemID] ~= nil
		if not watched then
			newCount = newCount + 1
		end
		local effMax = targets[itemID] and targets[itemID].maxPrice or maxP
		items[#items + 1] = {
			itemID = itemID,
			curPrice = curPrice,
			maxPrice = effMax,
			watched = watched,
		}
		return effMax
	end

	local function AddRawReagents(parentItemID, parentMaxP)
		ExpandLearnedRawReagents(parentItemID, parentMaxP, ratio, function(rawID, rawCurP, rawMaxP)
			AddAhReagent(rawID, rawCurP, rawMaxP)
		end, visitedRecipes, 0)
	end

	local function Collect(rID)
		if not rID or visitedRecipes[rID] then
			return
		end
		visitedRecipes[rID] = true
		local _, _, _, breakdown = self:GetRecipeEconomy(rID)
		if not breakdown then
			visitedRecipes[rID] = nil
			return
		end
		local isNeutral = (self.IsNeutralAuctionOpen and self.IsNeutralAuctionOpen())
			or (self.IsNeutralMarketActive and self:IsNeutralMarketActive())
		for _, b in ipairs(breakdown) do
			if b.itemID then
				if b.source == "ah" and b.unitPrice and b.unitPrice > 0 then
					local curP = isNeutral and GetFactionSnipeReferencePrice(b.itemID) or b.unitPrice
					local effMax = (curP and curP > 0) and AddAhReagent(b.itemID, curP) or nil
					AddRawReagents(b.itemID, effMax)
				elseif b.source == "craft" and b.subRecipeID then
					local ahP = GetFactionSnipeReferencePrice(b.itemID)
					if ahP and ahP > 0 then
						AddAhReagent(b.itemID, ahP)
					end
					if not (craftPlan and craftPlan[b.itemID] == false and ahP and ahP > 0) then
						Collect(b.subRecipeID)
					else
						AddRawReagents(b.itemID, math.max(1, math.floor(ahP * ratio + 0.5)))
					end
				elseif b.source ~= "vendor" then
					local liveP = GetFactionSnipeReferencePrice(b.itemID)
					local effMax = (liveP and liveP > 0) and AddAhReagent(b.itemID, liveP) or nil
					AddRawReagents(b.itemID, effMax)
				end
			end
		end
		visitedRecipes[rID] = nil
	end

	Collect(recipeID)
	return items, newCount, #items
end

function ns:AddRecipeReagentsToSnipe(recipeID, discountRatio, craftPlan)
	local items = self:GetRecipeSnipePreview(recipeID, discountRatio, craftPlan)
	local added = 0
	for _, entry in ipairs(items) do
		if not entry.watched then
			if self:AddSnipeTarget(entry.itemID, entry.maxPrice, recipeID, true) then
				added = added + 1
			end
		end
	end
	if added > 0 then
		self:RefreshSnipeUI()
		if not activeSnipeBatch then
			ScheduleNextSnipeAutoScan()
		end
	end
	return added, #items
end

function ns:ImportShoppingToSnipe(discountRatio)
	local ratio = discountRatio or self:GetSnipeDiscountRatio()
	local shopping = self.GetShoppingList and self:GetShoppingList() or {}
	local targets = EnsureSnipeDB()
	local isNeutral = (self.IsNeutralAuctionOpen and self.IsNeutralAuctionOpen())
		or (self.IsNeutralMarketActive and self:IsNeutralMarketActive())
	local neutralMarket = self.IsNeutralMarketActive and self:IsNeutralMarketActive()
	local added = 0
	for _, item in ipairs(shopping) do
		local buyQty = (item.toBuy ~= nil) and item.toBuy or item.missing
		if item.itemID and item.source ~= "vendor" and (buyQty or 0) > 0 then
			local unitP = (not isNeutral and item.unitPrice and item.unitPrice > 0 and item.unitPrice)
				or GetFactionSnipeReferencePrice(item.itemID)
				or nil
			local parentMax = targets[item.itemID] and targets[item.itemID].maxPrice or nil
			if not parentMax and unitP and unitP > 0 then
				parentMax = math.max(1, math.floor(unitP * ratio + 0.5))
			end
			if not parentMax and not neutralMarket and self.FindBestLearnedProducer and self.GetRecipeEconomy then
				local prodID, rec = self:FindBestLearnedProducer(item.itemID, {})
				if prodID and rec then
					local craftCost = self:GetRecipeEconomy(prodID)
					if craftCost and craftCost > 0 then
						local numMade = math.max(1, rec.numMade or 1)
						parentMax = math.max(1, math.floor((craftCost / numMade) * ratio + 0.5))
					end
				end
			end
			if parentMax and parentMax > 0 and not targets[item.itemID] then
				if self:AddSnipeTarget(item.itemID, parentMax, nil, true) then
					added = added + 1
				end
			end
			ExpandLearnedRawReagents(item.itemID, parentMax, ratio, function(rawID, _, rawMaxP, prodID)
				if not targets[rawID] and self:AddSnipeTarget(rawID, rawMaxP, prodID, true) then
					added = added + 1
				end
			end, {}, 0)
		end
	end
	-- Также добавляем полуфабрикаты из подкрафтов очереди (например, Масло черноротика при включённом авто-подкрафте)
	if self.GetQueue and self.GetRecipeRecord then
		for _, cmd in ipairs(self:GetQueue()) do
			if cmd.isSubcraft and cmd.recipeID and (cmd.count or 0) > 0 then
				local rec = self:GetRecipeRecord(cmd.recipeID)
				local outID = rec and rec.outputItemID
				if outID and outID > 0 and not targets[outID] and not (self.IsVendorItem and self:IsVendorItem(outID)) then
					local mktP = GetFactionSnipeReferencePrice(outID)
					local craftUnit = nil
					if not neutralMarket and self.GetRecipeEconomy then
						local craftCost = self:GetRecipeEconomy(cmd.recipeID)
						if craftCost and craftCost > 0 then
							craftUnit = craftCost / math.max(1, rec.numMade or 1)
						end
					end
					local baseP = mktP
					if craftUnit and craftUnit > 0 and (not baseP or craftUnit < baseP) then
						baseP = craftUnit
					end
					if baseP and baseP > 0 then
						local maxP = math.max(1, math.floor(baseP * ratio + 0.5))
						if self:AddSnipeTarget(outID, maxP, cmd.recipeID, true) then
							added = added + 1
						end
					end
				end
			end
		end
	end
	if added > 0 then
		self:RefreshSnipeUI()
		if not activeSnipeBatch then
			ScheduleNextSnipeAutoScan()
		end
	end
	return added
end

function ns:SetSnipeTargetPrice(itemID, maxPrice, isManual)
	local targets = EnsureSnipeDB()
	local t = targets[itemID]
	if not t or not maxPrice or maxPrice <= 0 then
		return false
	end
	t.maxPrice = math.max(1, math.floor(maxPrice + 0.5))
	t.manual = (isManual ~= false)
	t.ts = time and time() or 0
	t.lowStreak = 0
	self:EvaluateSnipeItem(itemID, true)
	self:RefreshSnipeUI()
	return true
end

function ns:ResetSnipeTargetPin(itemID)
	local targets = EnsureSnipeDB()
	local t = targets[itemID]
	if not t then
		return false
	end
	local now = time and time() or 0
	t.manual = false
	t.lowStreak = 0
	local cur = GetFactionSnipeReferencePrice(itemID)
	if cur and cur > 0 then
		t.emaPrice = cur
		t.lastEmaAt = now
		t.maxPrice = math.max(1, math.floor(cur * self:GetSnipeDiscountRatio() + 0.5))
		t.ts = now
	end
	self:EvaluateSnipeItem(itemID, true)
	self:RefreshSnipeUI()
	return true
end

function ns:RepriceSnipeTargets(ratio)
	local r = ratio or self:GetSnipeDiscountRatio()
	local discPct = math.max(1, math.floor((1 - r) * 100 + 0.5))
	local targets = EnsureSnipeDB()
	local now = time and time() or 0
	local updated = 0
	for itemID, t in pairs(targets) do
		if not t.manual then
			local cur = GetFactionSnipeReferencePrice(itemID)
			if cur and cur > 0 then
				t.maxPrice = math.max(1, math.floor(cur * r + 0.5))
				t.ts = now
				t.emaPrice = cur
				t.lastEmaAt = now
				t.lowStreak = 0
				self:EvaluateSnipeItem(itemID, true)
				updated = updated + 1
			end
		end
	end
	self:RefreshSnipeUI()
	self:Print(string.format(L["SNIPE_REPRICED_MSG"], updated, discPct))
	return updated
end

function ns:RemoveSnipeTarget(itemID)
	local targets = EnsureSnipeDB()
	targets[itemID] = nil
	if self.snipeHits then
		self.snipeHits[itemID] = nil
	end
	lastChatHitAt[itemID] = nil
	self:RefreshSnipeUI()
end

function ns:ClearSnipeTargets()
	if self.realmDB then
		self.realmDB.snipeTargets = {}
	end
	self.snipeHits = {}
	wipe(lastChatHitAt)
	self:RefreshSnipeUI()
end

function ns.FormatSnipeHitQty(hit)
	if not hit or not hit.qty then
		return L["SNIPE_LOT_ANY"]
	end
	if hit.totalCheapQty and hit.totalCheapQty > hit.qty then
		return string.format(L["SNIPE_QTY_RANGE"], hit.qty, hit.totalCheapQty)
	end
	return "x" .. hit.qty
end

-- Сверяем актуальный снимок ahStock для itemID со снайп-целью
function ns:EvaluateSnipeItem(itemID, silent)
	self.snipeHits = self.snipeHits or {}
	if not (self.IsModuleEnabled and self:IsModuleEnabled("profit")) then
		self.snipeHits[itemID] = nil
		return nil
	end
	local targets = EnsureSnipeDB()
	local target = targets[itemID]
	if not target or target.enabled == false then
		self.snipeHits[itemID] = nil
		return nil
	end
	local mdb = self.GetMarketDB and self:GetMarketDB() or self.realmDB
	local stock = mdb and mdb.ahStock and mdb.ahStock[itemID]
	local now = time and time() or 0
	if not stock or (stock.ts and stock.ts > 0 and now > 0 and (now - stock.ts) > MAX_SNIPE_STOCK_AGE) then
		self.snipeHits[itemID] = nil
		return nil
	end
	if stock.price and stock.price > 0 and (not stock.ts or stock.ts <= 0 or now <= 0 or (now - stock.ts) <= 60) then
		UpdateSnipeMarketEMA(target, stock.price, now, stock.ts)
	end

	local bestQty = nil
	local cheapQty = nil
	local bestPrice = nil
	if stock.isAggregate then
		if stock.price and stock.price > 0 and stock.price <= target.maxPrice then
			bestPrice = stock.price
			bestQty = nil -- сводка BrowseResults / ProcessScan не даёт точное кол-во на минимальной цене
			cheapQty = nil
		end
	else
		local tiers = (stock.tiers and #stock.tiers > 0 and stock.tiers)
			or (stock.price and { { stock.price, stock.total or stock.qty or 0 } })
		if tiers then
			local sumQty = 0
			for _, tier in ipairs(tiers) do
				local p, q = tier[1] or 0, tier[2] or 0
				if p > 0 and q > 0 and p <= target.maxPrice then
					sumQty = sumQty + q
					if not bestPrice or p < bestPrice then
						bestPrice = p
						bestQty = q
					elseif p == bestPrice then
						bestQty = (bestQty or 0) + q
					end
				end
			end
			if sumQty > 0 then
				cheapQty = sumQty
			end
		end
	end

	if bestPrice then
		local prev = self.snipeHits[itemID]
		local queueBlocked = self:IsSnipeQueueCapEnabled() and ((self:GetSnipeQueueRemaining(itemID) or 0) <= 0)
		local isPriceAlert = (not prev) or (prev.silentOnly == true) or (bestPrice < prev.bestPrice)
		local alerted = (not silent) and (not queueBlocked) and isPriceAlert and IsAuctionHouseOpen()
		local discountPct = (target.maxPrice > 0)
			and math.max(0, math.floor((target.maxPrice - bestPrice) / target.maxPrice * 100 + 0.5))
			or 0
		local hit = {
			itemID = itemID,
			bestPrice = bestPrice,
			qty = bestQty,
			totalCheapQty = cheapQty,
			maxPrice = target.maxPrice,
			discountPct = discountPct,
			ts = stock.ts or now,
			silentOnly = (not alerted) and ((not prev) or prev.silentOnly == true),
		}
		self.snipeHits[itemID] = hit
		if alerted then
			local tNow = GetTime and GetTime() or 0
			if PlaySound and (tNow - lastSoundAt) > 5 then
				lastSoundAt = tNow
				pcall(PlaySound, 8959)
			end
			if (tNow - (lastChatHitAt[itemID] or 0)) > 5 then
				lastChatHitAt[itemID] = tNow
				local name, _, _, link, _, hex = self:GetItemDisplay(itemID)
				local label = link or ((hex or "|cffffffff") .. name .. "|r")
				self:Print(string.format(
					L["SNIPE_HIT_CHAT"],
					label,
					ns.FormatSnipeHitQty(hit),
					ns.FormatMoney(bestPrice),
					ns.FormatMoney(target.maxPrice),
					discountPct
				))
			end
		end
		return hit
	end

	self.snipeHits[itemID] = nil
	return nil
end

function ns:EvaluateAllSnipes(silent)
	self.snipeHits = {}
	for itemID in pairs(EnsureSnipeDB()) do
		self:EvaluateSnipeItem(itemID, silent ~= false)
	end
	if self.RefreshSnipeUI then
		self:RefreshSnipeUI()
	end
end

function ns:GetSnipeHitList()
	local capByQueue = self:IsSnipeQueueCapEnabled()
	local res = {}
	for _, hit in pairs(self.snipeHits or {}) do
		if (not capByQueue) or ((self:GetSnipeQueueRemaining(hit.itemID) or 0) > 0) then
			res[#res + 1] = hit
		end
	end
	table.sort(res, function(a, b)
		if (a.discountPct or 0) ~= (b.discountPct or 0) then
			return (a.discountPct or 0) > (b.discountPct or 0)
		end
		return (a.itemID or 0) < (b.itemID or 0)
	end)
	return res
end

local function SafeAuctionatorMaxPrice(target)
	if not target or target <= 0 then
		return nil
	end
	-- Auctionator раскладывает maxPrice на золото/серебро/медь через /100 и /10000 во float;
	-- проверяем итоговую восстановленную цену против target (обычно до +1..+2c)
	local q = target
	for _ = 1, 10 do
		local g = math.floor(q / 10000)
		local s = math.floor(((q / 10000) - g) * 100)
		local c = math.floor(((q / 100) - math.floor(q / 100)) * 100)
		local remGold = math.floor(((q / 10000) - g) * 10000)
		local rebuilt = g * 10000 + s * 100 + c
		if math.floor((q / 100) * 100) < target
			or math.floor((q / 10000) * 10000) < target
			or (g * 10000 + remGold) < target
			or rebuilt < target
		then
			q = q + 1
		else
			return q
		end
	end
	return q
end

local function CleanupLegacySnipeShoppingList()
	if legacySnipeListCleaned then
		return
	end
	local api = Auctionator and Auctionator.API and Auctionator.API.v1
	if not (api and api.GetShoppingListItems and api.DeleteShoppingList) then
		return
	end
	legacySnipeListCleaned = true
	for _, listName in ipairs({ "TradeFlow: Снайпер", "TradeFlow: Sniper" }) do
		local ok, existing = pcall(api.GetShoppingListItems, ADDON_NAME, listName)
		if ok and existing then
			pcall(api.DeleteShoppingList, ADDON_NAME, listName)
		end
	end
end

local function RunAuctionatorSnipeSearch(items, skipPriceFilter)
	local api = Auctionator and Auctionator.API and Auctionator.API.v1
	if not (api and (api.MultiSearchAdvanced or api.MultiSearchExact)) then
		ns:Print(L["ATR_NOT_FOUND"])
		return
	end
	ns:WithLoadedItems(items, function()
		if not IsAuctionHouseOpen() then
			return
		end
		local advanced, names = {}, {}
		for _, t in ipairs(items) do
			local name, _, _, _, loaded = ns:GetItemDisplay(t.itemID)
			if loaded and name then
				names[#names + 1] = name
				local q = {
					searchString = name,
					isExact = true,
				}
				-- При общем скане передаём SafeAuctionatorMaxPrice; для уже найденных хитов открываем стакан целиком
				if not skipPriceFilter and t.maxPrice and t.maxPrice > 0 then
					q.maxPrice = SafeAuctionatorMaxPrice(t.maxPrice)
				end
				advanced[#advanced + 1] = q
			end
		end
		local searched = false
		if api.MultiSearchAdvanced and #advanced > 0 then
			local ok = pcall(api.MultiSearchAdvanced, ADDON_NAME, advanced)
			searched = ok
		end
		if not searched and api.MultiSearchExact and #names > 0 then
			pcall(api.MultiSearchExact, ADDON_NAME, names)
		end
	end)
end

local function CancelSnipeBatch(silent)
	if not activeSnipeBatch then
		return
	end
	if activeSnipeBatch.warmupJob and activeSnipeBatch.warmupJob.Cancel then
		activeSnipeBatch.warmupJob:Cancel()
		activeSnipeBatch.warmupJob = nil
	end
	activeSnipeBatch = nil
	if not silent then
		ns:RefreshSnipeUI()
		ScheduleNextSnipeAutoScan()
	end
end

function ns:CancelActiveSnipeScan()
	CancelSnipeBatch(true)
end

local SendNextSnipeBatchChunk
local RequestTopSnipeHitDetails

SendNextSnipeBatchChunk = function()
	local batch = activeSnipeBatch
	if not batch then
		return
	end
	if not IsAuctionHouseOpen() then
		CancelSnipeBatch(true)
		return
	end
	local chunk = batch.chunks[batch.index]
	if not chunk or #chunk == 0 then
		CancelSnipeBatch(false)
		return
	end
	if batch.warmupJob then
		return
	end
	if ns.IsItemInfoCached and ns.WarmItemDataBatch and batch.warmedIdx ~= batch.index then
		local tok = batch.token
		local targetIdx = batch.index
		local job = ns:WarmItemDataBatch(chunk, nil, function()
			if activeSnipeBatch == batch and batch.token == tok and batch.index == targetIdx then
				batch.warmupJob = nil
				batch.warmedIdx = targetIdx
				SendNextSnipeBatchChunk()
			end
		end)
		if job and activeSnipeBatch == batch and batch.index == targetIdx then
			batch.warmupJob = job
		end
		return
	end
	if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
		batch.throttleRetries = (batch.throttleRetries or 0) + 1
		if batch.throttleRetries > 12 then
			CancelSnipeBatch(false)
			return
		end
		batch.waitingThrottle = true
		if C_Timer and C_Timer.After then
			local tok = batch.token
			local idx = batch.index
			C_Timer.After(0.35, function()
				if activeSnipeBatch and activeSnipeBatch.token == tok and activeSnipeBatch.index == idx and activeSnipeBatch.waitingThrottle then
					SendNextSnipeBatchChunk()
				end
			end)
		end
		return
	end
	batch.throttleRetries = 0

	local keys = {}
	local chunkSet = {}
	for _, itemID in ipairs(chunk) do
		if not (C_Item and C_Item.IsItemDataCachedByID) or (ns.IsItemInfoCached and ns:IsItemInfoCached(itemID)) then
			chunkSet[itemID] = true
			if C_AuctionHouse.MakeItemKey then
				keys[#keys + 1] = C_AuctionHouse.MakeItemKey(itemID)
			else
				keys[#keys + 1] = { itemID = itemID }
			end
		end
	end
	if #keys == 0 then
		batch.index = batch.index + 1
		if batch.index <= #batch.chunks then
			SendNextSnipeBatchChunk()
		else
			CancelSnipeBatch(false)
		end
		return
	end
	batch.chunkSet = chunkSet
	batch.seen = {}
	batch.waitingThrottle = false
	batch.waitingResults = true
	batch.gotInitialUpdate = false
	batch.pendingMore = false

	local ok = pcall(C_AuctionHouse.SearchForItemKeys, keys, {})
	if not ok then
		local fallbackItems = batch.items
		CancelSnipeBatch(true)
		ns:RefreshSnipeBar()
		RunAuctionatorSnipeSearch(fallbackItems, false)
		return
	end

	if C_Timer and C_Timer.After then
		local tok = batch.token
		local idx = batch.index
		C_Timer.After(SNIPE_BATCH_TIMEOUT, function()
			if activeSnipeBatch and activeSnipeBatch.token == tok and activeSnipeBatch.index == idx then
				CancelSnipeBatch(false)
			end
		end)
	end
end

local function HandleSnipeBatchResults(results, isAdded)
	local batch = activeSnipeBatch
	if not (batch and batch.waitingResults and batch.chunkSet) then
		return
	end
	if isAdded and not batch.gotInitialUpdate then
		lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
		return
	end
	local chunkSet = batch.chunkSet
	if type(results) == "table" then
		-- Если пришёл непустой ответ, в котором нет ни одного itemID из нашего чанка —
		-- это чужой browse-запрос, игнорируем его чтобы не сбросить свои хиты.
		if #results > 0 then
			local matchedAny = false
			for _, r in ipairs(results) do
				local id = r and r.itemKey and r.itemKey.itemID
				if id and chunkSet[id] then
					matchedAny = true
					break
				end
			end
			if not matchedAny then
				lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
				return
			end
		end
		if not isAdded then
			batch.gotInitialUpdate = true
		end
		for _, r in ipairs(results) do
			local id = r and r.itemKey and r.itemKey.itemID
			if id and chunkSet[id] and (r.minPrice or 0) > 0 and (r.totalQuantity or 0) > 0 then
				batch.seen[id] = true
			end
		end
	elseif not isAdded then
		batch.gotInitialUpdate = true
	end

	local hasFull = (not (C_AuctionHouse and C_AuctionHouse.HasFullBrowseResults)) or C_AuctionHouse.HasFullBrowseResults()
	if not hasFull then
		if C_AuctionHouse and C_AuctionHouse.RequestMoreBrowseResults then
			if (not C_AuctionHouse.IsThrottledMessageSystemReady) or C_AuctionHouse.IsThrottledMessageSystemReady() then
				batch.pendingMore = false
				pcall(C_AuctionHouse.RequestMoreBrowseResults)
			else
				batch.pendingMore = true
			end
		end
		return
	end

	-- Чанк полностью получен: убираем устаревшие хиты по позициям, которых на AH больше нет (0 лотов)
	local mdb = ns.GetMarketDB and ns:GetMarketDB() or ns.realmDB
	for itemID in pairs(chunkSet) do
		if not batch.seen[itemID] then
			if mdb and mdb.ahStock then
				mdb.ahStock[itemID] = nil
			end
			ns:EvaluateSnipeItem(itemID, true)
		end
	end

	batch.waitingResults = false
	batch.index = batch.index + 1
	if batch.index <= #batch.chunks then
		SendNextSnipeBatchChunk()
	else
		activeSnipeBatch = nil
		if RequestTopSnipeHitDetails then
			RequestTopSnipeHitDetails()
		end
		ns:RefreshSnipeUI()
		ScheduleNextSnipeAutoScan()
	end
end

local function StartSnipeBatchScan(items)
	if activeSnipeBatch then
		return
	end
	local chunks = {}
	local cur = {}
	for _, t in ipairs(items) do
		if t and t.itemID and t.itemID > 0 then
			cur[#cur + 1] = t.itemID
			if #cur >= SNIPE_BATCH_CHUNK_SIZE then
				chunks[#chunks + 1] = cur
				cur = {}
			end
		end
	end
	if #cur > 0 then
		chunks[#chunks + 1] = cur
	end
	if #chunks == 0 then
		return
	end
	snipeBatchToken = snipeBatchToken + 1
	activeSnipeBatch = {
		token = snipeBatchToken,
		chunks = chunks,
		index = 1,
		items = items,
		chunkSet = nil,
		seen = nil,
		waitingThrottle = false,
		waitingResults = false,
		pendingMore = false,
	}
	ns:RefreshSnipeBar()
	SendNextSnipeBatchChunk()
end

function ns:SearchSnipeTargetsOnAH(targetOrFilter, ignorePrice)
	if not IsAuctionHouseOpen() then
		self:Print(L["AH_NOT_OPEN"])
		return
	end
	if self.LogTrace then
		self:LogTrace("SnipeSearchAH", tostring(targetOrFilter or "all"))
	end

	local targets = EnsureSnipeDB()
	local items = {}
	local skipPriceFilter = (ignorePrice == true) or (targetOrFilter == "hits")
	if targetOrFilter == "hits" then
		for _, h in ipairs(self:GetSnipeHitList()) do
			if targets[h.itemID] then
				items[#items + 1] = targets[h.itemID]
			end
		end
	elseif type(targetOrFilter) == "number" then
		if targets[targetOrFilter] then
			items[1] = targets[targetOrFilter]
		end
	else
		items = self:GetActiveSnipeTargetList()
	end
	if #items == 0 then
		return
	end

	-- Общий скан снайпера: нативный батч-запрос C_AuctionHouse.SearchForItemKeys (до 100 позиций за 1 запрос)
	if targetOrFilter == nil and C_AuctionHouse and C_AuctionHouse.SearchForItemKeys then
		StartSnipeBatchScan(items)
		return
	end

	CancelSnipeBatch(true)
	lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
	self:RefreshSnipeBar()
	RunAuctionatorSnipeSearch(items, skipPriceFilter)
end

local function HookAuctionFrameShow(ah)
	if ah and not hookedAuctionFrames[ah] and ah.HookScript then
		hookedAuctionFrames[ah] = true
		ah:HookScript("OnShow", function()
			if ns.RefreshSnipeBar then
				ns:RefreshSnipeBar()
			end
		end)
		ah:HookScript("OnHide", function()
			if snipeBar then
				snipeBar:Hide()
			end
		end)
	end
end

local function ClearStaleSnipeHit(itemID, newMinPrice)
	if itemID and ns.snipeHits then
		ns.snipeHits[itemID] = nil
	end
	local mdb = ns.GetMarketDB and ns:GetMarketDB() or ns.realmDB
	if itemID and mdb and mdb.ahStock and mdb.ahStock[itemID] then
		if newMinPrice and newMinPrice > 0 then
			local s = mdb.ahStock[itemID]
			s.price = newMinPrice
			s.tiers = nil
			s.qty = nil
			s.isAggregate = true
			s.ts = (time and time()) or s.ts
		else
			mdb.ahStock[itemID] = nil
		end
	end
end

local buyApiDepth = 0
local buyApiBlocked = false

local function CancelPendingCommodity(reasonText, dropItemID, newMinPrice)
	if C_AuctionHouse and C_AuctionHouse.CancelCommoditiesPurchase then
		pcall(C_AuctionHouse.CancelCommoditiesPurchase)
	end
	buyApiDepth = 0
	pendingBuy = nil
	if dropItemID then
		ClearStaleSnipeHit(dropItemID, newMinPrice)
	end
	if reasonText and ns.Print then
		ns:Print(reasonText)
	end
	ns:RefreshSnipeUI()
end

local function IsCommodityItem(itemID)
	if C_AuctionHouse and C_AuctionHouse.GetNumCommoditySearchResults then
		local ok, n = pcall(C_AuctionHouse.GetNumCommoditySearchResults, itemID)
		if ok and type(n) == "number" and n > 0 then
			return true
		end
	end
	if C_AuctionHouse and C_AuctionHouse.GetItemCommodityStatus and Enum and Enum.ItemCommodityStatus then
		local ok, st = pcall(C_AuctionHouse.GetItemCommodityStatus, itemID)
		if ok and st ~= nil then
			if st == Enum.ItemCommodityStatus.Commodity then
				return true
			elseif st == Enum.ItemCommodityStatus.NonCommodity then
				return false
			end
		end
	end
	if C_Item and C_Item.GetItemInfoInstant then
		local _, _, _, _, _, classID = C_Item.GetItemInfoInstant(itemID)
		if classID == 0 or classID == 3 or classID == 7 then
			return true
		elseif classID == 2 or classID == 4 or classID == 9 then
			return false
		end
	end
	return true
end

RequestTopSnipeHitDetails = function()
	if activeSnipeBatch or pendingBuy or (ns.IsAhScanActive and ns:IsAhScanActive()) or not IsAuctionHouseOpen() then
		return
	end
	if not (C_AuctionHouse and C_AuctionHouse.SendSearchQuery) then
		return
	end
	local hits = ns:GetSnipeHitList()
	local first = hits and hits[1]
	if not (first and first.itemID) then
		return
	end
	local itemID = first.itemID
	if not IsCommodityItem(itemID) then
		return
	end
	local mdb = ns.GetMarketDB and ns:GetMarketDB() or ns.realmDB
	local stock = mdb and mdb.ahStock and mdb.ahStock[itemID]
	if stock and not stock.isAggregate and stock.tiers and #stock.tiers > 0 then
		return
	end
	local now = GetTime and GetTime() or 0
	if (now - (lastDetailQueryAt[itemID] or 0)) < 2.0 then
		return
	end
	detailQueryToken = detailQueryToken + 1
	local dTok = detailQueryToken
	if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
		pendingSnipeDetailQueued = itemID
		if C_Timer and C_Timer.After then
			C_Timer.After(3.0, function()
				if detailQueryToken == dTok and pendingSnipeDetailQueued == itemID then
					pendingSnipeDetailQueued = nil
					ns:RefreshSnipeBar()
				end
			end)
		end
		return
	end
	pendingSnipeDetailQueued = nil
	pendingSnipeDetailItemID = itemID
	lastDetailQueryAt[itemID] = now
	local key = C_AuctionHouse.MakeItemKey and C_AuctionHouse.MakeItemKey(itemID) or { itemID = itemID }
	local ok = pcall(C_AuctionHouse.SendSearchQuery, key, {}, false)
	if not ok then
		pendingSnipeDetailItemID = nil
	elseif C_Timer and C_Timer.After then
		C_Timer.After(3.0, function()
			if detailQueryToken == dTok and pendingSnipeDetailItemID == itemID then
				pendingSnipeDetailItemID = nil
				ns:RefreshSnipeBar()
			end
		end)
	end
end

local function ComputeCommodityBuyQty(itemID, maxPrice, hit)
	local money = (GetMoney and GetMoney()) or 0
	local budget, qtyCap, maxSpend, minReserve = ComputeAvailableSnipeBudget(money)
	if ns:IsSnipeQueueCapEnabled() then
		local qRem = ns:GetSnipeQueueRemaining(itemID) or 0
		if qRem <= 0 then
			return 0, "queue_done", nil
		end
		qtyCap = (qtyCap > 0) and math.min(qtyCap, qRem) or qRem
	end
	if C_AuctionHouse and C_AuctionHouse.GetNumCommoditySearchResults and C_AuctionHouse.GetCommoditySearchResultInfo then
		local ok, n = pcall(C_AuctionHouse.GetNumCommoditySearchResults, itemID)
		if ok and type(n) == "number" and n > 0 then
			local buyQty, spent, liveMin = 0, 0, nil
			local blockedKind = nil
			for i = 1, math.min(n, 200) do
				local info = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
				local p = info and info.unitPrice
				local q = info and info.quantity
				if p and p > 0 and q and q > 0 then
					if not liveMin or p < liveMin then
						liveMin = p
					end
					if p <= maxPrice then
						local remQty = (qtyCap > 0) and (qtyCap - buyQty) or q
						if remQty <= 0 then
							break
						end
						local canAfford = math.floor((budget - spent) / p)
						if canAfford > 0 then
							local take = math.min(q, canAfford, remQty)
							buyQty = buyQty + take
							spent = spent + take * p
							if take < q or (qtyCap > 0 and buyQty >= qtyCap) then
								break
							end
						elseif buyQty == 0 then
							blockedKind = ClassifyBudgetBlock(money, p, maxSpend, minReserve)
							break
						else
							break
						end
					end
				end
			end
			if buyQty > 0 then
				return buyQty, nil, liveMin
			end
			return 0, blockedKind or "gone", liveMin
		end
	end

	local stock = ns.GetAuctionTiers and ns:GetAuctionTiers(itemID)
	if stock and not stock.isAggregate and stock.tiers and #stock.tiers > 0 then
		local buyQty, spent = 0, 0
		for _, t in ipairs(stock.tiers) do
			if t.price <= maxPrice and (t.qty or 0) > 0 then
				local remQty = (qtyCap > 0) and (qtyCap - buyQty) or t.qty
				if remQty <= 0 then
					break
				end
				local canAfford = math.floor((budget - spent) / t.price)
				if canAfford > 0 then
					local take = math.min(t.qty, canAfford, remQty)
					buyQty = buyQty + take
					spent = spent + take * t.price
					if take < t.qty or (qtyCap > 0 and buyQty >= qtyCap) then
						break
					end
				elseif buyQty == 0 then
					return 0, ClassifyBudgetBlock(money, t.price, maxSpend, minReserve), t.price
				else
					break
				end
			end
		end
		if buyQty > 0 then
			return buyQty, nil, stock.tiers[1] and stock.tiers[1].price
		end
		return 0, "gone", stock.tiers[1] and stock.tiers[1].price
	end

	if hit and hit.bestPrice and hit.bestPrice <= maxPrice then
		if budget < hit.bestPrice then
			return 0, ClassifyBudgetBlock(money, hit.bestPrice, maxSpend, minReserve), hit.bestPrice
		end
		local desired = (hit.totalCheapQty and hit.totalCheapQty > 0) and hit.totalCheapQty or (hit.qty or 1)
		local qty = math.min(desired, math.floor(budget / math.max(1, hit.bestPrice)))
		if qtyCap > 0 then
			qty = math.min(qty, qtyCap)
		end
		if qty > 0 then
			return qty, nil, hit.bestPrice
		end
	end
	return 0, "gone", nil
end

function ns:BuyFirstSnipeHit()
	if not IsAuctionHouseOpen() then
		return
	end
	if pendingBuy and pendingBuy.state == "confirm" then
		local money = (GetMoney and GetMoney()) or 0
		local okSpend, errMsg = ValidateBuyoutSpend(pendingBuy.totalPrice or 0, money)
		if not okSpend then
			CancelPendingCommodity(errMsg, nil)
			return
		end
		if (pendingBuy.unitPrice or 0) > pendingBuy.maxPrice then
			CancelPendingCommodity(string.format(L["SNIPE_BUY_GONE_PRICE"], pendingBuy.label, ns.FormatMoney(pendingBuy.unitPrice), ns.FormatMoney(pendingBuy.maxPrice)), pendingBuy.itemID, pendingBuy.unitPrice)
			return
		end
		if C_AuctionHouse and C_AuctionHouse.ConfirmCommoditiesPurchase then
			if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
				self:Print(L["SNIPE_BUY_WAIT"])
				return
			end
			buyTokenCounter = buyTokenCounter + 1
			local confirmTok = buyTokenCounter
			pendingBuy.token = confirmTok
			pendingBuy.state = "buying"
			if C_Timer and C_Timer.After then
				C_Timer.After(6.0, function()
					if pendingBuy and pendingBuy.token == confirmTok and pendingBuy.state == "buying" then
						CancelPendingCommodity(string.format(L["SNIPE_BUY_TIMEOUT"], pendingBuy.label), nil)
					end
				end)
			end
			buyApiBlocked = false
			buyApiDepth = buyApiDepth + 1
			C_AuctionHouse.ConfirmCommoditiesPurchase(pendingBuy.itemID, pendingBuy.qty)
			buyApiDepth = math.max(0, buyApiDepth - 1)
			if buyApiBlocked then
				CancelPendingCommodity(string.format(L["SNIPE_BUY_FAILED"], pendingBuy.label), pendingBuy.itemID, nil)
			elseif pendingBuy and pendingBuy.token == confirmTok and pendingBuy.state == "buying" then
				self:RefreshSnipeBar()
			end
		end
		return
	end
	if pendingBuy and (pendingBuy.state == "awaiting" or pendingBuy.state == "buying") then
		return
	end

	local hits = self:GetSnipeHitList()
	local first = hits[1]
	if not first then
		return
	end
	local itemID = first.itemID
	local maxPrice = first.maxPrice or 0
	if maxPrice <= 0 then
		return
	end
	local name, _, _, link, _, hex = self:GetItemDisplay(itemID)
	local label = link or ((hex or "|cffffffff") .. (name or ("#" .. itemID)) .. "|r")

	if IsCommodityItem(itemID) and C_AuctionHouse and C_AuctionHouse.StartCommoditiesPurchase then
		if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
			self:Print(L["SNIPE_BUY_WAIT"])
			return
		end
		local qty, errKind, liveMin = ComputeCommodityBuyQty(itemID, maxPrice, first)
		if qty <= 0 then
			local maxSpend, _, minReserve = self:GetSnipeBuyLimits()
			if errKind == "nomoney" then
				self:Print(L["SNIPE_BUY_NOMONEY"])
			elseif errKind == "reserve" then
				self:Print(string.format(L["SNIPE_BUY_RESERVE_CAP"], ns.FormatMoney(minReserve)))
			elseif errKind == "budget" then
				self:Print(string.format(L["SNIPE_BUY_BUDGET_CAP"], ns.FormatMoney(liveMin or maxPrice), ns.FormatMoney(maxSpend)))
			elseif errKind == "queue_done" then
				self:Print(L["SNIPE_BUY_QUEUE_DONE"])
				self:RefreshSnipeUI()
			else
				CancelPendingCommodity(string.format(L["SNIPE_BUY_GONE"], label), itemID, liveMin)
			end
			return
		end
		buyTokenCounter = buyTokenCounter + 1
		local tok = buyTokenCounter
		pendingBuy = {
			itemID = itemID,
			qty = qty,
			maxPrice = maxPrice,
			state = "awaiting",
			token = tok,
			label = label,
		}
		if C_Timer and C_Timer.After then
			C_Timer.After(4.0, function()
				if pendingBuy and pendingBuy.token == tok and pendingBuy.state == "awaiting" then
					CancelPendingCommodity(string.format(L["SNIPE_BUY_TIMEOUT"], label), nil)
				end
			end)
		end
		-- Важно: вызываем StartCommoditiesPurchase напрямую (без pcall) ДО Disable/RefreshSnipeBar,
		-- чтобы не сбивать активный hardware event клика в WoW 1.60.1 / 12.0.
		buyApiBlocked = false
		buyApiDepth = buyApiDepth + 1
		C_AuctionHouse.StartCommoditiesPurchase(itemID, qty)
		buyApiDepth = math.max(0, buyApiDepth - 1)
		if buyApiBlocked then
			CancelPendingCommodity(string.format(L["SNIPE_BUY_FAILED"], label), nil)
			return
		end
		if pendingBuy and pendingBuy.token == tok and pendingBuy.state == "awaiting" then
			self:RefreshSnipeBar()
		end
	elseif C_AuctionHouse and C_AuctionHouse.MakeItemKey and C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetItemSearchResultInfo and C_AuctionHouse.PlaceBid then
		if self:IsSnipeQueueCapEnabled() and (self:GetSnipeQueueRemaining(itemID) or 0) <= 0 then
			self:Print(L["SNIPE_BUY_QUEUE_DONE"])
			self:RefreshSnipeUI()
			return
		end
		local key = C_AuctionHouse.MakeItemKey(itemID)
		local n = C_AuctionHouse.GetNumItemSearchResults(key) or 0
		if n == 0 then
			self:SearchSnipeTargetsOnAH(itemID, true)
			self:Print(string.format(L["SNIPE_BUY_LOADING"], label))
			return
		end
		local bestAuction = nil
		for i = 1, n do
			local info = C_AuctionHouse.GetItemSearchResultInfo(key, i)
			if info and info.auctionID and info.buyoutAmount and info.buyoutAmount > 0 then
				if not bestAuction or info.buyoutAmount < bestAuction.buyoutAmount then
					bestAuction = info
				end
			end
		end
		if not bestAuction or bestAuction.buyoutAmount > maxPrice then
			CancelPendingCommodity(string.format(L["SNIPE_BUY_GONE"], label), itemID, bestAuction and bestAuction.buyoutAmount)
			return
		end
		local money = (GetMoney and GetMoney()) or 0
		local okSpend, errMsg = ValidateBuyoutSpend(bestAuction.buyoutAmount, money)
		if not okSpend then
			self:Print(errMsg)
			return
		end
		pendingSnipeBid = {
			itemID = itemID,
			label = label,
			amount = bestAuction.buyoutAmount,
			maxPrice = maxPrice,
			moneyBefore = money,
			ts = GetTime and GetTime() or 0,
		}
		buyApiBlocked = false
		buyApiDepth = buyApiDepth + 1
		C_AuctionHouse.PlaceBid(bestAuction.auctionID, bestAuction.buyoutAmount)
		buyApiDepth = math.max(0, buyApiDepth - 1)
		if buyApiBlocked then
			pendingSnipeBid = nil
			CancelPendingCommodity(string.format(L["SNIPE_BUY_FAILED"], label), itemID, nil)
		end
	end
end

function ns:GetPendingSnipeCommodityQuote()
	if pendingBuy and pendingBuy.state == "confirm" then
		return pendingBuy.itemID, pendingBuy.qty, pendingBuy.totalPrice
	end
	return nil
end

function ns:OnExternalCommodityPurchase()
	if pendingBuy and pendingBuy.state == "confirm" then
		pendingBuy = nil
		self:RefreshSnipeUI()
	end
end

function ns:IsSnipePurchaseActive()
	return (pendingBuy ~= nil and pendingBuy.state ~= "confirm") or buyApiDepth > 0
end

function ns:IsSnipeQueryActive()
	return activeSnipeBatch ~= nil
		or pendingSnipeDetailItemID ~= nil
		or self:IsSnipePurchaseActive()
end

function ns:RefreshSnipeBar()
	local ah = GetActiveAuctionFrame()
	local enabled = self.IsModuleEnabled and self:IsModuleEnabled("profit")
	local targets = self:GetActiveSnipeTargetList()
	local allTargets = self:GetSnipeTargetList()
	local hits = self:GetSnipeHitList()
	if not (ah and enabled and (#targets > 0 or #allTargets > 0 or pendingBuy)) then
		if snipeBar then
			snipeBar:Hide()
		end
		return
	end

	HookAuctionFrameShow(ah)

	if not snipeBar then
		snipeBar = CreateFrame("Frame", "TradeFlowSnipeBar", ah, "BackdropTemplate")
		snipeBar:SetHeight(38)
		snipeBar:SetFrameStrata("DIALOG")
		snipeBar:SetToplevel(true)
		snipeBar:SetClampedToScreen(true)
		ns.StylePanel(snipeBar, 0.08, 0.07, 0.05, 0.96)

		snipeBar.label = snipeBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		snipeBar.label:SetPoint("LEFT", 10, 0)
		snipeBar.label:SetPoint("RIGHT", -318, 0)
		snipeBar.label:SetJustifyH("LEFT")
		snipeBar.label:SetWordWrap(false)

		snipeBar.settingsBtn = CreateFrame("Button", nil, snipeBar, "UIPanelButtonTemplate")
		snipeBar.settingsBtn:SetSize(72, 24)
		snipeBar.settingsBtn:SetPoint("RIGHT", -8, 0)
		snipeBar.settingsBtn:SetScript("OnClick", function(self)
			if ns.ToggleSniperSettingsFrame then
				ns:ToggleSniperSettingsFrame(self, "ah")
			end
		end)
		snipeBar.settingsBtn:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:SetText(L["SNIPE_SETTINGS_TITLE"], 1, 0.82, 0)
			GameTooltip:AddLine(L["SNIPE_SETTINGS_TIP"], 0.85, 0.85, 0.85, true)
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine(string.format(L["SNIPE_LIMIT_SUMMARY_FMT"], ns:FormatSnipeLimitsSummary()), 0.4, 0.9, 1, true)
			GameTooltip:Show()
		end)
		snipeBar.settingsBtn:SetScript("OnLeave", GameTooltip_Hide)

		snipeBar.autoScanCb = ns.CreateCheckButton(snipeBar, {
			size = 22,
			label = L["SNIPE_AUTOSCAN_SHORT"],
			hitWidth = 44,
			tooltipTitle = function() return L["SNIPE_AUTOSCAN_CB"] end,
			tooltipText = function() return string.format(L["SNIPE_AUTOSCAN_TIP"], ns:GetSnipeAutoScanInterval()) end,
			onClick = function(self)
				ns:SetSnipeAutoScanEnabled(self:GetChecked() and true or false)
			end,
		})
		snipeBar.autoScanCb:SetPoint("RIGHT", snipeBar.settingsBtn, "LEFT", -48, 0)

		snipeBar.scanBtn = CreateFrame("Button", nil, snipeBar, "UIPanelButtonTemplate")
		snipeBar.scanBtn:SetSize(104, 24)
		snipeBar.scanBtn:SetPoint("RIGHT", snipeBar.autoScanCb, "LEFT", -8, 0)
		snipeBar.scanBtn:SetScript("OnClick", function()
			ns:SearchSnipeTargetsOnAH()
		end)
		snipeBar.scanBtn:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:SetText(L["SNIPE_SCAN_BTN"], 1, 0.82, 0)
			GameTooltip:AddLine(L["SNIPE_SCAN_TIP"], 0.85, 0.85, 0.85, true)
			GameTooltip:Show()
		end)
		snipeBar.scanBtn:SetScript("OnLeave", GameTooltip_Hide)

		snipeBar.openBtn = CreateFrame("Button", nil, snipeBar, "UIPanelButtonTemplate")
		snipeBar.openBtn:SetSize(98, 24)
		snipeBar.openBtn:SetPoint("RIGHT", snipeBar.scanBtn, "LEFT", -6, 0)
		snipeBar.openBtn:SetScript("OnClick", function()
			local hits = ns:GetSnipeHitList()
			if #hits > 0 then
				ns:SearchSnipeTargetsOnAH("hits")
			end
		end)
		snipeBar.openBtn:SetScript("OnEnter", function(self)
			local hits = ns:GetSnipeHitList()
			if #hits == 0 then
				return
			end
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(L["SNIPE_HITS_HEADER"], 0.25, 1, 0.25)
			for _, h in ipairs(hits) do
				local name, _, _, _, _, hex = ns:GetItemDisplay(h.itemID)
				GameTooltip:AddDoubleLine(
					string.format("%s%s|r %s (-%d%%)", hex or "|cffffffff", name, ns.FormatSnipeHitQty(h), h.discountPct or 0),
					string.format("%s (<= %s)", ns.FormatMoney(h.bestPrice), ns.FormatMoney(h.maxPrice)),
					1, 1, 1, 0.4, 1, 0.4
				)
			end
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine(L["SNIPE_FIND_HIT_TIP"], 0.75, 0.9, 1, true)
			GameTooltip:Show()
		end)
		snipeBar.openBtn:SetScript("OnLeave", GameTooltip_Hide)

		snipeBar.buyBtn = CreateFrame("Button", "TradeFlowSnipeBuyBtn", snipeBar, "UIPanelButtonTemplate")
		snipeBar.buyBtn:SetSize(134, 24)
		snipeBar.buyBtn:SetPoint("RIGHT", snipeBar.openBtn, "LEFT", -6, 0)
		snipeBar.buyBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		snipeBar.buyBtn:SetScript("OnClick", function(_, button)
			if button == "RightButton" then
				if pendingBuy then
					CancelPendingCommodity(nil, nil)
				end
				return
			end
			ns:BuyFirstSnipeHit()
		end)
		if AuctionHouseFrame and AuctionHouseFrame.BuyDialog and not hookedAuctionFrames[AuctionHouseFrame.BuyDialog] then
			hookedAuctionFrames[AuctionHouseFrame.BuyDialog] = true
			pcall(AuctionHouseFrame.BuyDialog.HookScript, AuctionHouseFrame.BuyDialog, "OnHide", function()
				if pendingBuy and pendingBuy.state == "confirm" then
					if C_Timer and C_Timer.After then
						C_Timer.After(0.05, function()
							if pendingBuy and pendingBuy.state == "confirm" then
								CancelPendingCommodity(nil, nil)
							end
						end)
					else
						CancelPendingCommodity(nil, nil)
					end
				end
			end)
		end
		snipeBar.buyBtn:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			if pendingBuy and pendingBuy.state == "confirm" then
				GameTooltip:SetText(string.format(L["SNIPE_BUY_CONFIRM"], pendingBuy.qty), 0.25, 1, 0.25)
				GameTooltip:AddLine(string.format(
					L["SNIPE_BUY_CONFIRM_TIP"],
					pendingBuy.qty,
					ns.FormatMoney(pendingBuy.unitPrice or 0),
					ns.FormatMoney(pendingBuy.totalPrice or 0)
				), 0.9, 0.9, 0.9, true)
			else
				GameTooltip:SetText(string.format(L["SNIPE_BUY_BTN"], 1):gsub("%s*x%d+", ""), 1, 0.82, 0)
				GameTooltip:AddLine(L["SNIPE_BUY_TIP"], 0.85, 0.85, 0.85, true)
				GameTooltip:AddLine(" ")
				GameTooltip:AddLine(string.format(L["SNIPE_LIMIT_SUMMARY_FMT"], ns:FormatSnipeLimitsSummary()), 0.4, 0.9, 1, true)
			end
			GameTooltip:Show()
		end)
		snipeBar.buyBtn:SetScript("OnLeave", GameTooltip_Hide)
	end

	if snipeBar:GetParent() ~= ah then
		snipeBar:SetParent(ah)
	end
	snipeBar:ClearAllPoints()
	local ahScale = (ah.GetEffectiveScale and ah:GetEffectiveScale()) or 1
	local ahBottom = (ah.GetBottom and ah:GetBottom() or 0) * ahScale
	-- Нижние вкладки AH (Blizzard + Auctionator) выступают на ~32px ниже рамки AuctionHouseFrame
	local bottomOffset = 32
	if ahBottom > 0 and (ahBottom - (bottomOffset + 42) * ahScale) < 0 then
		snipeBar:SetPoint("BOTTOMLEFT", ah, "TOPLEFT", 0, 2)
		snipeBar:SetPoint("BOTTOMRIGHT", ah, "TOPRIGHT", 0, 2)
		snipeBar._anchorPos = "top"
	else
		snipeBar:SetPoint("TOPLEFT", ah, "BOTTOMLEFT", 0, -bottomOffset)
		snipeBar:SetPoint("TOPRIGHT", ah, "BOTTOMRIGHT", 0, -bottomOffset)
		snipeBar._anchorPos = "bottom"
	end

	snipeBar.settingsBtn:SetText(L["SNIPE_SETTINGS_BAR_BTN"])
	if snipeBar.autoScanCb then
		snipeBar.autoScanCb:SetChecked(self.db and self.db.options and self.db.options.snipeAutoScan == true)
		snipeBar.autoScanCb.text:SetText(L["SNIPE_AUTOSCAN_SHORT"])
	end
	if activeSnipeBatch then
		snipeBar.scanBtn:SetText(L["SNIPE_SCANNING_BTN"])
		snipeBar.scanBtn:SetEnabled(false)
	else
		snipeBar.scanBtn:SetText(L["SNIPE_SCAN_BTN"])
		snipeBar.scanBtn:SetEnabled(true)
	end

	snipeBar.openBtn:SetText(string.format(L["SNIPE_FIND_HIT_BTN"], #hits))
	if #hits > 0 or pendingBuy then
		local first = hits[1]
		if pendingBuy and pendingBuy.state == "awaiting" then
			snipeBar.buyBtn:SetText(L["SNIPE_BUY_WAIT"])
			snipeBar.buyBtn:SetEnabled(false)
		elseif pendingBuy and pendingBuy.state == "confirm" then
			snipeBar.buyBtn:SetText(string.format(L["SNIPE_BUY_CONFIRM"], pendingBuy.qty or 1))
			snipeBar.buyBtn:SetEnabled(true)
		elseif pendingBuy and pendingBuy.state == "buying" then
			snipeBar.buyBtn:SetText(L["SNIPE_BUY_WAIT"])
			snipeBar.buyBtn:SetEnabled(false)
		elseif first and (pendingSnipeDetailItemID == first.itemID or pendingSnipeDetailQueued == first.itemID) then
			snipeBar.buyBtn:SetText(L["SNIPE_BUY_WAIT"])
			snipeBar.buyBtn:SetEnabled(false)
		elseif first then
			local qty = ComputeCommodityBuyQty(first.itemID, first.maxPrice or 0, first)
			if qty <= 0 then
				local _, qtyCap = self:GetSnipeBuyLimits()
				qty = (first.totalCheapQty and first.totalCheapQty > 0) and first.totalCheapQty or (first.qty or 1)
				if qtyCap > 0 then
					qty = math.min(qty, qtyCap)
				end
				if self:IsSnipeQueueCapEnabled() then
					local qRem = self:GetSnipeQueueRemaining(first.itemID) or 0
					if qRem > 0 then
						qty = math.min(qty, qRem)
					end
				end
			end
			snipeBar.buyBtn:SetText(string.format(L["SNIPE_BUY_BTN"], qty))
			snipeBar.buyBtn:SetEnabled(true)
		end
		snipeBar.buyBtn:Show()
		snipeBar.label:ClearAllPoints()
		snipeBar.label:SetPoint("LEFT", 10, 0)
		snipeBar.label:SetPoint("RIGHT", snipeBar.buyBtn, "LEFT", -8, 0)
	else
		snipeBar.buyBtn:Hide()
		snipeBar.label:ClearAllPoints()
		snipeBar.label:SetPoint("LEFT", 10, 0)
		snipeBar.label:SetPoint("RIGHT", snipeBar.scanBtn, "LEFT", -8, 0)
	end
	if #hits > 0 then
		local first = hits[1]
		local name = self:GetItemDisplay(first.itemID)
		snipeBar:SetBackdropBorderColor(0.25, 0.90, 0.35, 1)
		snipeBar.label:SetText(string.format(
			L["SNIPE_BAR_HIT"],
			#hits,
			name,
			ns.FormatSnipeHitQty(first),
			ns.FormatMoney(first.bestPrice),
			first.discountPct or 0
		))
		snipeBar.openBtn:Show()
	else
		snipeBar:SetBackdropBorderColor(0.85, 0.65, 0.20, 1)
		snipeBar.label:SetText(string.format(L["SNIPE_BAR_IDLE"], #targets))
		snipeBar.openBtn:Hide()
	end
	snipeBar:Show()
end

local function ApplySnipeUIRefresh()
	ns:RefreshSnipeBar()
	if ns.modules and ns.modules.byId and ns.modules.byId["profit"] then
		local mod = ns.modules.byId["profit"]
		if ns:IsModuleEnabled("profit") and mod.view and mod.view:IsVisible() and mod.OnRefresh then
			mod:OnRefresh()
		end
	end
end

function ns:RefreshSnipeUI()
	if pendingUiRefresh then
		return
	end
	if C_Timer and C_Timer.After then
		pendingUiRefresh = true
		C_Timer.After(0.05, function()
			pendingUiRefresh = false
			ApplySnipeUIRefresh()
		end)
	else
		ApplySnipeUIRefresh()
	end
end

function ns:HideSniperSettingsFrame(onlyAnchorKind)
	if sniperSettingsFrame and sniperSettingsFrame:IsShown() then
		if not onlyAnchorKind or sniperSettingsAnchorKind == onlyAnchorKind then
			sniperSettingsFrame:Hide()
		end
	end
end

function ns:ResetSniperSettingsFrame()
	if sniperSettingsFrame then
		sniperSettingsFrame:Hide()
		sniperSettingsFrame = nil
		sniperSettingsAnchorKind = nil
	end
end

local function FillSniperSettingsInputs(sf)
	local maxSpend, maxQty, minReserve = ns:GetSnipeBuyLimits()
	sf.maxSpendBox:SetText((maxSpend > 0) and ns.FormatMoneyPlain(maxSpend) or "0")
	sf.minReserveBox:SetText((minReserve > 0) and ns.FormatMoneyPlain(minReserve) or "0")
	sf.maxQtyBox:SetText(tostring(maxQty or 0))
	sf.autoScanIntervalBox:SetText(tostring(ns:GetSnipeAutoScanInterval()))
	sf.discountPctBox:SetText(tostring(ns:GetSnipeDiscountPct()))
	sf.cbAutoScan:SetChecked(ns.db and ns.db.options and ns.db.options.snipeAutoScan == true)
	sf.cbAutoReprice:SetChecked(not (ns.db and ns.db.options and ns.db.options.snipeAutoReprice == false))
	sf.cbLimitByQueue:SetChecked(ns.db and ns.db.options and ns.db.options.snipeLimitByQueue == true)
end

function ns:ToggleSniperSettingsFrame(anchorBtn, anchorKind)
	if not sniperSettingsFrame then
		local sf = ns.CreateDialogFrame("TradeFlowSniperSettingsFrame", {
			width = 350, height = 330,
			bgR = 0.07, bgG = 0.065, bgB = 0.055, bgA = 0.98,
			brR = 0.55, brG = 0.45, brB = 0.25, brA = 0.9,
			title = "|cffffd100" .. L["SNIPE_SETTINGS_TITLE"] .. "|r",
		})
		sf:Hide()

		local function MakeLimitRow(labelText, tipTitle, tipText, y)
			local box = CreateFrame("EditBox", nil, sf, "InputBoxTemplate")
			box:SetSize(106, 20)
			box:SetPoint("TOPRIGHT", -14, y + 3)
			box:SetAutoFocus(false)
			box.placeholder = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
			box.placeholder:SetPoint("LEFT", 4, 0)
			box.placeholder:SetText(L["SNIPE_LIMIT_ZERO_PH"])
			box:SetScript("OnTextChanged", function(self)
				self.placeholder:SetShown((self:GetText() or "") == "")
			end)
			box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
			box:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_TOP")
				GameTooltip:SetText(tipTitle, 1, 0.82, 0)
				GameTooltip:AddLine(tipText, 0.85, 0.85, 0.85, true)
				GameTooltip:Show()
			end)
			box:SetScript("OnLeave", GameTooltip_Hide)

			local lbl = sf:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
			lbl:SetPoint("TOPLEFT", 12, y)
			lbl:SetPoint("RIGHT", box, "LEFT", -8, 0)
			lbl:SetJustifyH("LEFT")
			lbl:SetText(labelText)
			return box
		end

		sf.maxSpendBox = MakeLimitRow(L["SNIPE_LIMIT_MAX_SPEND"], L["SNIPE_LIMIT_MAX_SPEND"], L["SNIPE_LIMIT_MAX_SPEND_TIP"], -38)
		sf.minReserveBox = MakeLimitRow(L["SNIPE_LIMIT_MIN_RESERVE"], L["SNIPE_LIMIT_MIN_RESERVE"], L["SNIPE_LIMIT_MIN_RESERVE_TIP"], -70)
		sf.maxQtyBox = MakeLimitRow(L["SNIPE_LIMIT_MAX_QTY"], L["SNIPE_LIMIT_MAX_QTY"], L["SNIPE_LIMIT_MAX_QTY_TIP"], -102)
		sf.autoScanIntervalBox = MakeLimitRow(L["SNIPE_AUTOSCAN_INTERVAL"], L["SNIPE_AUTOSCAN_INTERVAL"], L["SNIPE_AUTOSCAN_INTERVAL_TIP"], -134)
		sf.autoScanIntervalBox.placeholder:SetText("1 - 15")
		sf.discountPctBox = MakeLimitRow(L["SNIPE_DISCOUNT_PCT"], L["SNIPE_DISCOUNT_PCT"], L["SNIPE_DISCOUNT_PCT_TIP"], -166)
		sf.discountPctBox.placeholder:SetText("5 - 80")

		local cbAutoScan = ns.CreateCheckButton(sf, {
			size = 22, textGap = 4, hitWidth = 240,
			label = L["SNIPE_AUTOSCAN_CB"],
			tooltipTitle = function() return L["SNIPE_AUTOSCAN_CB"] end,
			tooltipText = function() return string.format(L["SNIPE_AUTOSCAN_TIP"], ns:GetSnipeAutoScanInterval()) end,
		})
		cbAutoScan:SetPoint("TOPLEFT", 10, -194)
		sf.cbAutoScan = cbAutoScan

		local cbAutoReprice = ns.CreateCheckButton(sf, {
			size = 22, textGap = 4, hitWidth = 240,
			label = L["SNIPE_AUTOREPRICE_CB"],
			tooltipTitle = function() return L["SNIPE_AUTOREPRICE_CB"] end,
			tooltipText = function() return string.format(L["SNIPE_AUTOREPRICE_TIP"], ns:GetSnipeDiscountPct()) end,
		})
		cbAutoReprice:SetPoint("TOPLEFT", 10, -220)
		sf.cbAutoReprice = cbAutoReprice

		local cbLimitByQueue = ns.CreateCheckButton(sf, {
			size = 22, textGap = 4, hitWidth = 240,
			label = L["SNIPE_LIMIT_QUEUE_CB"],
			tooltipTitle = function() return L["SNIPE_LIMIT_QUEUE_CB"] end,
			tooltipText = function() return L["SNIPE_LIMIT_QUEUE_TIP"] end,
		})
		cbLimitByQueue:SetPoint("TOPLEFT", 10, -246)
		sf.cbLimitByQueue = cbLimitByQueue

		local hint = sf:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		hint:SetPoint("TOPLEFT", 12, -274)
		hint:SetPoint("RIGHT", -12, 0)
		hint:SetJustifyH("LEFT")
		hint:SetText(L["SNIPE_LIMIT_HINT"])

		local function SaveLimits()
			local maxSpend = ParseOptionalMoneyLimit(sf.maxSpendBox:GetText())
			if maxSpend == nil then
				ns:Print(L["SNIPE_ADD_BAD_PRICE"])
				return
			end
			local minReserve = ParseOptionalMoneyLimit(sf.minReserveBox:GetText())
			if minReserve == nil then
				ns:Print(L["SNIPE_ADD_BAD_PRICE"])
				return
			end
			local maxQty = ParseOptionalQtyLimit(sf.maxQtyBox:GetText())
			if maxQty == nil then
				ns:Print(L["SNIPE_LIMIT_BAD_QTY"])
				return
			end
			local interval = ParseAutoScanInterval(sf.autoScanIntervalBox:GetText())
			if interval == nil then
				ns:Print(L["SNIPE_AUTOSCAN_BAD_INTERVAL"])
				return
			end
			local discPct = ParseSnipeDiscountPct(sf.discountPctBox:GetText())
			if discPct == nil then
				ns:Print(L["SNIPE_DISCOUNT_BAD"])
				return
			end
			local autoOn = cbAutoScan:GetChecked() and true or false
			local autoReprice = cbAutoReprice:GetChecked() and true or false
			local limitByQueue = cbLimitByQueue:GetChecked() and true or false
			if ns.db and ns.db.options then
				ns.db.options.snipeMaxSpend = maxSpend
				ns.db.options.snipeMinReserve = minReserve
				ns.db.options.snipeMaxQty = maxQty
				ns.db.options.snipeAutoScanInterval = interval
				ns.db.options.snipeDiscountPct = discPct
				ns.db.options.snipeAutoReprice = autoReprice
				ns.db.options.snipeAutoScan = autoOn
				ns.db.options.snipeLimitByQueue = limitByQueue
			end
			if limitByQueue then
				ns:ReconcileSnipeQueuePending(false)
			end
			if autoOn then
				ScheduleNextSnipeAutoScan()
			else
				StopSnipeAutoScan()
			end
			sf:Hide()
			ns:RefreshSnipeUI()
			ns:Print(string.format(L["SNIPE_LIMIT_SAVED"], ns:FormatSnipeLimitsSummary()))
		end

		sf.maxSpendBox:SetScript("OnTabPressed", function() sf.minReserveBox:SetFocus() end)
		sf.minReserveBox:SetScript("OnTabPressed", function() sf.maxQtyBox:SetFocus() end)
		sf.maxQtyBox:SetScript("OnTabPressed", function() sf.autoScanIntervalBox:SetFocus() end)
		sf.autoScanIntervalBox:SetScript("OnTabPressed", function() sf.discountPctBox:SetFocus() end)
		sf.discountPctBox:SetScript("OnTabPressed", function() sf.maxSpendBox:SetFocus() end)
		sf.maxSpendBox:SetScript("OnEnterPressed", SaveLimits)
		sf.minReserveBox:SetScript("OnEnterPressed", SaveLimits)
		sf.maxQtyBox:SetScript("OnEnterPressed", SaveLimits)
		sf.autoScanIntervalBox:SetScript("OnEnterPressed", SaveLimits)
		sf.discountPctBox:SetScript("OnEnterPressed", SaveLimits)

		local saveBtn = CreateFrame("Button", nil, sf, "UIPanelButtonTemplate")
		saveBtn:SetSize(158, 22)
		saveBtn:SetPoint("BOTTOMLEFT", 12, 10)
		saveBtn:SetText(L["SNIPE_LIMIT_SAVE"])
		saveBtn:SetScript("OnClick", SaveLimits)

		local resetBtn = CreateFrame("Button", nil, sf, "UIPanelButtonTemplate")
		resetBtn:SetSize(158, 22)
		resetBtn:SetPoint("BOTTOMRIGHT", -12, 10)
		resetBtn:SetText(L["SNIPE_LIMIT_RESET"])
		resetBtn:SetScript("OnClick", function()
			if ns.db and ns.db.options then
				ns.db.options.snipeMaxSpend = DEFAULT_SNIPE_MAX_SPEND
				ns.db.options.snipeMinReserve = DEFAULT_SNIPE_MIN_RESERVE
				ns.db.options.snipeMaxQty = DEFAULT_SNIPE_MAX_QTY
				ns.db.options.snipeAutoScanInterval = DEFAULT_SNIPE_AUTOSCAN_INTERVAL
				ns.db.options.snipeDiscountPct = DEFAULT_SNIPE_DISCOUNT_PCT
				ns.db.options.snipeAutoReprice = true
				ns.db.options.snipeAutoScan = false
				ns.db.options.snipeLimitByQueue = false
			end
			StopSnipeAutoScan()
			FillSniperSettingsInputs(sf)
			ns:RefreshSnipeUI()
			ns:Print(string.format(L["SNIPE_LIMIT_SAVED"], ns:FormatSnipeLimitsSummary()))
		end)

		if not sniperSettingsSpecialRegistered then
			sniperSettingsSpecialRegistered = true
			tinsert(UISpecialFrames, "TradeFlowSniperSettingsFrame")
		end
		sniperSettingsFrame = sf
	end

	local sf = sniperSettingsFrame
	local newKind = anchorKind or ((anchorBtn and snipeBar and anchorBtn == snipeBar.settingsBtn) and "ah" or "tab")
	if sf:IsShown() and sniperSettingsAnchorKind == newKind then
		sf:Hide()
		return
	end
	sniperSettingsAnchorKind = newKind
	sf:ClearAllPoints()
	if anchorBtn and anchorBtn.IsVisible and anchorBtn:IsVisible() then
		if newKind == "ah" and snipeBar and snipeBar._anchorPos == "bottom" then
			sf:SetPoint("BOTTOMRIGHT", anchorBtn, "TOPRIGHT", 0, 4)
		else
			sf:SetPoint("TOPRIGHT", anchorBtn, "BOTTOMRIGHT", 0, -4)
		end
	else
		sf:SetPoint("CENTER")
	end
	FillSniperSettingsInputs(sf)
	sf:Show()
end

local snipeEventFrame = CreateFrame("Frame")
for _, ev in ipairs({
	"AUCTION_HOUSE_SHOW",
	"AUCTION_HOUSE_CLOSED",
	"AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
	"AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
	"AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
	"AUCTION_HOUSE_AUCTION_CREATED",
	"COMMODITY_SEARCH_RESULTS_UPDATED",
	"AUCTION_ITEM_LIST_UPDATE",
	"COMMODITY_PRICE_UPDATED",
	"COMMODITY_PRICE_UNAVAILABLE",
	"COMMODITY_PURCHASE_SUCCEEDED",
	"COMMODITY_PURCHASE_FAILED",
	"PLAYER_MONEY",
	"BAG_UPDATE_DELAYED",
	"BANKFRAME_OPENED",
	"PLAYERBANKSLOTS_CHANGED",
	"MAIL_SHOW",
	"MAIL_INBOX_UPDATE",
	"ADDON_ACTION_BLOCKED",
}) do
	pcall(snipeEventFrame.RegisterEvent, snipeEventFrame, ev)
end
snipeEventFrame:SetScript("OnEvent", function(_, event, arg1, arg2)
	if event == "ADDON_ACTION_BLOCKED" then
		if buyApiDepth > 0 and arg1 == "TradeFlow" then
			buyApiBlocked = true
		end
		return
	end
	if event == "BAG_UPDATE_DELAYED" or event == "BANKFRAME_OPENED" or event == "PLAYERBANKSLOTS_CHANGED" then
		if ns:ReconcileSnipeQueuePending(false) then
			if ns:IsSnipeQueueCapEnabled() then
				ns:RefreshSnipeUI()
			end
			if ns.RefreshQueueAndShoppingView then
				ns:RefreshQueueAndShoppingView()
			end
		end
		return
	end
	if event == "MAIL_SHOW" or event == "MAIL_INBOX_UPDATE" then
		if MailFrame and MailFrame:IsShown() then
			if ReconcileSnipeQueuePendingWithInbox() then
				if ns:IsSnipeQueueCapEnabled() then
					ns:RefreshSnipeUI()
				end
				if ns.RefreshQueueAndShoppingView then
					ns:RefreshQueueAndShoppingView()
				end
			end
		end
		return
	end
	if not (ns.IsModuleEnabled and ns:IsModuleEnabled("profit")) then
		if snipeBar then
			snipeBar:Hide()
		end
		return
	end
	if event == "AUCTION_HOUSE_SHOW" then
		HookAuctionFrameShow(AuctionHouseFrame)
		HookAuctionFrameShow(AuctionFrame)
		ns:ReconcileSnipeQueuePending(true)
		local targets = ns:GetActiveSnipeTargetList()
		for _, t in ipairs(targets) do
			ns:EvaluateSnipeItem(t.itemID, true)
		end
		CleanupLegacySnipeShoppingList()
		ns:RefreshSnipeBar()
		if C_Timer and C_Timer.After then
			C_Timer.After(0, function() ns:RefreshSnipeBar() end)
			C_Timer.After(0.15, function() ns:RefreshSnipeBar() end)
			if #targets > 0 and ns.db and ns.db.options and ns.db.options.snipeAutoScan == true then
				local tNow = GetTime and GetTime() or 0
				if C_AuctionHouse and C_AuctionHouse.SearchForItemKeys then
					local interval = ns:GetSnipeAutoScanInterval()
					local minOpenCd = math.min(5, interval)
					local wait = (tNow - lastAutoScanAt >= minOpenCd) and 0.45 or math.max(0.45, minOpenCd - (tNow - lastAutoScanAt))
					ScheduleNextSnipeAutoScan(wait)
				elseif (tNow - lastAutoScanAt) >= 30 then
					C_Timer.After(0.45, function()
						local cbNow = GetTime and GetTime() or 0
						if IsAuctionHouseOpen() and ns.IsModuleEnabled and ns:IsModuleEnabled("profit") and (cbNow - lastAutoScanAt) >= 30 then
							lastAutoScanAt = cbNow
							ns:SearchSnipeTargetsOnAH()
						end
					end)
				end
			end
		end
	elseif event == "COMMODITY_PRICE_UPDATED" then
		if pendingBuy and pendingBuy.state == "awaiting" then
			local unitP = tonumber(arg1)
			local totalP = tonumber(arg2)
			local effUnit = (unitP and pendingBuy.qty > 0 and totalP) and math.ceil(totalP / pendingBuy.qty) or unitP
			if not unitP or unitP <= 0 or unitP > pendingBuy.maxPrice or (effUnit and effUnit > pendingBuy.maxPrice) then
				local shownP = math.max(unitP or 0, effUnit or 0)
				CancelPendingCommodity(
					string.format(L["SNIPE_BUY_GONE_PRICE"], pendingBuy.label, ns.FormatMoney(shownP), ns.FormatMoney(pendingBuy.maxPrice)),
					pendingBuy.itemID,
					shownP
				)
			else
				local money = (GetMoney and GetMoney()) or 0
				local calcTotal = totalP or (unitP * pendingBuy.qty)
				local okSpend, errMsg = ValidateBuyoutSpend(calcTotal, money)
				if not okSpend then
					CancelPendingCommodity(errMsg, nil)
				else
					local confirmTok = pendingBuy.token
					pendingBuy.state = "confirm"
					pendingBuy.unitPrice = unitP
					pendingBuy.totalPrice = calcTotal
					ns:RefreshSnipeBar()
					if C_Timer and C_Timer.After then
						C_Timer.After(20.0, function()
							if pendingBuy and pendingBuy.token == confirmTok and pendingBuy.state == "confirm" then
								CancelPendingCommodity(nil, nil)
							end
						end)
					end
				end
			end
		end
	elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
		if pendingBuy and pendingBuy.state == "awaiting" then
			CancelPendingCommodity(string.format(L["SNIPE_BUY_GONE"], pendingBuy.label), pendingBuy.itemID, nil)
		end
	elseif event == "COMMODITY_PURCHASE_FAILED" then
		if pendingBuy and pendingBuy.state == "buying" then
			CancelPendingCommodity(string.format(L["SNIPE_BUY_FAILED"], pendingBuy.label), pendingBuy.itemID, nil)
		end
	elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
		if pendingBuy and pendingBuy.state == "buying" then
			local bought = pendingBuy
			pendingBuy = nil
			local totalSpent = bought.totalPrice or ((bought.unitPrice or 0) * bought.qty)
			ns:Print(string.format(L["SNIPE_BUY_DONE"], bought.label, bought.qty, ns.FormatMoney(totalSpent), ns.FormatMoney(bought.maxPrice)))
			if ns.RecordTradeFlowPurchase then
				ns:RecordTradeFlowPurchase("snipe_buy", bought.itemID, bought.qty, totalSpent)
			end
			ClearStaleSnipeHit(bought.itemID, nil)
			ns:RefreshSnipeUI()
		end
	elseif event == "PLAYER_MONEY" then
		if pendingSnipeBid then
			local b = pendingSnipeBid
			local now = GetTime and GetTime() or 0
			if (now - (b.ts or 0)) <= 2.5 then
				local curM = (GetMoney and GetMoney()) or 0
				if (b.moneyBefore - curM) == b.amount then
					pendingSnipeBid = nil
					ns:Print(string.format(L["SNIPE_BUY_DONE"], b.label, 1, ns.FormatMoney(b.amount), ns.FormatMoney(b.maxPrice)))
					if ns.RecordTradeFlowPurchase then
						ns:RecordTradeFlowPurchase("snipe_buy", b.itemID, 1, b.amount)
					end
					ClearStaleSnipeHit(b.itemID, nil)
					ns:RefreshSnipeUI()
				end
			else
				pendingSnipeBid = nil
			end
		end
	elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
		if activeSnipeBatch then
			if activeSnipeBatch.pendingMore and C_AuctionHouse and C_AuctionHouse.RequestMoreBrowseResults then
				activeSnipeBatch.pendingMore = false
				pcall(C_AuctionHouse.RequestMoreBrowseResults)
			elseif activeSnipeBatch.waitingThrottle then
				SendNextSnipeBatchChunk()
			end
		elseif pendingSnipeDetailQueued then
			pendingSnipeDetailQueued = nil
			if RequestTopSnipeHitDetails then
				RequestTopSnipeHitDetails()
			end
			if not pendingSnipeDetailItemID and not pendingSnipeDetailQueued then
				ns:RefreshSnipeBar()
			end
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
		if activeSnipeBatch and activeSnipeBatch.waitingResults then
			HandleSnipeBatchResults(C_AuctionHouse and C_AuctionHouse.GetBrowseResults and C_AuctionHouse.GetBrowseResults(), false)
		else
			lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
		end
		if next(ns:GetSnipeTargets()) ~= nil then
			ns:RefreshSnipeUI()
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
		if activeSnipeBatch and activeSnipeBatch.waitingResults then
			HandleSnipeBatchResults(arg1, true)
		else
			lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
		end
		if next(ns:GetSnipeTargets()) ~= nil then
			ns:RefreshSnipeUI()
		end
	elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "AUCTION_ITEM_LIST_UPDATE" then
		local isOwnDetail = (event == "COMMODITY_SEARCH_RESULTS_UPDATED" and pendingSnipeDetailItemID and tonumber(arg1) == pendingSnipeDetailItemID)
		if isOwnDetail then
			pendingSnipeDetailItemID = nil
		elseif not pendingBuy then
			lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
		end
		if next(ns:GetSnipeTargets()) ~= nil then
			ns:RefreshSnipeUI()
		end
	elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
		lastExternalAhActivityAt = GetTime and GetTime() or lastExternalAhActivityAt
	elseif event == "AUCTION_HOUSE_CLOSED" then
		StopSnipeAutoScan()
		CancelSnipeBatch(true)
		buyApiDepth = 0
		pendingSnipeDetailItemID = nil
		pendingSnipeDetailQueued = nil
		pendingSnipeBid = nil
		if pendingBuy then
			CancelPendingCommodity(nil, nil)
		end
		if snipeBar then
			snipeBar:Hide()
		end
		ns:HideSniperSettingsFrame("ah")
	elseif next(ns:GetSnipeTargets()) ~= nil then
		ns:RefreshSnipeUI()
	end
end)
