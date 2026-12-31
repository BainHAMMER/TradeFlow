local ADDON_NAME, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- Цены: Auctionator API v1, TSM (резерв), Вендоры и Тренеры
-------------------------------------------------------------------------------
local AUCTION_CUT = 0.05
ns.AUCTION_CUT = AUCTION_CUT
local AUCTION_PRICE_CACHE_TTL = 60
local priceRev = 1
local auctionPriceCache = {}
local auctionPriceCacheAt = 0
local reagentPriceCache = {}
local recipeEconomyCache = {}

-- Таблица распыления Classic / WoW Forever, сверена с DisenchantBuddy 2.8.0 (ветка классики и Forever)
-- и Auctionator Source_Classic/Enchant/DisenchantingProbabilities.lua (на Forever Auctionator грузит
-- ветку Mainline, и этой таблицы там нет). Уровни предметов на Forever совпадают с ванильными.
-- Строка: { мин. уровень, макс. уровень, шанс %, штук, ID материала, шанс %, штук, ID материала, ... }
local DE_RARE = {
	{ 11, 25, 100, 1, 10978 },
	{ 26, 30, 100, 1, 11084 },
	{ 31, 35, 100, 1, 11138 },
	{ 36, 40, 100, 1, 11139 },
	{ 41, 45, 100, 1, 11177 },
	{ 46, 50, 100, 1, 11178 },
	{ 51, 55, 100, 1, 14343 },
	{ 56, 86, 99.5, 1, 14344, 0.5, 1, 20725 },
}
local DE_EPIC = {
	{ 40, 45, 100 / 3, 2, 11177, 100 / 3, 3, 11177, 100 / 3, 4, 11177 },
	{ 46, 50, 100 / 3, 2, 11178, 100 / 3, 3, 11178, 100 / 3, 4, 11178 },
	{ 51, 55, 100 / 3, 2, 14343, 100 / 3, 3, 14343, 100 / 3, 4, 14343 },
	{ 56, 60, 100, 1, 20725 },
	{ 61, 92, 33, 1, 20725, 67, 2, 20725 },
}
local DE_TABLE = {
	[4] = { -- броня
		[2] = {
			{ 5, 15, 40, 1, 10940, 40, 2, 10940, 10, 1, 10938, 10, 2, 10938 },
			{ 16, 20, 37.5, 2, 10940, 37.5, 3, 10940, 10, 1, 10939, 10, 2, 10939, 5, 1, 10978 },
			{ 21, 25, 25, 4, 10940, 25, 5, 10940, 25, 6, 10940, 7.5, 1, 10998, 7.5, 2, 10998, 10, 1, 10978 },
			{ 26, 30, 37.5, 1, 11083, 37.5, 2, 11083, 10, 1, 11082, 10, 2, 11082, 5, 1, 11084 },
			{ 31, 35, 18.75, 2, 11083, 18.75, 3, 11083, 18.75, 4, 11083, 18.75, 5, 11083, 10, 1, 11134, 10, 2, 11134, 5, 1, 11138 },
			{ 36, 40, 37.5, 1, 11137, 37.5, 2, 11137, 10, 1, 11135, 10, 2, 11135, 5, 1, 11139 },
			{ 41, 45, 18.75, 2, 11137, 18.75, 3, 11137, 18.75, 4, 11137, 18.75, 5, 11137, 10, 1, 11174, 10, 2, 11174, 5, 1, 11177 },
			{ 46, 50, 37.5, 1, 11176, 37.5, 2, 11176, 10, 1, 11175, 10, 2, 11175, 5, 1, 11178 },
			{ 51, 55, 15, 2, 11176, 15, 3, 11176, 15, 4, 11176, 15, 5, 11176, 15, 6, 11176, 10, 1, 16202, 10, 2, 16202, 5, 1, 14343 },
			{ 56, 60, 37.5, 1, 16204, 37.5, 2, 16204, 10, 1, 16203, 10, 2, 16203, 5, 1, 14344 },
			{ 61, 65, 18.75, 2, 16204, 18.75, 3, 16204, 18.75, 4, 16204, 18.75, 5, 16204, 10, 2, 16203, 10, 3, 16203, 5, 1, 14344 },
		},
		[3] = DE_RARE,
		[4] = DE_EPIC,
	},
	[2] = { -- оружие
		[2] = {
			{ 6, 15, 10, 1, 10940, 10, 2, 10940, 40, 1, 10938, 40, 2, 10938 },
			{ 16, 20, 10, 2, 10940, 10, 3, 10940, 37.5, 1, 10939, 37.5, 2, 10939, 5, 1, 10978 },
			{ 21, 25, 5, 4, 10940, 5, 5, 10940, 5, 6, 10940, 37.5, 1, 10939, 37.5, 2, 10939, 10, 1, 10978 },
			{ 26, 30, 10, 1, 11083, 10, 2, 11083, 37.5, 1, 10939, 37.5, 2, 10939, 5, 1, 11084 },
			{ 31, 35, 5, 2, 11083, 5, 3, 11083, 5, 4, 11083, 5, 5, 11083, 37.5, 1, 11134, 37.5, 2, 11134, 5, 1, 11138 },
			{ 36, 40, 10, 1, 11137, 10, 2, 11137, 37.5, 1, 11135, 37.5, 2, 11135, 5, 1, 11139 },
			{ 41, 45, 5, 2, 11137, 5, 3, 11137, 5, 4, 11137, 5, 5, 11137, 37.5, 1, 11174, 37.5, 2, 11174, 5, 1, 11177 },
			{ 46, 50, 10, 1, 11176, 10, 2, 11176, 37.5, 1, 11175, 37.5, 2, 11175, 5, 1, 11178 },
			{ 51, 55, 5, 2, 11176, 5, 3, 11176, 5, 4, 11176, 5, 5, 11176, 37.5, 1, 16202, 37.5, 2, 16202, 5, 1, 14343 },
			{ 56, 60, 10, 1, 16204, 10, 2, 16204, 37.5, 1, 16203, 37.5, 2, 16203, 5, 1, 14344 },
			{ 61, 65, 5, 2, 16204, 5, 3, 16204, 5, 4, 16204, 5, 5, 16204, 37.5, 2, 16203, 37.5, 3, 16203, 5, 1, 14344 },
		},
		[3] = DE_RARE,
		[4] = DE_EPIC,
	},
}

ns.DisenchantMatIDs = {}
for _, byQual in pairs(DE_TABLE) do
	for _, rows in pairs(byQual) do
		for _, r in ipairs(rows) do
			for x = 5, #r, 3 do
				if r[x] and r[x] > 0 then
					ns.DisenchantMatIDs[r[x]] = true
				end
			end
		end
	end
end

local function DisenchantRow(classID, quality, iLevel)
	local rows = DE_TABLE[classID] and DE_TABLE[classID][quality]
	if not rows then
		return nil
	end
	for _, r in ipairs(rows) do
		if iLevel >= r[1] and iLevel <= r[2] then
			return r
		end
	end
	return nil
end

-- Навык Наложения чар: до 20-го уровня предмета 1, дальше +25 за каждые 5 уровней; синим не меньше 25.
-- Для фиолетовых оставлены прежние значения TradeFlow (175 / 225).
local function DisenchantSkill(quality, iLevel)
	if quality == 4 then
		return (iLevel >= 56) and 225 or 175
	end
	local skill = (iLevel <= 20) and 1 or 25 * math.ceil((iLevel - 20) / 5)
	if quality == 3 and skill < 25 then
		skill = 25
	end
	return math.min(skill, 300)
end

-- Строка таблицы -> выход по материалам: { itemID, chance (0..1), avg (штук, когда выпал), min, max }.
-- Строки неизменны, поэтому разбор кэшируется по самой строке.
local deYieldCache = {}
local function DisenchantYields(row)
	local cached = deYieldCache[row]
	if cached then
		return cached
	end
	local yields, byID = {}, {}
	for x = 3, #row, 3 do
		local share, count, id = row[x] / 100, row[x + 1], row[x + 2]
		local y = byID[id]
		if not y then
			y = { itemID = id, chance = 0, avg = 0, min = count, max = count }
			byID[id] = y
			yields[#yields + 1] = y
		end
		y.chance = y.chance + share
		y.avg = y.avg + share * count
		if count < y.min then y.min = count end
		if count > y.max then y.max = count end
	end
	for _, y in ipairs(yields) do
		y.avg = y.avg / y.chance
	end
	deYieldCache[row] = yields
	return yields
end

-- Предметы и слоты, которые в игре распылить нельзя (крафтовые жезлы Наложения чар, рубашки, накидки, удочки и т.п.)
local NON_DISENCHANTABLE_ITEMS = {
	[11287] = true,  -- Lesser Magic Wand
	[11288] = true,  -- Greater Magic Wand
	[11289] = true,  -- Lesser Mystic Wand
	[11290] = true,  -- Greater Mystic Wand
	[217287] = true, -- Greater Mystic Wand (WoW Forever)
}

local NON_DISENCHANTABLE_EQUIP = {
	INVTYPE_NON_EQUIP = true,
	INVTYPE_BODY = true,
	INVTYPE_TABARD = true,
	INVTYPE_BAG = true,
	INVTYPE_QUIVER = true,
	INVTYPE_AMMO = true,
	INVTYPE_PROFESSION_TOOL = true,
	INVTYPE_PROFESSION_GEAR = true,
}

local function IsCraftedByEnchanting(itemID)
	local producers = ns.ItemProducedBy and ns.ItemProducedBy[itemID]
	if not producers then
		return false
	end
	for _, recipeID in ipairs(producers) do
		local rData = ns.RecipeData and ns.RecipeData[recipeID]
		if rData and rData.skillLine == 333 then
			return true
		end
		local live = ns.liveRecipes and ns.liveRecipes[recipeID]
		if live and live.skillLine == 333 then
			return true
		end
	end
	return false
end

local function IsDisenchantableItem(itemID, quality, iLevel, equipLoc, classID, subclassID, bindType)
	if NON_DISENCHANTABLE_ITEMS[itemID] then
		return false
	end
	if not (quality and quality >= 2 and quality <= 4 and iLevel and iLevel > 0) then
		return false
	end
	if not (classID == 2 or classID == 4) then
		return false
	end
	if equipLoc and NON_DISENCHANTABLE_EQUIP[equipLoc] then
		return false
	end
	if classID == 2 and subclassID == 20 then -- Удочки
		return false
	end
	if classID == 2 and subclassID == 19 and ns.ItemProducedBy and ns.ItemProducedBy[itemID] then -- Все крафтовые жезлы
		return false
	end
	if IsCraftedByEnchanting(itemID) then -- Экипировка/жезлы, созданные Наложением чар, в игре не распыляются
		return false
	end
	if classID == 4 and subclassID == 5 then -- Декоративные
		return false
	end
	if bindType == 4 then -- Предмет задания
		return false
	end
	return true
end

local function ConvertDisenchantBuddyResults(results)
	if type(results) ~= "table" or #results == 0 then
		return nil
	end
	local totalProb = 0
	for _, entry in ipairs(results) do
		totalProb = totalProb + (tonumber(entry and entry.probability) or 0)
	end
	if totalProb <= 0 then
		return nil
	end
	local scale = (totalProb > 1.5) and 100 or 1
	local yields, byID = {}, {}
	for _, entry in ipairs(results) do
		local id = entry and tonumber(entry.itemId)
		local share = (tonumber(entry and entry.probability) or 0) / scale
		local minQ = tonumber(entry and entry.minQuantity) or 1
		local maxQ = tonumber(entry and entry.maxQuantity) or minQ
		if maxQ < minQ then
			maxQ = minQ
		end
		if id and id > 0 and share > 0 then
			local avgQ = (minQ + maxQ) / 2
			local y = byID[id]
			if not y then
				y = { itemID = id, chance = 0, avg = 0, min = minQ, max = maxQ }
				byID[id] = y
				yields[#yields + 1] = y
			end
			y.chance = y.chance + share
			y.avg = y.avg + share * avgQ
			if minQ < y.min then y.min = minQ end
			if maxQ > y.max then y.max = maxQ end
		end
	end
	if #yields == 0 then
		return nil
	end
	for _, y in ipairs(yields) do
		y.avg = y.avg / y.chance
	end
	table.sort(yields, function(a, b)
		if math.abs((a.chance or 0) - (b.chance or 0)) > 1e-6 then
			return (a.chance or 0) > (b.chance or 0)
		end
		return (a.itemID or 0) < (b.itemID or 0)
	end)
	return yields
end

-- «x1-2» или «x3» для строки выхода распыления
function ns.FormatDisenchantCount(y)
	if y.min and y.max and y.min ~= y.max then
		return string.format("x%d-%d", y.min, y.max)
	end
	return string.format("x%d", y.min or math.floor((y.avg or 1) + 0.5))
end

local deBuddyCache = {}

local function GetCharEnchantingRank(ownerCharKey)
	local myKey = ns.CharKey and ns:CharKey() or nil
	if not ownerCharKey or ownerCharKey == "" or ownerCharKey == myKey then
		local p = ns.playerProfessions and ns.playerProfessions[333]
		return (p and tonumber(p.rank)) or 0
	end
	local cData = ns.realmDB and ns.realmDB.chars and ns.realmDB.chars[ownerCharKey]
	local p = cData and cData.professions and cData.professions[333]
	return (p and tonumber(p.rank)) or 0
end

local function GetMaxRealmEnchantingRank()
	local best = GetCharEnchantingRank(nil)
	local chars = ns.realmDB and ns.realmDB.chars
	if type(chars) == "table" then
		for _, cData in pairs(chars) do
			local p = type(cData) == "table" and cData.professions and cData.professions[333]
			local r = (p and tonumber(p.rank)) or 0
			if r > best then
				best = r
			end
		end
	end
	return best
end

local function CanDisenchantForOwner(bindType, reqSkill, ownerCharKey)
	local need = tonumber(reqSkill) or 1
	if GetCharEnchantingRank(ownerCharKey) >= need then
		return true
	end
	-- BoP (1) и квестовые (4) нельзя передать альту — распылить может только сам крафтер
	if bindType == 1 or bindType == 4 then
		return false
	end
	if ns.db and ns.db.options and ns.db.options.profitIncludeAlts == true then
		return GetMaxRealmEnchantingRank() >= need
	end
	return false
end

function ns:IsItemNonAuctionableBind(itemID)
	if not (itemID and itemID > 0 and C_Item and C_Item.GetItemInfo) then
		return false
	end
	if C_Item.IsItemDataCachedByID and not C_Item.IsItemDataCachedByID(itemID) then
		return false
	end
	local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(C_Item.GetItemInfo, itemID)
	return ok and (bindType == 1 or bindType == 4 or bindType == 7 or bindType == 8) or false
end

function ns:GetItemDisenchantInfo(itemID, ownerCharKey, ignoreOwnerCheck)
	if self.db and self.db.options and self.db.options.includeDisenchant == false then
		return nil
	end
	if not (itemID and itemID > 0 and C_Item and C_Item.GetItemInfo) then
		return nil
	end
	local _, itemLink, quality, iLevel, _, _, _, _, equipLoc, _, _, classID, subclassID, bindType = C_Item.GetItemInfo(itemID)
	if not quality then
		if self.RequestItemData then
			self:RequestItemData(itemID)
		end
		return nil
	end
	if not IsDisenchantableItem(itemID, quality, iLevel, equipLoc, classID, subclassID, bindType) then
		return nil
	end
	local reqSkill = DisenchantSkill(quality, iLevel)
	if not ignoreOwnerCheck and not CanDisenchantForOwner(bindType, reqSkill, ownerCharKey) then
		return nil
	end
	local yields = nil
	local deApi = _G.DisenchantBuddy and _G.DisenchantBuddy.API and _G.DisenchantBuddy.API.v1
	if deApi and type(deApi.GetDisenchantResults) == "function" then
		local cachedDe = deBuddyCache[itemID]
		if cachedDe ~= nil then
			if cachedDe == false then
				return nil
			end
			yields = cachedDe
		else
			local ok, dbResults = pcall(deApi.GetDisenchantResults, ADDON_NAME, itemLink or itemID)
			if ok then
				yields = ConvertDisenchantBuddyResults(dbResults)
				deBuddyCache[itemID] = yields or false
				if not yields then
					return nil
				end
			end
		end
	end
	if not yields then
		local row = DisenchantRow(classID, quality, iLevel)
		if not row then
			return nil
		end
		yields = DisenchantYields(row)
	end

	local expectedGross = 0
	local pricedAny = false
	for _, y in ipairs(yields) do
		local p = self:GetAuctionPrice(y.itemID)
		if p and p > 0 then
			expectedGross = expectedGross + (p * y.chance * y.avg)
			pricedAny = true
		end
	end
	if not pricedAny then
		return nil, yields, reqSkill
	end
	local cut = self.GetActiveAuctionCut and self:GetActiveAuctionCut() or AUCTION_CUT
	local expectedNet = math.floor(expectedGross * (1 - cut) + 0.5)
	return expectedNet, yields, reqSkill
end

function ns:GetPriceRevision()
	return priceRev
end

function ns:InvalidatePrices(noRefresh, keepAuctionPrices)
	priceRev = priceRev + 1
	wipe(reagentPriceCache)
	wipe(recipeEconomyCache)
	if not keepAuctionPrices then
		wipe(auctionPriceCache)
		auctionPriceCacheAt = 0
	end
	if self.NotifyModules then
		self:NotifyModules("OnPricesInvalidated", noRefresh)
	end
	if not noRefresh and self.RefreshVisibleUI then
		self:RefreshVisibleUI()
	end
end

function ns:IsVendorItem(itemID)
	if not itemID then
		return false
	end
	if self.VendorPrices and self.VendorPrices[itemID] then
		return true
	end
	if self.db and self.db.vendorPrices and self.db.vendorPrices[itemID] then
		return true
	end
	return false
end

function ns:GetVendorPrice(itemID)
	if not itemID then
		return nil
	end
	if self.db and self.db.vendorPrices and self.db.vendorPrices[itemID] then
		return self.db.vendorPrices[itemID]
	end
	if self.VendorPrices and self.VendorPrices[itemID] then
		return self.VendorPrices[itemID]
	end
	return nil
end

function ns:GetItemSellPrice(itemID)
	if not itemID or itemID <= 0 then
		return 0
	end
	local sell = select(11, C_Item.GetItemInfo(itemID))
	if type(sell) == "number" and sell >= 0 then
		if sell > 0 and self.db then
			self.db.sellPrices = self.db.sellPrices or {}
			self.db.sellPrices[itemID] = sell
		end
		return sell
	end
	if self.RequestItemData then
		self:RequestItemData(itemID)
	end
	return (self.db and self.db.sellPrices and self.db.sellPrices[itemID]) or 0
end

local AUCTIONATOR_DAY_0_FALLBACK = 1577836800 -- 2020-01-01 00:00:00 UTC
local NATIVE_PRICE_MAX_AGE = 30 * 86400
local NATIVE_HISTORY_KEEP_DAYS = 28

local function GetNativePriceEntry(mdb, itemID)
	local tbl = mdb and mdb.ahPrices
	local e = tbl and tbl[itemID]
	if type(e) == "table" and type(e.p) == "number" and e.p > 0 then
		local now = time and time() or 0
		local ts = tonumber(e.ts) or 0
		local age = (now > 0 and ts > 0) and math.max(0, math.floor((now - ts) / 86400)) or 0
		return e.p, age, ts
	end
	return nil, nil, 0
end

-- Возвращает: copper, source ("tradeflow" | "auctionator" | "tsm" | "neutral"), ageDays
function ns:GetAuctionPrice(itemID, ignoreNeutral)
	if not itemID or itemID <= 0 then
		return nil, nil, nil
	end
	local nowT = GetTime and GetTime() or 0
	if nowT > 0 and auctionPriceCacheAt > 0 and (nowT - auctionPriceCacheAt) > AUCTION_PRICE_CACHE_TTL then
		wipe(auctionPriceCache)
		auctionPriceCacheAt = nowT
	elseif auctionPriceCacheAt == 0 then
		auctionPriceCacheAt = nowT
	end
	local cacheKey = ignoreNeutral and -itemID or itemID
	local cached = auctionPriceCache[cacheKey]
	if cached ~= nil then
		if cached == false then
			return nil, nil, nil
		end
		return cached[1], cached[2], cached[3]
	end
	local function Store(p, src, age)
		if p then
			auctionPriceCache[cacheKey] = { p, src, age }
		else
			auctionPriceCache[cacheKey] = false
		end
		return p, src, age
	end
	if not ignoreNeutral and self.IsNeutralMarketActive and self:IsNeutralMarketActive() then
		local mdb = self.GetMarketDB and self:GetMarketDB()
		local np, nage = GetNativePriceEntry(mdb, itemID)
		if np then
			return Store(np, "neutral", nage)
		end
		local s = mdb and mdb.ahStock and mdb.ahStock[itemID]
		if s and type(s.price) == "number" and s.price > 0 then
			local now = time and time() or 0
			local age = (now > 0 and s.ts and s.ts > 0) and math.max(0, math.floor((now - s.ts) / 86400)) or 0
			return Store(s.price, "neutral", age)
		end
		return Store(nil, nil, nil)
	end
	local nativeP, nativeAge = GetNativePriceEntry(self.realmDB, itemID)
	local atrP, atrAge = nil, nil
	local api = Auctionator and Auctionator.API and Auctionator.API.v1
	if api and api.GetAuctionPriceByItemID then
		local ok, price = pcall(api.GetAuctionPriceByItemID, ADDON_NAME, itemID)
		if ok and type(price) == "number" and price > 0 then
			atrP = price
			if api.GetAuctionAgeByItemID then
				local okAge, d = pcall(api.GetAuctionAgeByItemID, ADDON_NAME, itemID)
				if okAge and type(d) == "number" then
					atrAge = d
				end
			end
		end
	end
	if nativeP then
		if not atrP or (atrAge == nil) or ((nativeAge or 0) <= atrAge) then
			return Store(nativeP, "tradeflow", nativeAge)
		end
	end
	if atrP then
		return Store(atrP, "auctionator", atrAge)
	end
	if TSM_API and TSM_API.GetCustomPriceValue then
		local ok, val = pcall(TSM_API.GetCustomPriceValue, "first(DBRecent, DBMinBuyout, DBMarket)", "i:" .. itemID)
		if ok and type(val) == "number" and val > 0 then
			return Store(val, "tsm", nil)
		end
	end
	return Store(nil, nil, nil)
end

-- Возвращает: fee (медь), reqSkill (требуемый навык у тренера), isTrainerRecipe
function ns:GetTrainerFee(recipeID)
	if not recipeID then
		return nil, nil, false
	end
	if self.db and self.db.trainerFees and self.db.trainerFees[recipeID] then
		local t = self.db.trainerFees[recipeID]
		return t[1], t[2], true
	end
	if self.TrainerFees and self.TrainerFees[recipeID] then
		local t = self.TrainerFees[recipeID]
		return t[1], t[2], true
	end
	return nil, nil, false
end

-- Определяет лучшую цену 1 шт. реагента и источник: "vendor", "craft", "ah", "unknown"
function ns:GetReagentBestPrice(itemID, visiting)
	if not itemID or itemID <= 0 then
		return nil, "unknown", nil
	end
	local isRoot = (visiting == nil)
	if isRoot and reagentPriceCache[itemID] then
		local c = reagentPriceCache[itemID]
		return c[1], c[2], c[3]
	end
	visiting = visiting or {}

	local vendorPrice = self:GetVendorPrice(itemID)
	if vendorPrice then
		return vendorPrice, "vendor", nil
	end

	local ahPrice = self:GetAuctionPrice(itemID)
	local bestPrice = ahPrice
	local bestSource = ahPrice and "ah" or "unknown"
	local bestRecipeID = nil

	-- Проверяем, нельзя ли скрафтить этот промежуточный реагент дешевле своей профессией
	if not visiting[itemID] then
		local producers = self.ItemProducedBy and self.ItemProducedBy[itemID]
		if producers and #producers > 0 then
			visiting[itemID] = true
			for _, childRecipeID in ipairs(producers) do
				if self:IsRecipeLearned(childRecipeID) then
					local rec = self:GetRecipeRecord(childRecipeID)
					if rec and #rec.reagents > 0 and (rec.numMade or 1) > 0 then
						local totalSub = 0
						local okAll = true
						for _, r in ipairs(rec.reagents) do
							local subP = self:GetReagentBestPrice(r.itemID, visiting)
							if not subP then
								okAll = false
								break
							end
							totalSub = totalSub + subP * r.quantity
						end
						if okAll then
							local unitCraft = math.floor(totalSub / rec.numMade + 0.5)
							if not bestPrice or unitCraft < bestPrice then
								bestPrice = unitCraft
								bestSource = "craft"
								bestRecipeID = childRecipeID
							end
						end
					end
				end
			end
			visiting[itemID] = nil
		end
	end

	if isRoot then
		reagentPriceCache[itemID] = { bestPrice, bestSource, bestRecipeID }
	end
	return bestPrice, bestSource, bestRecipeID
end

-- Выручка, которую вычитаем из цены за +1 навык и в калькуляторе прокачки (alts — 6-е значение
-- GetRecipeEconomy): при «Продажа торговцу» — только торговец или распыление; при снятой галке —
-- лучший из всех доступных каналов (торговец, аукцион -5%, распыление).
function ns.GetSkillUpReturn(alts, deductVendor)
	if not alts then
		return 0, nil
	end
	local best = 0
	local bestSrc = nil
	local vendor = alts.vendor or 0
	if vendor > best then
		best = vendor
		bestSrc = "vendor"
	end
	if not deductVendor then
		local ah = alts.ah or 0
		if ah > best then
			best = ah
			bestSrc = "ah"
		end
	end
	local de = alts.disenchant or 0
	if de > best then
		best = de
		bestSrc = "disenchant"
	end
	return best, bestSrc
end

local OUTPUT_SOURCES = { "vendor", "ah", "disenchant" }
ns.OUTPUT_SOURCES = OUTPUT_SOURCES

-- Экономика рецепта: craftCost, outputValue, netProfit, reagentBreakdown, outputSource,
-- alts — выручка по каждому источнику { vendor, ah, disenchant } (только те, что есть)
function ns:GetRecipeEconomy(recipeID, ownerCharKey)
	local cacheKey = (ownerCharKey and ownerCharKey ~= "") and (tostring(recipeID) .. ":" .. ownerCharKey) or recipeID
	local cached = recipeEconomyCache[cacheKey]
	if cached then
		return cached[1], cached[2], cached[3], cached[4], cached[5], cached[6]
	end
	local rec = self:GetRecipeRecord(recipeID)
	if not rec or #rec.reagents == 0 then
		return nil, nil, nil, {}
	end

	local totalCost = 0
	local allPriced = true
	local breakdown = {}

	for _, r in ipairs(rec.reagents) do
		local unitPrice, source, subRecipeID = self:GetReagentBestPrice(r.itemID)
		local lineCost = unitPrice and (unitPrice * r.quantity) or nil
		if lineCost then
			totalCost = totalCost + lineCost
		else
			allPriced = false
		end
		breakdown[#breakdown + 1] = {
			itemID = r.itemID,
			quantity = r.quantity,
			unitPrice = unitPrice,
			lineCost = lineCost,
			source = source,
			subRecipeID = subRecipeID,
		}
	end

	local craftCost = allPriced and totalCost or nil
	local outputValue = nil
	local outputSource = nil
	local alts = {}

	if rec.outputItemID and rec.outputItemID > 0 then
		local numMade = rec.numMade or 1
		-- «Продажа торговцу»: вещь не перепродаём на аукционе, остаются торговец и распыление
		local vendorOnly = self.db and self.db.options and self.db.options.deductVendorInRoute == true
		local vendorSell = self:GetItemSellPrice(rec.outputItemID) * numMade
		if vendorSell > 0 then
			alts.vendor = vendorSell
		end
		if not vendorOnly and not self:IsItemNonAuctionableBind(rec.outputItemID) then
			local ahUnit = self:GetAuctionPrice(rec.outputItemID)
			if ahUnit and ahUnit > 0 then
				local cut = self.GetActiveAuctionCut and self:GetActiveAuctionCut() or AUCTION_CUT
				alts.ah = math.floor(ahUnit * numMade * (1 - cut) + 0.5)
			end
		end
		local deNet = self:GetItemDisenchantInfo(rec.outputItemID, ownerCharKey)
		if deNet then
			alts.disenchant = math.floor(deNet * numMade + 0.5)
		end
		-- лучшее из доступного; при равенстве — торговец, потом аукцион, потом распыление
		for _, src in ipairs(OUTPUT_SOURCES) do
			local v = alts[src]
			if v and v > (outputValue or 0) then
				outputValue = v
				outputSource = src
			end
		end
	end

	local netProfit = (craftCost and outputValue) and (outputValue - craftCost) or nil
	recipeEconomyCache[cacheKey] = { craftCost, outputValue, netProfit, breakdown, outputSource, alts }
	return craftCost, outputValue, netProfit, breakdown, outputSource, alts
end

local MAX_AH_TIERS = 25
local AH_STOCK_MAX_AGE = 7 * 86400
local trackedAhItems = nil

local function EnsureTrackedAhItems()
	if trackedAhItems then
		return trackedAhItems
	end
	trackedAhItems = {}
	for _, rec in pairs(ns.RecipeData or {}) do
		if rec.reagents then
			for _, r in ipairs(rec.reagents) do
				if r.itemID then
					trackedAhItems[r.itemID] = true
				end
			end
		end
		if type(rec.output) == "table" and rec.output.itemID then
			trackedAhItems[rec.output.itemID] = true
		end
	end
	for _, sc in pairs(ns.RecipeScrolls or {}) do
		if sc and sc[1] then
			trackedAhItems[sc[1]] = true
		end
	end
	for itemID in pairs(ns.DisenchantMatIDs or {}) do
		trackedAhItems[itemID] = true
	end
	return trackedAhItems
end

local function IsDemandWatched(itemID, marketDB)
	if marketDB and type(marketDB.demandWatch) == "table" and type(marketDB.demandWatch[itemID]) == "table" then
		return true
	end
	local curMdb = ns.GetMarketDB and ns:GetMarketDB()
	if curMdb and curMdb ~= marketDB and type(curMdb.demandWatch) == "table" and type(curMdb.demandWatch[itemID]) == "table" then
		return true
	end
	return false
end

local function IsTrackedAhItem(itemID, marketDB)
	if not (itemID and itemID > 0) then
		return false
	end
	local map = EnsureTrackedAhItems()
	if map[itemID] or (ns.ItemProducedBy and ns.ItemProducedBy[itemID]) then
		return true
	end
	if IsDemandWatched(itemID, marketDB) then
		return true
	end
	local snipes = ns.GetSnipeTargets and ns:GetSnipeTargets()
	return snipes ~= nil and snipes[itemID] ~= nil
end

local function PruneStockTable(stock, now, ownerDB)
	if type(stock) ~= "table" then
		return
	end
	for itemID, entry in pairs(stock) do
		local stale = now > 0 and entry and entry.ts and (now - entry.ts) > AH_STOCK_MAX_AGE
		if stale or not IsTrackedAhItem(itemID, ownerDB) then
			stock[itemID] = nil
		elseif type(entry) == "table" then
			if entry.isAggregate then
				entry.tiers = nil
				if entry.qty == entry.total then
					entry.qty = nil
				end
			else
				entry.isAggregate = nil
			end
		end
	end
end

local function PruneNativePriceDB(rDB, now)
	if type(rDB) ~= "table" then
		return
	end
	if type(rDB.ahPrices) == "table" and now > 0 then
		for id, entry in pairs(rDB.ahPrices) do
			if type(entry) ~= "table" or not entry.p or entry.p <= 0
				or (entry.ts and entry.ts > 0 and (now - entry.ts) > NATIVE_PRICE_MAX_AGE)
			then
				rDB.ahPrices[id] = nil
			end
		end
	end
	if type(rDB.priceHistory) == "table" and now > AUCTIONATOR_DAY_0_FALLBACK then
		local minKeepDay = math.floor((now - AUCTIONATOR_DAY_0_FALLBACK) / 86400) - NATIVE_HISTORY_KEEP_DAYS
		for id, days in pairs(rDB.priceHistory) do
			if type(days) ~= "table" then
				rDB.priceHistory[id] = nil
			else
				for dNum in pairs(days) do
					if type(dNum) ~= "number" or dNum < minKeepDay then
						days[dNum] = nil
					end
				end
				if next(days) == nil then
					rDB.priceHistory[id] = nil
				end
			end
		end
	end
end

local function PruneAuctionStock()
	local now = time and time() or 0
	if ns.db and type(ns.db.realms) == "table" then
		for _, rDB in pairs(ns.db.realms) do
			if type(rDB) == "table" then
				PruneStockTable(rDB.ahStock, now, rDB)
				PruneNativePriceDB(rDB, now)
				if type(rDB.neutral) == "table" then
					PruneStockTable(rDB.neutral.ahStock, now, rDB.neutral)
					PruneNativePriceDB(rDB.neutral, now)
				end
			end
		end
	elseif ns.realmDB then
		PruneStockTable(ns.realmDB.ahStock, now, ns.realmDB)
		PruneNativePriceDB(ns.realmDB, now)
	end
	if ns.db and type(ns.db.sellPrices) == "table" then
		for id, price in pairs(ns.db.sellPrices) do
			if not price or price <= 0 then
				ns.db.sellPrices[id] = nil
			end
		end
	end
end

local pendingPriceInvalidation = false
local function SchedulePriceInvalidation()
	if pendingPriceInvalidation then
		return
	end
	if C_Timer and C_Timer.After then
		pendingPriceInvalidation = true
		C_Timer.After(0.15, function()
			pendingPriceInvalidation = false
			ns:InvalidatePrices()
		end)
	else
		ns:InvalidatePrices()
	end
end

function ns:SchedulePriceInvalidation()
	SchedulePriceInvalidation()
end

local function BuildAuctionTiers(qtyByPrice)
	local prices = {}
	local total = 0
	for p, q in pairs(qtyByPrice) do
		if p > 0 and q > 0 then
			prices[#prices + 1] = p
			total = total + q
		end
	end
	if #prices == 0 then
		return nil, nil, 0, 0
	end
	table.sort(prices)
	local tiers = {}
	local count = math.min(#prices, MAX_AH_TIERS)
	for i = 1, count do
		local p = prices[i]
		tiers[i] = { p, qtyByPrice[p] }
	end
	return tiers, tiers[1][1], tiers[1][2], total
end

local MAX_TIME_SLOT_ITEMS = 400
local TIME_SLOT_SAMPLE_COOLDOWN = 1800 -- не чаще раза в 30 мин на предмет/слот
local lastTimeSlotSampleAt = {}

local function GetCurrentTimeSlot()
	local h = tonumber(date and date("%H")) or 12
	if h < 6 then
		return 1 -- Ночь (00-06)
	elseif h < 12 then
		return 2 -- Утро (06-12)
	elseif h < 18 then
		return 3 -- День (12-18)
	end
	return 4 -- Вечер (18-24)
end

local function RecordPriceTimeSlot(itemID, minPrice, now)
	local mdb = ns.GetLiveAuctionMarketDB and ns:GetLiveAuctionMarketDB() or ns.realmDB
	if not (mdb and not mdb.isTempNeutral and itemID and itemID > 0 and minPrice and minPrice > 0) then
		return
	end
	local isCraftedOut = ns.ItemProducedBy and ns.ItemProducedBy[itemID]
	local snipes = ns.GetSnipeTargets and ns:GetSnipeTargets()
	if not isCraftedOut and not (snipes and snipes[itemID]) and not IsDemandWatched(itemID, mdb) then
		return
	end
	local slotIdx = GetCurrentTimeSlot()
	local marketTag = (mdb == ns.realmDB) and "F:" or "N:"
	local dedupKey = marketTag .. itemID .. ":" .. slotIdx
	local tNow = (now and now > 0) and now or (time and time() or 0)
	if tNow > 0 and (tNow - (lastTimeSlotSampleAt[dedupKey] or 0)) < TIME_SLOT_SAMPLE_COOLDOWN then
		return
	end
	lastTimeSlotSampleAt[dedupKey] = tNow

	mdb.priceTimeSlots = mdb.priceTimeSlots or {}
	local db = mdb.priceTimeSlots
	local entry = db[itemID]
	if not entry then
		-- Ограничиваем размер таблицы, чтобы не раздувать SavedVariables
		local cnt = 0
		local oldestID, oldestTs = nil, math.huge
		for id, rec in pairs(db) do
			cnt = cnt + 1
			local ts = (type(rec) == "table" and tonumber(rec.ts)) or 0
			if ts < oldestTs then
				oldestTs = ts
				oldestID = id
			end
		end
		if cnt >= MAX_TIME_SLOT_ITEMS and oldestID then
			db[oldestID] = nil
		end
		entry = { ts = tNow }
		db[itemID] = entry
	end
	entry.ts = tNow
	local bucket = entry[slotIdx]
	if type(bucket) ~= "table" then
		entry[slotIdx] = { avg = minPrice, n = 1 }
	else
		local n = math.min(50, (tonumber(bucket.n) or 0) + 1)
		local prevAvg = tonumber(bucket.avg) or minPrice
		bucket.n = n
		bucket.avg = math.max(1, math.floor(prevAvg * 0.75 + minPrice * 0.25 + 0.5))
	end
end

local function GetAuctionatorRawRecord(itemID)
	if not (itemID and itemID > 0) then
		return nil
	end
	local key = tostring(itemID)
	local atrDb = Auctionator and Auctionator.Database
	if atrDb and type(atrDb.db) == "table" then
		if type(atrDb.db[key]) == "table" then
			return atrDb.db[key]
		end
		if type(atrDb.db[itemID]) == "table" then
			return atrDb.db[itemID]
		end
	end
	if type(_G.AUCTIONATOR_PRICE_DATABASE) == "table" then
		local realmName = (atrDb and atrDb.realm)
			or (GetNormalizedRealmName and GetNormalizedRealmName())
			or (GetRealmName and GetRealmName())
		local rDb = realmName and _G.AUCTIONATOR_PRICE_DATABASE[realmName]
		if type(rDb) == "table" then
			return rDb[key] or rDb[itemID]
		end
	end
	return nil
end

function ns:GetItemPriceHistory(itemID, maxDays)
	maxDays = maxDays or 21
	local points = {}
	if not (itemID and itemID > 0) then
		return points
	end
	local day0 = (Auctionator and Auctionator.Constants and tonumber(Auctionator.Constants.SCAN_DAY_0))
		or AUCTIONATOR_DAY_0_FALLBACK
	local byDay = {}
	local isNeutral = self.IsNeutralMarketActive and self:IsNeutralMarketActive()
	local mdb = self.GetMarketDB and self:GetMarketDB() or self.realmDB

	-- 1. Опциональный бэкфилл из Auctionator (только для фракционного АХ)
	local rec = (not isNeutral) and GetAuctionatorRawRecord(itemID) or nil
	if type(rec) == "table" and type(rec.h) == "table" then
		for rawDay, rawHigh in pairs(rec.h) do
			local dNum = tonumber(rawDay)
			local highP = tonumber(rawHigh)
			if dNum and highP and highP > 0 then
				local lowP = (type(rec.l) == "table" and tonumber(rec.l[rawDay] or rec.l[dNum])) or nil
				local minP = (lowP and lowP > 0 and lowP < highP) and lowP or highP
				local maxP = (lowP and lowP > highP) and lowP or highP
				local vol = (type(rec.a) == "table" and tonumber(rec.a[rawDay] or rec.a[dNum])) or 0
				local ts = day0 + dNum * 86400 + 43200 -- полдень, чтобы не плыл день недели по TZ
				byDay[dNum] = {
					day = dNum,
					ts = ts,
					label = (date and date("%d.%m", ts)) or tostring(dNum),
					wday = tonumber(date and date("%w", ts)) or 0,
					minPrice = minP,
					maxPrice = maxP,
					volume = vol,
				}
			end
		end
	end

	-- 2. Собственная 21-дневная история TradeFlow (работает без Auctionator и на нейтральном АХ!)
	local nativeDays = mdb and type(mdb.priceHistory) == "table" and mdb.priceHistory[itemID]
	if type(nativeDays) == "table" then
		for rawDay, entry in pairs(nativeDays) do
			local dNum = tonumber(rawDay)
			if dNum and type(entry) == "table" then
				local minP = tonumber(entry[1])
				local maxP = tonumber(entry[2]) or minP
				local vol = tonumber(entry[3]) or 0
				if minP and minP > 0 then
					if maxP < minP then
						maxP = minP
					end
					local ts = AUCTIONATOR_DAY_0_FALLBACK + dNum * 86400 + 43200
					local ex = byDay[dNum]
					if not ex then
						byDay[dNum] = {
							day = dNum,
							ts = ts,
							label = (date and date("%d.%m", ts)) or tostring(dNum),
							wday = tonumber(date and date("%w", ts)) or 0,
							minPrice = minP,
							maxPrice = maxP,
							volume = vol,
						}
					else
						if minP < ex.minPrice then ex.minPrice = minP end
						if maxP > ex.maxPrice then ex.maxPrice = maxP end
						if vol > (ex.volume or 0) then ex.volume = vol end
					end
				end
			end
		end
	end
	local curP = self:GetAuctionPrice(itemID)
	local now = time and time() or 0
	if curP and curP > 0 and now > day0 then
		local todayNum = math.floor((now - day0) / 86400)
		local existing = byDay[todayNum]
		if not existing then
			byDay[todayNum] = {
				day = todayNum,
				ts = now,
				label = (date and date("%d.%m", now)) or tostring(todayNum),
				wday = tonumber(date and date("%w", now)) or 0,
				minPrice = curP,
				maxPrice = curP,
				volume = 0,
				isToday = true,
			}
		else
			existing.isToday = true
			if curP < existing.minPrice then
				existing.minPrice = curP
			end
			if curP > existing.maxPrice then
				existing.maxPrice = curP
			end
		end
	end
	for _, pt in pairs(byDay) do
		points[#points + 1] = pt
	end
	table.sort(points, function(a, b)
		return (a.day or 0) < (b.day or 0)
	end)
	if #points > maxDays then
		local trimmed = {}
		for i = #points - maxDays + 1, #points do
			trimmed[#trimmed + 1] = points[i]
		end
		points = trimmed
	end
	return points
end

function ns:GetItemPriceAnalysis(itemID, craftCost)
	local points = self:GetItemPriceHistory(itemID, 21)
	local currentPrice = self:GetAuctionPrice(itemID)
	if (not currentPrice or currentPrice <= 0) and #points > 0 then
		currentPrice = points[#points].minPrice
	end
	local sumP, minP, maxP = 0, nil, nil
	local wdaySum, wdayCnt = {}, {}
	local sortedP = {}
	for _, pt in ipairs(points) do
		local p = pt.minPrice or 0
		sortedP[#sortedP + 1] = p
		if not minP or p < minP then minP = p end
		if not maxP or p > maxP then maxP = p end
	end

	local lowCap, highCap = nil, nil
	local nPts = #sortedP
	if nPts >= 4 then
		table.sort(sortedP)
		local med
		if nPts % 2 == 1 then
			med = sortedP[(nPts + 1) / 2]
		else
			med = (sortedP[nPts / 2] + sortedP[nPts / 2 + 1]) / 2
		end
		local q1 = sortedP[math.ceil((nPts - 1) * 0.25) + 1]
		local q3 = sortedP[math.floor((nPts - 1) * 0.75) + 1]
		local iqr = math.max(q3 - q1, med * 0.08)
		lowCap = math.max(1, q1 - 1.5 * iqr)
		highCap = q3 + 1.5 * iqr
		if highCap < lowCap then
			lowCap, highCap = math.max(1, med * 0.75), med * 1.25
		end
	end

	for i, pt in ipairs(points) do
		local p = pt.minPrice or 0
		if lowCap and highCap then
			local prevP = points[i - 1] and points[i - 1].minPrice
			local nextP = points[i + 1] and points[i + 1].minPrice
			if prevP and nextP and prevP > 0 and nextP > 0 then
				local neighborAvg = (prevP + nextP) / 2
				local neighborMax = math.max(prevP, nextP)
				local neighborMin = math.min(prevP, nextP)
				if p > neighborMax * 1.25 and p > highCap then
					p = math.min(highCap, neighborAvg * 1.10)
				elseif p < neighborMin * 0.75 and p < lowCap then
					p = math.max(lowCap, neighborAvg * 0.90)
				end
			end
			p = math.max(lowCap, math.min(highCap, p))
		end
		sumP = sumP + p
		local wd = pt.wday
		if wd ~= nil then
			wdaySum[wd] = (wdaySum[wd] or 0) + p
			wdayCnt[wd] = (wdayCnt[wd] or 0) + 1
		end
	end
	local avgPrice = (#points > 0) and math.floor(sumP / #points + 0.5) or currentPrice
	local diffPct = (currentPrice and avgPrice and avgPrice > 0)
		and math.floor((currentPrice - avgPrice) / avgPrice * 100 + 0.5) or 0
	local signal = "normal"
	if #points >= 2 then
		if diffPct >= 10 then
			signal = "sell_now"
		elseif diffPct <= -10 then
			signal = "hold"
		end
	end

	-- Лучший/худший день недели (если есть хотя бы 5 дней и >= 2 разных дней недели)
	local distinctWdays = 0
	local bestWday, bestWdayAvg, worstWday, worstWdayAvg = nil, nil, nil, nil
	for wd, s in pairs(wdaySum) do
		local c = wdayCnt[wd] or 0
		if c > 0 then
			distinctWdays = distinctWdays + 1
			local a = s / c
			if not bestWdayAvg or a > bestWdayAvg then
				bestWday, bestWdayAvg = wd, a
			end
			if not worstWdayAvg or a < worstWdayAvg then
				worstWday, worstWdayAvg = wd, a
			end
		end
	end
	local bestWdayPct, worstWdayPct = nil, nil
	if #points >= 5 and distinctWdays >= 2 and avgPrice and avgPrice > 0 then
		bestWdayPct = math.floor((bestWdayAvg - avgPrice) / avgPrice * 100 + 0.5)
		worstWdayPct = math.floor((worstWdayAvg - avgPrice) / avgPrice * 100 + 0.5)
	else
		bestWday, worstWday = nil, nil
	end

	-- Лучший слот времени суток из 4-слотовой статистики TradeFlow
	local mdb = self.GetMarketDB and self:GetMarketDB() or self.realmDB
	local slotEntry = mdb and mdb.priceTimeSlots and mdb.priceTimeSlots[itemID]
	local slotCount, slotSum = 0, 0
	local bestSlot, bestSlotAvg, worstSlot, worstSlotAvg = nil, nil, nil, nil
	if type(slotEntry) == "table" then
		for idx = 1, 4 do
			local b = slotEntry[idx]
			if type(b) == "table" and (tonumber(b.n) or 0) > 0 and (tonumber(b.avg) or 0) > 0 then
				slotCount = slotCount + 1
				slotSum = slotSum + b.avg
				if not bestSlotAvg or b.avg > bestSlotAvg then
					bestSlot, bestSlotAvg = idx, b.avg
				end
				if not worstSlotAvg or b.avg < worstSlotAvg then
					worstSlot, worstSlotAvg = idx, b.avg
				end
			end
		end
	end
	local bestSlotPct = nil
	if slotCount >= 2 and slotSum > 0 then
		local meanSlot = slotSum / slotCount
		bestSlotPct = math.floor((bestSlotAvg - meanSlot) / meanSlot * 100 + 0.5)
	else
		bestSlot, worstSlot = nil, nil
	end

	return {
		itemID = itemID,
		points = points,
		currentPrice = currentPrice,
		avgPrice = avgPrice,
		minPrice = minP,
		maxPrice = maxP,
		craftCost = craftCost,
		diffPct = diffPct,
		signal = signal,
		bestWday = bestWday,
		bestWdayPct = bestWdayPct,
		worstWday = worstWday,
		worstWdayPct = worstWdayPct,
		slotCount = slotCount,
		bestSlot = bestSlot,
		bestSlotPct = bestSlotPct,
		worstSlot = worstSlot,
	}
end

local function RecordNativePricePoint(mdb, itemID, minPrice, totalQty, now, recordHistory)
	if not (mdb and not mdb.isTempNeutral and itemID and itemID > 0 and minPrice and minPrice > 0) then
		return
	end
	local curTs = (now and now > 0) and now or (time and time() or 0)
	mdb.ahPrices = mdb.ahPrices or {}
	local slot = mdb.ahPrices[itemID]
	if type(slot) ~= "table" then
		slot = {}
		mdb.ahPrices[itemID] = slot
	end
	slot.p = minPrice
	slot.ts = curTs
	slot.q = (totalQty and totalQty > 0) and totalQty or nil

	if recordHistory ~= false and curTs > AUCTIONATOR_DAY_0_FALLBACK then
		mdb.priceHistory = mdb.priceHistory or {}
		local days = mdb.priceHistory[itemID]
		if type(days) ~= "table" then
			days = {}
			mdb.priceHistory[itemID] = days
		end
		local todayNum = math.floor((curTs - AUCTIONATOR_DAY_0_FALLBACK) / 86400)
		local d = days[todayNum]
		if type(d) ~= "table" then
			days[todayNum] = { minPrice, minPrice, totalQty or 0 }
		else
			if minPrice < (d[1] or minPrice) then d[1] = minPrice end
			if minPrice > (d[2] or 0) then d[2] = minPrice end
			if (totalQty or 0) > (d[3] or 0) then d[3] = totalQty or 0 end
		end
	end
end

-- Массовая запись результатов встроенного скана АХ в выбранную базу (фракционная или нейтральная)
function ns:RecordScannedPrices(resultsByItem, targetDB, now, isFullScan)
	local mdb = targetDB or (self.GetLiveAuctionMarketDB and self:GetLiveAuctionMarketDB()) or self.realmDB
	if not (mdb and type(resultsByItem) == "table") then
		return 0
	end
	local curTs = (now and now > 0) and now or (time and time() or 0)
	local isTemp = (mdb.isTempNeutral == true)
	local count = 0
	for itemID, info in pairs(resultsByItem) do
		local minP = type(info) == "table" and tonumber(info.price) or tonumber(info)
		local qty = type(info) == "table" and tonumber(info.qty) or 0
		if type(itemID) == "number" and itemID > 0 and minP and minP > 0 then
			count = count + 1
			local tracked = IsTrackedAhItem(itemID, mdb)
			if not isTemp then
				-- В ahPrices пишем всё, а 21-дневную историю держим только для крафта/реагентов/целей (без раздувания БД)
				RecordNativePricePoint(mdb, itemID, minP, qty, curTs, tracked)
			end
			if tracked then
				mdb.ahStock = mdb.ahStock or {}
				local prev = mdb.ahStock[itemID]
				local keepDetailed = prev and not prev.isAggregate and prev.tiers and #prev.tiers >= 1 and (curTs - (prev.ts or 0)) <= 120
				if not keepDetailed then
					mdb.ahStock[itemID] = {
						price = minP,
						total = qty or 0,
						isAggregate = true,
						ts = curTs,
					}
				end
				if not isTemp then
					RecordPriceTimeSlot(itemID, minP, curTs)
				end
			end
		end
	end
	if not isTemp and count > 0 then
		mdb.lastScanTs = curTs
		mdb.lastScanCount = count
		if isFullScan then
			mdb.lastFullScanTs = curTs
		end
	end
	self:InvalidatePrices()
	return count
end

function ns:GetNativePriceStats(targetDB)
	local mdb = targetDB or (self.GetLiveAuctionMarketDB and self:GetLiveAuctionMarketDB()) or self.realmDB
	if not mdb then
		return 0, 0, 0
	end
	local total = 0
	if type(mdb.ahPrices) == "table" then
		for _ in pairs(mdb.ahPrices) do
			total = total + 1
		end
	end
	return total, tonumber(mdb.lastScanTs) or 0, tonumber(mdb.lastFullScanTs) or 0
end

local function RecordAuctionStock(itemID, minPrice, qtyAtMin, totalQty, tiers, isAggregate)
	local mdb = ns.GetLiveAuctionMarketDB and ns:GetLiveAuctionMarketDB() or ns.realmDB
	if not (mdb and itemID and itemID > 0 and minPrice and minPrice > 0) then
		return
	end
	if not IsTrackedAhItem(itemID, mdb) then
		return
	end
	mdb.ahStock = mdb.ahStock or {}
	local slot = mdb.ahStock[itemID]
	if not slot then
		slot = {}
		mdb.ahStock[itemID] = slot
	end
	local now = time and time() or 0
	local tot = totalQty or qtyAtMin or 0
	local qMin = qtyAtMin or tot
	slot.price = minPrice
	slot.total = tot
	if isAggregate then
		slot.isAggregate = true
		slot.tiers = nil
		slot.qty = (qMin ~= tot) and qMin or nil
	else
		slot.isAggregate = nil
		slot.tiers = tiers
		slot.qty = qMin
	end
	slot.ts = now
	RecordNativePricePoint(mdb, itemID, minPrice, tot, now, true)
	RecordPriceTimeSlot(itemID, minPrice, now)
	local snipes = ns.GetSnipeTargets and ns:GetSnipeTargets()
	if snipes and snipes[itemID] and ns.NotifyModules then
		ns:NotifyModules("OnAuctionStockUpdated", itemID)
	end
end

function ns:GetAuctionSeenQty(itemID, expectedPrice)
	local mdb = self.GetMarketDB and self:GetMarketDB() or self.realmDB
	local stock = mdb and mdb.ahStock and mdb.ahStock[itemID]
	if not stock then
		return nil, nil, false
	end
	local tot = stock.total or stock.qty or 0
	if expectedPrice and stock.price and math.abs(stock.price - expectedPrice) <= math.max(1, expectedPrice * 0.02) then
		return stock.qty or tot, tot, true
	end
	return tot, tot, false
end

-- Расчёт стоимости покупки needQty единиц с аукциона с учётом уже выкупленных в маршруте boughtOffset единиц и ценовых уровней
function ns:EvalAuctionBuyCost(itemID, boughtOffset, needQty, fallbackPrice)
	local n = needQty or 0
	if n <= 0 then
		return 0, 0
	end
	local fb = fallbackPrice or 0
	local mdb = self.GetMarketDB and self:GetMarketDB() or self.realmDB
	local stock = mdb and mdb.ahStock and mdb.ahStock[itemID]
	if not stock then
		return n * fb, 0
	end
	local tiers = (stock.tiers and #stock.tiers > 0 and stock.tiers)
		or (stock.price and { { stock.price, stock.total or stock.qty or 0 } })
	if not tiers or #tiers == 0 then
		return n * fb, 0
	end
	local skip = boughtOffset or 0
	local rem = n
	local cost = 0
	local lastPrice = fb
	for _, tier in ipairs(tiers) do
		local p, q = tier[1] or fb, tier[2] or 0
		lastPrice = p
		if q > 0 then
			if skip >= q then
				skip = skip - q
			else
				local avail = q - skip
				skip = 0
				local take = math.min(rem, avail)
				cost = cost + take * p
				rem = rem - take
				if rem <= 0 then
					break
				end
			end
		end
	end
	if rem > 0 then
		cost = cost + rem * math.max(fb, lastPrice)
	end
	return cost, rem
end

-- Подписка на обновления базы Auctionator + запись живых цен у вендоров, тренеров и остатков AH
local priceFrame = CreateFrame("Frame")
for _, ev in ipairs({
	"PLAYER_LOGIN",
	"MERCHANT_SHOW",
	"TRAINER_SHOW",
	"TRAINER_UPDATE",
	"COMMODITY_SEARCH_RESULTS_UPDATED",
	"AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
	"AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
}) do
	pcall(priceFrame.RegisterEvent, priceFrame, ev)
end

local function ProcessBrowseResults(results)
	if ns.IsAhScanActive and ns:IsAhScanActive() then
		return
	end
	if type(results) ~= "table" or #results == 0 then
		return
	end
	local now = time and time() or 0
	local snipeBatchSet = ns.GetActiveSnipeBatchSet and ns:GetActiveSnipeBatchSet()
	local byItem = {}
	for _, r in ipairs(results) do
		local itemID = r and r.itemKey and r.itemKey.itemID
		local minP = r and r.minPrice or 0
		local qty = r and r.totalQuantity or 0
		if itemID and IsTrackedAhItem(itemID) and minP > 0 and qty > 0 then
			local agg = byItem[itemID]
			if not agg then
				byItem[itemID] = { minPrice = minP, totalQty = qty }
			else
				if minP < agg.minPrice then
					agg.minPrice = minP
				end
				agg.totalQty = agg.totalQty + qty
			end
		end
	end
	local mdb = ns.GetLiveAuctionMarketDB and ns:GetLiveAuctionMarketDB() or ns.realmDB
	local activeStock = mdb and mdb.ahStock
	local updatedAny = false
	for itemID, agg in pairs(byItem) do
		local inSnipeBatch = snipeBatchSet and snipeBatchSet[itemID] == true
		local prev = activeStock and activeStock[itemID]
		local keepTiers = prev and not prev.isAggregate and prev.tiers and #prev.tiers >= 1 and (now - (prev.ts or 0)) <= 60
		if inSnipeBatch then
			-- В явном батч-скане снайпера обновляем сразу, обходя 5с троттлинг;
			-- детальные тиры сохраняем только если мин. цена и объём не изменились.
			if keepTiers and prev.price == agg.minPrice and prev.total == agg.totalQty then
				prev.ts = now
				if ns.NotifyModules then
					ns:NotifyModules("OnAuctionStockUpdated", itemID)
				end
			else
				RecordAuctionStock(itemID, agg.minPrice, agg.totalQty, agg.totalQty, nil, true)
			end
			updatedAny = true
		elseif not keepTiers and (not prev or (now - (prev.ts or 0)) > 5) then
			RecordAuctionStock(itemID, agg.minPrice, agg.totalQty, agg.totalQty, nil, true)
			updatedAny = true
		end
	end
	if updatedAny then
		SchedulePriceInvalidation()
	end
end

priceFrame:SetScript("OnEvent", function(_, event, arg1)
	if event == "PLAYER_LOGIN" then
		PruneAuctionStock()
		local api = Auctionator and Auctionator.API and Auctionator.API.v1
		if api and api.RegisterForDBUpdate then
			pcall(api.RegisterForDBUpdate, ADDON_NAME, function()
				SchedulePriceInvalidation()
			end)
		end
		if Auctionator and Auctionator.Database and Auctionator.Database.ProcessScan and hooksecurefunc and not ns.atrScanHooked then
			ns.atrScanHooked = true
			pcall(hooksecurefunc, Auctionator.Database, "ProcessScan", function(_, priceInfo)
				if type(priceInfo) ~= "table" then
					return
				end
				local now = time and time() or 0
				for dbKey, list in pairs(priceInfo) do
					local itemID = tonumber(dbKey) or tonumber(tostring(dbKey):match("^(%d+)$"))
					if itemID and IsTrackedAhItem(itemID) and type(list) == "table" and #list > 0 then
						local qtyByPrice = {}
						for _, e in ipairs(list) do
							local p = e and tonumber(e.price)
							local q = e and tonumber(e.available) or 0
							if p and p > 0 and q > 0 then
								qtyByPrice[p] = (qtyByPrice[p] or 0) + q
							end
						end
						local tiers, minP, qtyMin, total = BuildAuctionTiers(qtyByPrice)
						if minP and total > 0 then
							-- Сводный скан Auctionator (ProcessScan) часто отдаёт 1 запись со всем остатком по minPrice
							local isAgg = (#tiers <= 1)
							local mdb = ns.GetLiveAuctionMarketDB and ns:GetLiveAuctionMarketDB() or ns.realmDB
							local prev = mdb and mdb.ahStock and mdb.ahStock[itemID]
							local keepDetailed = isAgg and prev and not prev.isAggregate and prev.tiers and #prev.tiers >= 1 and (now - (prev.ts or 0)) <= 120
							if not keepDetailed then
								RecordAuctionStock(itemID, minP, qtyMin, total, tiers, isAgg)
							end
						end
					end
				end
			end)
		end
	elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" and arg1 and C_AuctionHouse and C_AuctionHouse.GetNumCommoditySearchResults then
		local itemID = tonumber(arg1)
		if not (itemID and IsTrackedAhItem(itemID)) then
			return
		end
		local n = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
		if n and n > 0 and C_AuctionHouse.GetCommoditySearchResultInfo then
			local qtyByPrice = {}
			for i = 1, math.min(n, 200) do
				local info = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
				if info and info.unitPrice and info.unitPrice > 0 and (info.quantity or 0) > 0 then
					qtyByPrice[info.unitPrice] = (qtyByPrice[info.unitPrice] or 0) + info.quantity
				end
			end
			local tiers, minP, qtyMin, total = BuildAuctionTiers(qtyByPrice)
			if minP and total > 0 then
				RecordAuctionStock(itemID, minP, qtyMin, total, tiers, false)
				SchedulePriceInvalidation()
			end
		elseif itemID then
			local mdb = ns.GetLiveAuctionMarketDB and ns:GetLiveAuctionMarketDB() or ns.realmDB
			if mdb and mdb.ahStock and mdb.ahStock[itemID] then
				mdb.ahStock[itemID] = nil
				local snipes = ns.GetSnipeTargets and ns:GetSnipeTargets()
				if snipes and snipes[itemID] and ns.NotifyModules then
					ns:NotifyModules("OnAuctionStockUpdated", itemID)
				end
				SchedulePriceInvalidation()
			end
		end
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" and C_AuctionHouse and C_AuctionHouse.GetBrowseResults then
		ProcessBrowseResults(C_AuctionHouse.GetBrowseResults())
	elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" and type(arg1) == "table" then
		ProcessBrowseResults(arg1)
	elseif event == "MERCHANT_SHOW" then
		local changed = false
		if GetMerchantNumItems then
			local n = GetMerchantNumItems() or 0
			for i = 1, n do
				local itemID = ns.GetMerchantSlotItemID(i)
				local price, qty, numAvailable, canBuy = ns.GetMerchantSlotInfo(i)
				if itemID and price and price > 0 and canBuy and (numAvailable == -1 or (numAvailable or 0) > 0) then
					local unit = math.floor(price / math.max(1, qty or 1) + 0.5)
					if ns.VendorPrices and ns.VendorPrices[itemID] and ns.db and ns.db.vendorPrices and ns.db.vendorPrices[itemID] ~= unit then
						ns.db.vendorPrices[itemID] = unit
						changed = true
					end
				end
			end
		end
		if changed then
			SchedulePriceInvalidation()
		end
	elseif event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
		local changed = false
		if GetNumTrainerServices and GetTrainerServiceCost and GetTrainerServiceItemLink then
			local n = GetNumTrainerServices() or 0
			for i = 1, n do
				local link = GetTrainerServiceItemLink(i)
				local spellID = link and tonumber(link:match("spell:(%d+)") or link:match("enchant:(%d+)"))
				local moneyCost = GetTrainerServiceCost(i)
				local _, reqSkill = GetTrainerServiceSkillReq and GetTrainerServiceSkillReq(i)
				if spellID and moneyCost and moneyCost > 0 and ns.db and ns.db.trainerFees then
					local r = reqSkill or 1
					local prev = ns.db.trainerFees[spellID]
					if not prev or prev[1] ~= moneyCost or prev[2] ~= r then
						ns.db.trainerFees[spellID] = { moneyCost, r }
						changed = true
					end
				end
			end
		end
		if changed then
			SchedulePriceInvalidation()
		end
	end
end)

