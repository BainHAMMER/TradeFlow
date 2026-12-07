local _, ns = ...
local L = ns.L

-------------------------------------------------------------------------------
-- Умная DAG-очередь крафта (без багов Skillet) + расчёт Shopping List + ProcessQueue
-------------------------------------------------------------------------------
ns.activeCastRecipeID = nil
ns.queueRev = 1

local suppressedSubcrafts = {}
local reconcilingSubcrafts = false
local syncingAltOrders = false

local remPoolCache = {
	invRev = -1,
	queueRev = -1,
	allowSub = nil,
	bagPool = nil,
	bankPool = nil,
	bagCounts = {},
	bankCounts = {},
	bagSub = {},
	bankSub = {},
}

function ns:GetQueue()
	if not self.charDB then
		return {}
	end
	self.charDB.queue = self.charDB.queue or {}
	return self.charDB.queue
end

-- Вычисляет виртуальный баланс предметов в сумках с учётом уже стоящих в очереди шагов
local function BuildSimulatedInventory(queue)
	local sim = {}
	setmetatable(sim, {
		__index = function(t, itemID)
			local v = ns:GetBagCount(itemID) + (ns.GetBankCount and ns:GetBankCount(itemID) or 0)
			rawset(t, itemID, v)
			return v
		end,
	})
	for _, cmd in ipairs(queue) do
		local rec = ns:GetRecipeRecord(cmd.recipeID)
		if rec then
			for _, r in ipairs(rec.reagents) do
				sim[r.itemID] = math.max(0, sim[r.itemID] - (r.quantity * cmd.count))
			end
			if rec.outputItemID and rec.outputItemID > 0 then
				sim[rec.outputItemID] = sim[rec.outputItemID] + ((rec.numMade or 1) * cmd.count)
			end
		end
	end
	return sim
end

local function EstimateProducerUnitCost(recipeID, visiting, allowUnlearned, queueSet, parentSkillLine, maxReqSkill)
	local rec = ns:GetRecipeRecord(recipeID)
	if not rec or not rec.reagents or #rec.reagents == 0 then
		return nil
	end
	local numMade = (rec.numMade and rec.numMade > 0) and rec.numMade or 1
	if ns:IsRecipeLearned(recipeID) then
		local rawCost = ns:GetRecipeEconomy(recipeID)
		return rawCost and (rawCost / numMade) or nil
	end
	if visiting[recipeID] then
		return nil
	end
	visiting[recipeID] = true
	local total = 0
	local ok = true
	local rSkillLine = rec.skillLine or parentSkillLine
	for _, r in ipairs(rec.reagents) do
		local unitP = ns.GetReagentBestPrice and ns:GetReagentBestPrice(r.itemID)
		if allowUnlearned or (queueSet and next(queueSet) ~= nil) then
			local _, subUnit = ns:FindBestProducerRecipe(r.itemID, visiting, allowUnlearned, queueSet, rSkillLine, maxReqSkill)
			if subUnit and (not unitP or subUnit < unitP) then
				unitP = subUnit
			end
		end
		if not unitP then
			ok = false
			break
		end
		total = total + unitP * r.quantity
	end
	visiting[recipeID] = nil
	if not ok then
		return nil
	end
	return total / numMade
end

-- Выбирает лучший изученный (или разрешённый по очереди/тренеру) рецепт для крафта промежуточного реагента
function ns:FindBestProducerRecipe(itemID, visiting, allowUnlearned, queueSet, parentSkillLine, maxReqSkill)
	local producers = self.ItemProducedBy and self.ItemProducedBy[itemID]
	if not producers or #producers == 0 then
		return nil, nil
	end
	local bestID = nil
	local bestLearned = false
	local bestCost = math.huge
	local bestUnitCraft = nil
	local ahPrice = nil
	local ahChecked = false
	for _, recipeID in ipairs(producers) do
		if not visiting[recipeID] then
			local rec = self:GetRecipeRecord(recipeID)
			-- Предпочитаем рецепт текущей профессии, затем второй профессии персонажа
			if rec and (rec.skillLine == self.currentSkillLine or self.playerProfessions[rec.skillLine]) then
				local learned = self:IsRecipeLearned(recipeID)
				local inQueue = (queueSet and queueSet[recipeID]) and true or false
				local eligible = learned or inQueue
				if not eligible and allowUnlearned and parentSkillLine and rec.skillLine == parentSkillLine then
					local reqSkill, _, isTrainer = self:GetRecipeRequiredSkill(recipeID)
					local isBasic = self.BasicRecipes and self.BasicRecipes[recipeID]
					if (isBasic or isTrainer) and (reqSkill or 1) <= (maxReqSkill or 300) then
						eligible = true
					end
				end
				if eligible then
					local unitCraft = EstimateProducerUnitCost(recipeID, visiting, allowUnlearned, queueSet, parentSkillLine, maxReqSkill)
					local accept = true
					if not learned and not inQueue then
						if not ahChecked then
							ahPrice = self:GetAuctionPrice(itemID)
							ahChecked = true
						end
						-- Если предмет продаётся на АХ, неизученный рецепт берём только при известной и не более дорогой себестоимости
						if ahPrice and ahPrice > 0 then
							accept = (unitCraft ~= nil and unitCraft <= ahPrice)
						end
					end
					if accept then
						local cost = unitCraft or 1e15
						if rec.skillLine == self.currentSkillLine then
							cost = cost * 0.95
						end
						local isBetter = (not bestID)
							or (learned and not bestLearned)
							or ((learned == bestLearned) and cost < bestCost)
						if isBetter then
							bestLearned = learned
							bestCost = cost
							bestID = recipeID
							bestUnitCraft = unitCraft
						end
					end
				end
			end
		end
	end
	return bestID, bestUnitCraft
end

local function DrainDeficitFromPool(itemID, deficit, pool, queueSet, parentSkillLine, visiting)
	if not itemID or itemID <= 0 or deficit <= 0 then
		return
	end
	visiting = visiting or {}
	if visiting[itemID] then
		return
	end
	visiting[itemID] = true
	local prodRecipeID = ns:FindBestProducerRecipe(itemID, visiting, false, queueSet, parentSkillLine)
	if prodRecipeID then
		local prodRec = ns:GetRecipeRecord(prodRecipeID)
		if prodRec and prodRec.reagents and #prodRec.reagents > 0 then
			local numMade = (prodRec.numMade and prodRec.numMade > 0) and prodRec.numMade or 1
			local subCrafts = math.ceil(deficit / numMade)
			for _, cr in ipairs(prodRec.reagents) do
				local cNeed = cr.quantity * subCrafts
				local cHave = math.max(0, pool[cr.itemID] or 0)
				local cTake = math.min(cHave, cNeed)
				pool[cr.itemID] = cHave - cTake
				local cShort = cNeed - cTake
				if cShort > 0 and not ns:IsVendorItem(cr.itemID) then
					DrainDeficitFromPool(cr.itemID, cShort, pool, queueSet, prodRec.skillLine or parentSkillLine, visiting)
				end
			end
			local surplus = subCrafts * numMade - deficit
			if surplus > 0 then
				pool[itemID] = (pool[itemID] or 0) + surplus
			end
		end
	end
	visiting[itemID] = nil
end

local function GetCraftableReagentFromPool(itemID, pool, visiting)
	if not itemID or itemID <= 0 then
		return 0, 0
	end
	visiting = visiting or {}
	if visiting[itemID] then
		return 0, 0
	end
	local producers = ns.ItemProducedBy and ns.ItemProducedBy[itemID]
	if not producers or #producers == 0 then
		return 0, 0
	end
	visiting[itemID] = true
	local bestDirect = 0
	local bestVendor = 0
	for _, childRecipeID in ipairs(producers) do
		if ns:IsRecipeLearned(childRecipeID) then
			local rec = ns:GetRecipeRecord(childRecipeID)
			if rec and rec.reagents and #rec.reagents > 0 then
				local maxDirect = 99999
				local maxVendor = 99999
				local allVendorChild = true
				for _, r in ipairs(rec.reagents) do
					local have = math.max(0, pool[r.itemID] or 0)
					local subD, subV = GetCraftableReagentFromPool(r.itemID, pool, visiting)
					maxDirect = math.min(maxDirect, math.floor((have + subD) / r.quantity))
					if not ns:IsVendorItem(r.itemID) then
						allVendorChild = false
						maxVendor = math.min(maxVendor, math.floor((have + subV) / r.quantity))
					end
				end
				if allVendorChild then
					maxVendor = maxDirect
				end
				local numMade = (rec.numMade and rec.numMade > 0) and rec.numMade or 1
				if maxDirect < 99999 then
					bestDirect = math.max(bestDirect, maxDirect * numMade)
				end
				if maxVendor < 99999 then
					bestVendor = math.max(bestVendor, maxVendor * numMade)
				end
			end
		end
	end
	visiting[itemID] = nil
	return bestDirect, bestVendor
end

local function BuildRemainingPool(self, includeBank, allowSub)
	local queue = self:GetQueue()
	local queueSet = {}
	for _, cmd in ipairs(queue) do
		if cmd.recipeID then
			queueSet[cmd.recipeID] = true
		end
	end
	local pool = {}
	setmetatable(pool, {
		__index = function(t, itemID)
			local v = self:GetBagCount(itemID) + (includeBank and self.GetBankCount and self:GetBankCount(itemID) or 0)
			rawset(t, itemID, v)
			return v
		end,
	})
	local queuedProduced = {}
	for _, cmd in ipairs(queue) do
		local qRec = self:GetRecipeRecord(cmd.recipeID)
		if qRec then
			for _, r in ipairs(qRec.reagents) do
				local need = r.quantity * cmd.count
				local fromQueued = math.min(queuedProduced[r.itemID] or 0, need)
				if fromQueued > 0 then
					queuedProduced[r.itemID] = (queuedProduced[r.itemID] or 0) - fromQueued
					need = need - fromQueued
				end
				if need > 0 then
					local have = math.max(0, pool[r.itemID] or 0)
					local take = math.min(have, need)
					pool[r.itemID] = have - take
					local short = need - take
					if short > 0 and allowSub and not self:IsVendorItem(r.itemID) then
						DrainDeficitFromPool(r.itemID, short, pool, queueSet, qRec.skillLine or self.currentSkillLine)
					end
				end
			end
			if qRec.outputItemID and qRec.outputItemID > 0 then
				queuedProduced[qRec.outputItemID] = (queuedProduced[qRec.outputItemID] or 0) + ((qRec.numMade or 1) * cmd.count)
			end
		end
	end
	return pool
end

local function GetRemainingPool(self, includeBank, allowSub)
	local curInv = self.invRev or 0
	local curQ = self.queueRev or 0
	if remPoolCache.invRev ~= curInv or remPoolCache.queueRev ~= curQ or remPoolCache.allowSub ~= allowSub then
		remPoolCache.invRev = curInv
		remPoolCache.queueRev = curQ
		remPoolCache.allowSub = allowSub
		remPoolCache.bagPool = nil
		remPoolCache.bankPool = nil
		remPoolCache.bagCounts = {}
		remPoolCache.bankCounts = {}
		remPoolCache.bagSub = {}
		remPoolCache.bankSub = {}
	end
	if includeBank then
		if not remPoolCache.bankPool then
			remPoolCache.bankPool = BuildRemainingPool(self, true, allowSub)
		end
		return remPoolCache.bankPool, remPoolCache.bankCounts, remPoolCache.bankSub
	else
		if not remPoolCache.bagPool then
			remPoolCache.bagPool = BuildRemainingPool(self, false, allowSub)
		end
		return remPoolCache.bagPool, remPoolCache.bagCounts, remPoolCache.bagSub
	end
end

-- Сколько единиц рецепта ещё можно поставить в очередь из не занятых текущей очередью материалов
function ns:GetRemainingCraftableCount(recipeID, includeBank)
	if not recipeID then
		return 0, 0, 0, 0
	end
	local rec = self:GetRecipeRecord(recipeID)
	if not rec or not rec.reagents or #rec.reagents == 0 then
		return 0, 0, 0, 0
	end
	local queue = self:GetQueue()
	if #queue == 0 then
		local d, wc, wv, _, wb = self:GetRecipeCraftCounts(recipeID)
		local best = includeBank and math.max(d or 0, wc or 0, wv or 0, wb or 0) or math.max(d or 0, wc or 0, wv or 0)
		return best, d or 0, wc or 0, wv or 0
	end
	local allowSub = not (self.db and self.db.options and self.db.options.autoSubcrafts == false)
	local pool, countCache, subCache = GetRemainingPool(self, includeBank == true, allowSub)
	local cached = countCache[recipeID]
	if cached then
		return cached[1], cached[2], cached[3], cached[4]
	end

	local direct = 99999
	local withCraft = 99999
	local withVendor = 99999
	local allVendor = true
	for _, r in ipairs(rec.reagents) do
		local have = math.max(0, pool[r.itemID] or 0)
		local subD, subV = 0, 0
		if allowSub then
			-- Пул после сборки не меняется, поэтому докрафт реагента из него считаем один раз на пул,
			-- а не заново для каждого рецепта списка
			local sub = subCache[r.itemID]
			if not sub then
				sub = { GetCraftableReagentFromPool(r.itemID, pool) }
				subCache[r.itemID] = sub
			end
			subD, subV = sub[1], sub[2]
		end
		direct = math.min(direct, math.floor(have / r.quantity))
		withCraft = math.min(withCraft, math.floor((have + subD) / r.quantity))
		if not self:IsVendorItem(r.itemID) then
			allVendor = false
			withVendor = math.min(withVendor, math.floor((have + subV) / r.quantity))
		end
	end
	if allVendor then
		withVendor = direct
	end
	if direct >= 99999 then direct = 0 end
	if withCraft >= 99999 then withCraft = 0 end
	if withVendor >= 99999 then withVendor = 0 end
	local best = math.max(direct, withCraft, withVendor)
	countCache[recipeID] = { best, direct, withCraft, withVendor }
	return best, direct, withCraft, withVendor
end

-- Добавление или слияние команды в очередь со строгим сохранением топологического порядка (DAG)
local function InsertOrMergeStep(queue, step, newConsumerStart)
	local rec = ns:GetRecipeRecord(step.recipeID)
	local neededItems = {}
	if rec then
		for _, r in ipairs(rec.reagents) do
			neededItems[r.itemID] = true
		end
	end
	local outItemID = rec and rec.outputItemID

	-- 1. Шаг не может стоять раньше тех шагов очереди, которые производят его реагенты
	local minIndex = 1
	for i = 1, #queue do
		local qRec = ns:GetRecipeRecord(queue[i].recipeID)
		if qRec and qRec.outputItemID and neededItems[qRec.outputItemID] then
			minIndex = i + 1
		end
	end

	-- 2. Если это промежуточный крафт, ставим его до первого нового потребителя (после minIndex),
	-- чтобы более ранний шаг очереди без собственного подкрафта не «перехватил» чужие полуфабрикаты
	local maxIndex = #queue
	local consumerScanStart = math.max(minIndex, newConsumerStart or 1)
	if step.isSubcraft and outItemID and outItemID > 0 then
		for i = consumerScanStart, #queue do
			local qRec = ns:GetRecipeRecord(queue[i].recipeID)
			if qRec then
				for _, r in ipairs(qRec.reagents) do
					if r.itemID == outItemID then
						maxIndex = i - 1
						break
					end
				end
			end
			if maxIndex < #queue then
				break
			end
		end
	end

	-- 3. Если в допустимом диапазоне [minIndex .. maxIndex] уже есть такой же рецепт — сливаем с ним
	for i = maxIndex, minIndex, -1 do
		if queue[i] and queue[i].recipeID == step.recipeID then
			queue[i].count = queue[i].count + step.count
			if not step.isSubcraft then
				queue[i].isSubcraft = false
			end
			return
		end
	end

	-- 4. Иначе вставляем в позицию maxIndex + 1 (перед потребителем или в конец очереди)
	local insertPos = math.min(#queue + 1, math.max(minIndex, maxIndex + 1))
	table.insert(queue, insertPos, step)
end

-- Главная функция добавления рецепта в очередь с DAG-разворачиванием промежуточных реагентов
-- craftPlan (опционально): { [itemID] = false (купить вместо крафта) | subRecipeID }
function ns:QueueAddRecipe(recipeID, count, autoSubcrafts, silent, craftPlan)
	count = math.max(1, math.floor(tonumber(count) or 1))
	local rec = self:GetRecipeRecord(recipeID)
	if not rec then
		return
	end
	if autoSubcrafts == nil then
		autoSubcrafts = not (self.db and self.db.options and self.db.options.autoSubcrafts == false)
	end

	local queue = self:GetQueue()
	local queueSet = {}
	for _, cmd in ipairs(queue) do
		if cmd.recipeID then
			queueSet[cmd.recipeID] = true
		end
	end
	local simHave = BuildSimulatedInventory(queue)
	local staged = {}
	local visiting = {}

	local function Expand(rID, craftsNeeded, isSub)
		if craftsNeeded <= 0 or visiting[rID] then
			return
		end
		local rRecord = self:GetRecipeRecord(rID)
		if not rRecord then
			return
		end
		visiting[rID] = true
		local allowUnlearned = not self:IsRecipeLearned(rID)
		local rReqSkill = allowUnlearned and (select(1, self:GetRecipeRequiredSkill(rID)) or 300) or nil
		local rSkillLine = rRecord.skillLine or self.currentSkillLine

		for _, reagent in ipairs(rRecord.reagents) do
			local totalNeed = reagent.quantity * craftsNeeded
			local avail = math.max(0, simHave[reagent.itemID])
			local useFromAvail = math.min(avail, totalNeed)
			simHave[reagent.itemID] = avail - useFromAvail
			local deficit = totalNeed - useFromAvail

			local planChoice = craftPlan and craftPlan[reagent.itemID]
			if autoSubcrafts and deficit > 0 and not self:IsVendorItem(reagent.itemID) then
				local prodRecipeID, prodUnitCraft
				if type(planChoice) == "number" and self:IsRecipeLearned(planChoice) then
					prodRecipeID = planChoice
				else
					prodRecipeID, prodUnitCraft = self:FindBestProducerRecipe(reagent.itemID, visiting, allowUnlearned, queueSet, rSkillLine, rReqSkill)
				end
				if prodRecipeID then
					local prodRec = self:GetRecipeRecord(prodRecipeID)
					if prodRec and (prodRec.numMade or 1) > 0 then
						local subCrafts = math.ceil(deficit / prodRec.numMade)
						-- Если план GPH советует покупать полуфабрикат (planChoice == false) или крафт дороже готового на АХ,
						-- ставим подкрафт только на количество, которое реально можно скрафтить из уже имеющегося сырья (сумки + банк)
						local ahP = (planChoice == nil) and self.GetAuctionPrice and self:GetAuctionPrice(reagent.itemID) or nil
						if planChoice == false or (ahP and ahP > 0 and prodUnitCraft and prodUnitCraft > ahP) then
							local canFromHave = math.huge
							for _, pr in ipairs(prodRec.reagents or {}) do
								if pr.itemID and (pr.quantity or 0) > 0 and not self:IsVendorItem(pr.itemID) then
									canFromHave = math.min(canFromHave, math.floor(math.max(0, simHave[pr.itemID]) / pr.quantity))
								end
							end
							if canFromHave == math.huge then
								canFromHave = 0
							end
							subCrafts = math.min(subCrafts, canFromHave)
						end
						if subCrafts > 0 then
							Expand(prodRecipeID, subCrafts, true)
							-- Вычитаем потреблённый дефицит из только что произведённой партии полуфабриката
							simHave[reagent.itemID] = math.max(0, simHave[reagent.itemID] - math.min(deficit, subCrafts * prodRec.numMade))
						end
					end
				end
			end
		end

		if rRecord.outputItemID and rRecord.outputItemID > 0 then
			simHave[rRecord.outputItemID] = simHave[rRecord.outputItemID] + (craftsNeeded * (rRecord.numMade or 1))
		end

		queueSet[rID] = true
		staged[#staged + 1] = {
			recipeID = rID,
			skillLine = rRecord.skillLine or self.currentSkillLine,
			count = craftsNeeded,
			isSubcraft = isSub and true or false,
		}

		visiting[rID] = nil
	end

	Expand(recipeID, count, false)

	local newConsumerStart = #queue + 1
	for _, step in ipairs(staged) do
		InsertOrMergeStep(queue, step, newConsumerStart)
	end
	wipe(suppressedSubcrafts)

	if not silent then
		self:OnQueueUpdated()
	end
end

local function PromoteOrphanSubcrafts(queue)
	for i, s in ipairs(queue) do
		if s.isSubcraft then
			local sRec = ns:GetRecipeRecord(s.recipeID)
			local outID = sRec and sRec.outputItemID
			local hasConsumer = false
			if outID and outID > 0 then
				for j = i + 1, #queue do
					local nextRec = ns:GetRecipeRecord(queue[j].recipeID)
					if nextRec and nextRec.reagents then
						for _, rg in ipairs(nextRec.reagents) do
							if rg.itemID == outID then
								hasConsumer = true
								break
							end
						end
					end
					if hasConsumer then
						break
					end
				end
			end
			if not hasConsumer then
				s.isSubcraft = nil
			end
		end
	end
end

function ns:QueueRemoveIndex(index)
	local queue = self:GetQueue()
	if queue[index] then
		local removed = table.remove(queue, index)
		if removed and removed.isSubcraft and removed.recipeID then
			suppressedSubcrafts[removed.recipeID] = true
		end
		PromoteOrphanSubcrafts(queue)
		self:OnQueueUpdated()
	end
end

function ns:QueueMove(index, delta)
	local queue = self:GetQueue()
	local target = index + delta
	if index >= 1 and index <= #queue and target >= 1 and target <= #queue then
		queue[index], queue[target] = queue[target], queue[index]
		PromoteOrphanSubcrafts(queue)
		self:OnQueueUpdated()
	end
end

function ns:QueueClear()
	if self.charDB then
		self.charDB.queue = {}
	end
	wipe(suppressedSubcrafts)
	self.activeCastRecipeID = nil
	self:OnQueueUpdated()
end

-- Статус конкретного шага очереди: readyCrafts, state ("ready" | "partial" | "other_prof" | "unlearned" | "cooldown" | "wait"), extra
function ns:GetQueueStepStatus(step)
	if not step then
		return 0, "wait"
	end
	if not self:IsRecipeLearned(step.recipeID) then
		return 0, "unlearned"
	end
	local cdRem = self.GetRecipeCooldownRemaining and self:GetRecipeCooldownRemaining(step.recipeID) or 0
	if cdRem > 0 then
		return 0, "cooldown", cdRem
	end
	local rec = self:GetRecipeRecord(step.recipeID)
	if not rec then
		return 0, "wait"
	end
	local maxCrafts = 99999
	for _, r in ipairs(rec.reagents) do
		local inBags = self:GetBagCount(r.itemID)
		maxCrafts = math.min(maxCrafts, math.floor(inBags / r.quantity))
	end
	if maxCrafts >= 99999 or maxCrafts <= 0 then
		return 0, "wait"
	end
	local stepSL = (rec and rec.skillLine) or step.skillLine
	if stepSL then
		step.skillLine = stepSL
	end
	if stepSL and self.currentSkillLine and stepSL ~= self.currentSkillLine then
		return maxCrafts, "other_prof"
	end
	if maxCrafts >= step.count then
		return maxCrafts, "ready"
	elseif maxCrafts > 0 then
		return maxCrafts, "partial"
	end
	return 0, "wait"
end

-- Расчёт списка покупок (Shopping List) для всей очереди:
-- Учитывает промежуточные выходы более ранних шагов очереди!
local shoppingListCache = nil

function ns:GetShoppingList()
	local queue = self:GetQueue()
	if #queue == 0 then
		shoppingListCache = nil
		return {}, 0
	end

	local invRev = self.invRev or 0
	local queueRev = self.queueRev or 0
	local priceRev = (self.GetPriceRevision and self:GetPriceRevision()) or 0
	local pendRev = self.snipePendingRev or 0
	if shoppingListCache
		and shoppingListCache.invRev == invRev
		and shoppingListCache.queueRev == queueRev
		and shoppingListCache.priceRev == priceRev
		and shoppingListCache.pendRev == pendRev
		and shoppingListCache.qLen == #queue
	then
		return shoppingListCache.list, shoppingListCache.totalCost
	end

	local virtualPool = {}
	local grossRequired = {}
	local itemOrder = {}
	local seenOrder = {}

	for _, cmd in ipairs(queue) do
		local rec = self:GetRecipeRecord(cmd.recipeID)
		if rec then
			for _, r in ipairs(rec.reagents) do
				local id = r.itemID
				local need = r.quantity * cmd.count
				if virtualPool[id] == nil then
					virtualPool[id] = self:GetBagCount(id)
				end
				local take = math.min(math.max(0, virtualPool[id]), need)
				virtualPool[id] = virtualPool[id] - take
				local short = need - take
				if short > 0 then
					grossRequired[id] = (grossRequired[id] or 0) + short
					if not seenOrder[id] then
						seenOrder[id] = true
						itemOrder[#itemOrder + 1] = id
					end
				end
			end
			if rec.outputItemID and rec.outputItemID > 0 then
				local outID = rec.outputItemID
				if virtualPool[outID] == nil then
					virtualPool[outID] = self:GetBagCount(outID)
				end
				virtualPool[outID] = virtualPool[outID] + (cmd.count * (rec.numMade or 1))
			end
		end
	end

	local list = {}
	local totalCost = 0

	for _, itemID in ipairs(itemOrder) do
		local missing = grossRequired[itemID] or 0
		if missing > 0 then
			local inBags = self:GetBagCount(itemID)
			local inBank = self:GetBankCount(itemID)
			local inMail = self.GetPendingMailCount and self:GetPendingMailCount(itemID) or 0
			local altTotal, alts = self:GetAltCounts(itemID)
			local altQueued, altQueueChar = 0, nil
			if self.GetAltQueuedCount then
				altQueued, altQueueChar = self:GetAltQueuedCount(itemID)
			end
			local isVendor = self:IsVendorItem(itemID)
			local unitPrice = isVendor and self:GetVendorPrice(itemID) or self:GetAuctionPrice(itemID)
			local source = isVendor and "vendor" or (unitPrice and "ah" or "unknown")
			local toBuy = math.max(0, missing - inBank - inMail - (altQueued or 0))
			local cost = (unitPrice and toBuy > 0) and (unitPrice * toBuy) or nil
			if cost then
				totalCost = totalCost + cost
			end

			list[#list + 1] = {
				itemID = itemID,
				need = inBags + missing,
				missing = missing,
				toBuy = toBuy,
				inBags = inBags,
				inBank = inBank,
				inMail = inMail,
				altTotal = altTotal,
				alts = alts,
				altQueued = altQueued or 0,
				altQueueChar = altQueueChar,
				source = source,
				unitPrice = unitPrice,
				totalCost = cost,
			}
		end
	end

	-- Сортируем: сначала вендорские реагенты, затем аукцион
	table.sort(list, function(a, b)
		if a.source ~= b.source then
			if a.source == "vendor" then return true end
			if b.source == "vendor" then return false end
		end
		return a.itemID < b.itemID
	end)

	shoppingListCache = {
		invRev = invRev,
		queueRev = queueRev,
		priceRev = priceRev,
		pendRev = pendRev,
		qLen = #queue,
		list = list,
		totalCost = totalCost,
	}
	return list, totalCost
end

-- Запуск / продолжение выполнения очереди крафта
function ns:ProcessQueue()
	local queue = self:GetQueue()
	if #queue == 0 then
		return
	end

	-- Идём строго по порядку очереди: выполняем первый шаг, для которого в сумках есть реагенты
	-- (или переключаемся на его профессию, если он в смежной профессии)
	for idx, step in ipairs(queue) do
		local readyCrafts, state = self:GetQueueStepStatus(step)
		if readyCrafts > 0 then
			local activeClientSL = self.GetActiveClientSkillLine and self:GetActiveClientSkillLine() or nil
			if state == "other_prof" and step.skillLine and activeClientSL ~= step.skillLine then
				self:SwitchToProfession(step.skillLine, step.recipeID)
				return
			elseif state == "ready" or state == "partial" or (state == "other_prof" and step.skillLine and activeClientSL == step.skillLine) then
				if state == "other_prof" and step.skillLine then
					self.currentSkillLine = step.skillLine
				end
				local toCraft = math.min(step.count, readyCrafts)
				self.activeCastRecipeID = step.recipeID
				self.activeCastQueueIndex = idx
				self:ExecuteCraftRecipe(step.recipeID, toCraft)
				return
			end
		end
	end
end

local function IsSoulboundItemID(itemID)
	if not (itemID and itemID > 0 and C_Item and C_Item.GetItemInfo) then
		return false
	end
	local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(C_Item.GetItemInfo, itemID)
	return ok and bindType == 1
end

local function AltKnowsRecipe(cData, recipeID, rec)
	if not (type(cData) == "table" and type(cData.learned) == "table" and cData.learned[recipeID]) then
		return false
	end
	if type(cData.professions) == "table" and next(cData.professions) ~= nil then
		local sl = rec and rec.skillLine
		if not (sl and cData.professions[sl] ~= nil) then
			return false
		end
	end
	return true
end

local function CalcAltDirectCrafts(cData, rec, simPool)
	if not (rec and rec.reagents and #rec.reagents > 0) then
		return 0
	end
	local canHave = math.huge
	for _, r in ipairs(rec.reagents) do
		if r.itemID and (r.quantity or 0) > 0 and not ns:IsVendorItem(r.itemID) then
			local have = simPool and (simPool[r.itemID] or 0)
				or (((cData.bags and cData.bags[r.itemID]) or 0) + ((cData.bank and cData.bank[r.itemID]) or 0))
			canHave = math.min(canHave, math.floor(math.max(0, have) / r.quantity))
		end
	end
	if canHave == math.huge then
		return 0
	end
	return canHave
end

local function FindBestAltProducer(self, itemID, myKey, altSimPools)
	if not (itemID and itemID > 0 and self.realmDB and self.realmDB.chars and self.ItemProducedBy) then
		return nil, nil, nil, 0
	end
	if self:IsVendorItem(itemID) or IsSoulboundItemID(itemID) then
		return nil, nil, nil, 0
	end
	local producers = self.ItemProducedBy[itemID]
	if not producers or #producers == 0 then
		return nil, nil, nil, 0
	end
	local altNames = {}
	for cKey in pairs(self.realmDB.chars) do
		if cKey ~= myKey then
			altNames[#altNames + 1] = cKey
		end
	end
	table.sort(altNames)

	local bestAlt, bestRecipeID, bestUnitCost, bestCanHave = nil, nil, math.huge, 0
	for _, altKey in ipairs(altNames) do
		local cData = self.realmDB.chars[altKey]
		local simPool = altSimPools and altSimPools[altKey]
		for _, rID in ipairs(producers) do
			local rec = self:GetRecipeRecord(rID)
			if rec and rec.reagents and #rec.reagents > 0 and (rec.numMade or 1) > 0 and AltKnowsRecipe(cData, rID, rec) then
				local unitCost = EstimateProducerUnitCost(rID, {}, false, nil, rec.skillLine) or 1e15
				local canHave = CalcAltDirectCrafts(cData, rec, simPool)
				local isBetter = (not bestAlt)
					or (canHave > 0 and bestCanHave == 0)
					or ((canHave > 0) == (bestCanHave > 0) and unitCost < bestUnitCost)
				if isBetter then
					bestAlt = altKey
					bestRecipeID = rID
					bestUnitCost = unitCost
					bestCanHave = canHave
				end
			end
		end
	end
	if not bestAlt then
		return nil, nil, nil, 0
	end
	return bestAlt, bestRecipeID, (bestUnitCost < 1e14 and bestUnitCost or nil), bestCanHave
end

function ns:GetAltQueuedCount(itemID)
	if not (itemID and itemID > 0 and self.realmDB and self.realmDB.chars) then
		return 0, nil
	end
	if not (self.db and self.db.options and self.db.options.profitIncludeAlts == true) then
		return 0, nil
	end
	local myKey = (self.CharKey and self:CharKey()) or ""
	if myKey == "" then
		return 0, nil
	end
	local total = 0
	local firstAlt = nil
	local altNames = {}
	for cKey in pairs(self.realmDB.chars) do
		if cKey ~= myKey then
			altNames[#altNames + 1] = cKey
		end
	end
	table.sort(altNames)
	for _, altKey in ipairs(altNames) do
		local cData = self.realmDB.chars[altKey]
		if type(cData) == "table" and type(cData.queue) == "table" then
			for _, step in ipairs(cData.queue) do
				if step.forAlt == myKey and step.recipeID then
					local rec = self:GetRecipeRecord(step.recipeID)
					if rec and rec.outputItemID == itemID then
						local qty = (step.count or 1) * math.max(1, rec.numMade or 1)
						total = total + qty
						if not firstAlt then
							firstAlt = altKey
						end
					end
				end
			end
		end
	end
	return total, firstAlt
end

-- Декларативная синхронизация межальтовых подкрафтов (forAlt = myKey):
-- при включённых «Учитывать альтов» и «Добавлять промежуточные реагенты» делегирует
-- недостающие промежуточные предметы в очередь альта, который знает рецепт, и подчищает
-- устаревшие заказы при изменении/очистке очереди.
function ns:SyncAltDelegatedOrders(notify)
	if syncingAltOrders or not (self.realmDB and self.realmDB.chars) then
		return false
	end
	local myKey = (self.CharKey and self:CharKey()) or ""
	if myKey == "" then
		return false
	end
	syncingAltOrders = true

	local includeAlts = (self.db and self.db.options and self.db.options.profitIncludeAlts == true)
	local autoSub = not (self.db and self.db.options and self.db.options.autoSubcrafts == false)

	local desiredByAlt = {} -- [altKey] = { { recipeID, skillLine, count, isPrimary, itemID }, ... }
	if includeAlts and autoSub then
		local queue = self:GetQueue()
		local virtualPool = {}
		local ownDeficit = {}
		local defOrder = {}
		local seenDef = {}

		for _, cmd in ipairs(queue) do
			-- Делегируем только потребности собственных шагов (исключает циклы между альтами)
			if not cmd.forAlt then
				local rec = self:GetRecipeRecord(cmd.recipeID)
				if rec then
					for _, r in ipairs(rec.reagents or {}) do
						local id = r.itemID
						local need = r.quantity * (cmd.count or 1)
						if virtualPool[id] == nil then
							local inBags = self:GetBagCount(id) or 0
							local inBank = self:GetBankCount(id) or 0
							local inMail = self.GetPendingMailCount and self:GetPendingMailCount(id) or 0
							virtualPool[id] = inBags + inBank + inMail
						end
						local take = math.min(math.max(0, virtualPool[id]), need)
						virtualPool[id] = virtualPool[id] - take
						local short = need - take
						if short > 0 then
							ownDeficit[id] = (ownDeficit[id] or 0) + short
							if not seenDef[id] then
								seenDef[id] = true
								defOrder[#defOrder + 1] = id
							end
						end
					end
					if rec.outputItemID and rec.outputItemID > 0 then
						local outID = rec.outputItemID
						if virtualPool[outID] == nil then
							local inBags = self:GetBagCount(outID) or 0
							local inBank = self:GetBankCount(outID) or 0
							local inMail = self.GetPendingMailCount and self:GetPendingMailCount(outID) or 0
							virtualPool[outID] = inBags + inBank + inMail
						end
						virtualPool[outID] = virtualPool[outID] + ((cmd.count or 1) * math.max(1, rec.numMade or 1))
					end
				end
			end
		end

		-- Подготавливаем виртуальные остатки каждого альта (минус его собственные шаги очереди)
		local altSimPools = {}
		for altKey, cData in pairs(self.realmDB.chars) do
			if altKey ~= myKey and type(cData) == "table" then
				local pool = {}
				setmetatable(pool, {
					__index = function(t, id)
						local v = ((cData.bags and cData.bags[id]) or 0) + ((cData.bank and cData.bank[id]) or 0)
						rawset(t, id, v)
						return v
					end,
				})
				for _, qStep in ipairs(cData.queue or {}) do
					if qStep.forAlt ~= myKey then
						local qRec = self:GetRecipeRecord(qStep.recipeID)
						if qRec then
							for _, r in ipairs(qRec.reagents or {}) do
								pool[r.itemID] = math.max(0, pool[r.itemID] - r.quantity * (qStep.count or 1))
							end
							if qRec.outputItemID and qRec.outputItemID > 0 then
								pool[qRec.outputItemID] = pool[qRec.outputItemID] + ((qStep.count or 1) * math.max(1, qRec.numMade or 1))
							end
						end
					end
				end
				altSimPools[altKey] = pool
			end
		end

		local function ExpandOnAlt(altKey, cData, simPool, recipeID, crafts, isPrimary, outItemID, depth, visiting, outList)
			if crafts <= 0 or depth > 2 or visiting[recipeID] then
				return
			end
			local rec = self:GetRecipeRecord(recipeID)
			if not rec then
				return
			end
			visiting[recipeID] = true
			for _, r in ipairs(rec.reagents or {}) do
				local need = r.quantity * crafts
				local have = math.max(0, simPool[r.itemID] or 0)
				local take = math.min(have, need)
				simPool[r.itemID] = have - take
				local def = need - take
				if def > 0 and depth < 2 and not self:IsVendorItem(r.itemID) then
					local prods = self.ItemProducedBy and self.ItemProducedBy[r.itemID]
					local subID, subRec, subUnit = nil, nil, math.huge
					if prods then
						for _, pID in ipairs(prods) do
							if not visiting[pID] then
								local pRec = self:GetRecipeRecord(pID)
								if pRec and pRec.reagents and #pRec.reagents > 0 and (pRec.numMade or 1) > 0 and AltKnowsRecipe(cData, pID, pRec) then
									local u = EstimateProducerUnitCost(pID, visiting, false, nil, pRec.skillLine) or 1e15
									if not subID or u < subUnit then
										subID = pID
										subRec = pRec
										subUnit = u
									end
								end
							end
						end
					end
					if subID and subRec then
						local subCrafts = math.ceil(def / math.max(1, subRec.numMade or 1))
						local ahP = self.GetAuctionPrice and self:GetAuctionPrice(r.itemID) or nil
						if ahP and ahP > 0 and subUnit < 1e14 and subUnit > ahP then
							subCrafts = math.min(subCrafts, CalcAltDirectCrafts(cData, subRec, simPool))
						end
						if subCrafts > 0 then
							ExpandOnAlt(altKey, cData, simPool, subID, subCrafts, false, r.itemID, depth + 1, visiting, outList)
							simPool[r.itemID] = math.max(0, (simPool[r.itemID] or 0) - math.min(def, subCrafts * math.max(1, subRec.numMade or 1)))
						end
					end
				end
			end
			if rec.outputItemID and rec.outputItemID > 0 then
				simPool[rec.outputItemID] = (simPool[rec.outputItemID] or 0) + (crafts * math.max(1, rec.numMade or 1))
			end
			visiting[recipeID] = nil
			outList[#outList + 1] = {
				recipeID = recipeID,
				skillLine = rec.skillLine,
				count = crafts,
				isPrimary = isPrimary,
				itemID = outItemID or rec.outputItemID,
			}
		end

		for _, itemID in ipairs(defOrder) do
			local def = ownDeficit[itemID] or 0
			local altHave = self.GetAltCounts and (select(1, self:GetAltCounts(itemID)) or 0) or 0
			local remDef = def - altHave
			if remDef > 0 and not self:FindBestLearnedProducer(itemID) then
				local altKey, altRecID, unitCraft, altCanHave = FindBestAltProducer(self, itemID, myKey, altSimPools)
				if altKey and altRecID then
					local altRec = self:GetRecipeRecord(altRecID)
					local numMade = math.max(1, (altRec and altRec.numMade) or 1)
					local crafts = math.ceil(remDef / numMade)
					local ahP = self.GetAuctionPrice and self:GetAuctionPrice(itemID) or nil
					if ahP and ahP > 0 and unitCraft and unitCraft > ahP then
						crafts = math.min(crafts, altCanHave)
					end
					if crafts > 0 then
						desiredByAlt[altKey] = desiredByAlt[altKey] or {}
						ExpandOnAlt(altKey, self.realmDB.chars[altKey], altSimPools[altKey], altRecID, crafts, true, itemID, 0, {}, desiredByAlt[altKey])
					end
				end
			end
		end
	end

	-- Применяем diff к очередям альтов (трогаем ТОЛЬКО шаги с forAlt == myKey)
	local anyChanged = false
	for altKey, cData in pairs(self.realmDB.chars) do
		if altKey ~= myKey and type(cData) == "table" then
			local rawDesired = desiredByAlt[altKey] or {}
			-- Схлопываем одинаковые рецепты в desired с сохранением топологического порядка
			local mergedDesired = {}
			local mergedByRec = {}
			for _, d in ipairs(rawDesired) do
				local prev = mergedByRec[d.recipeID]
				if prev then
					prev.count = prev.count + d.count
					if d.isPrimary then
						prev.isPrimary = true
					end
				else
					local copy = {
						recipeID = d.recipeID,
						skillLine = d.skillLine,
						count = d.count,
						isPrimary = d.isPrimary,
						itemID = d.itemID,
					}
					mergedDesired[#mergedDesired + 1] = copy
					mergedByRec[d.recipeID] = copy
				end
			end

			local oldByRec = {}
			local hadForAlt = false
			if type(cData.queue) == "table" then
				for _, s in ipairs(cData.queue) do
					if s.forAlt == myKey and s.recipeID then
						hadForAlt = true
						oldByRec[s.recipeID] = (oldByRec[s.recipeID] or 0) + (s.count or 1)
					end
				end
			end

			if hadForAlt or #mergedDesired > 0 then
				cData.queue = cData.queue or {}
				local newQueue = {}
				for _, s in ipairs(cData.queue) do
					if s.forAlt ~= myKey then
						newQueue[#newQueue + 1] = s
					end
				end
				for _, d in ipairs(mergedDesired) do
					newQueue[#newQueue + 1] = {
						recipeID = d.recipeID,
						skillLine = d.skillLine,
						count = d.count,
						isSubcraft = true,
						forAlt = myKey,
					}
				end
				local same = (#newQueue == #cData.queue)
				if same then
					for i = 1, #newQueue do
						local a, b = newQueue[i], cData.queue[i]
						if a.recipeID ~= b.recipeID or a.count ~= b.count or a.forAlt ~= b.forAlt then
							same = false
							break
						end
					end
				end
				if not same then
					cData.queue = newQueue
					anyChanged = true
					if notify and self.Print and L["QUEUE_ALT_DELEGATED_MSG"] then
						for _, d in ipairs(mergedDesired) do
							local prevCnt = oldByRec[d.recipeID] or 0
							if d.isPrimary and d.count > prevCnt then
								local rName, _, _, _, _, hex = self:GetRecipeDisplay(d.recipeID)
								local label = (hex or "|cffffffff") .. (rName or ("#" .. d.recipeID)) .. "|r"
								self:Print(string.format(L["QUEUE_ALT_DELEGATED_MSG"], label, d.count, altKey))
							end
						end
					end
				end
			end
		end
	end

	syncingAltOrders = false
	return anyChanged
end

function ns:OnQueueUpdated(fromCraft)
	if self.SyncAltDelegatedOrders then
		self:SyncAltDelegatedOrders(fromCraft ~= true)
	end
	self.queueRev = (self.queueRev or 1) + 1
	if self.ScheduleAuctionatorSync then
		self:ScheduleAuctionatorSync(fromCraft == true)
	elseif self.SyncAuctionatorShoppingList then
		self:SyncAuctionatorShoppingList(true, fromCraft == true)
	end
	if self.RefreshVendorBar then
		self:RefreshVendorBar()
	end
	if self.RefreshVisibleUI then
		self:RefreshVisibleUI()
	end
end

function ns:FindBestLearnedProducer(itemID, visited, skipSet)
	if not (itemID and itemID > 0 and self.ItemProducedBy and self.GetRecipeRecord and self.IsRecipeLearned) then
		return nil, nil
	end
	local list = self.ItemProducedBy[itemID]
	if not list or #list == 0 then
		return nil, nil
	end
	local bestID, bestRec, bestCost = nil, nil, math.huge
	for _, rID in ipairs(list) do
		if (not visited or not visited[rID])
			and (not skipSet or not skipSet[rID])
			and self:IsRecipeLearned(rID)
		then
			local rec = self:GetRecipeRecord(rID)
			if rec and rec.reagents and #rec.reagents > 0 and (rec.numMade or 1) > 0 then
				local cost = 0
				local priced = true
				for _, rg in ipairs(rec.reagents) do
					local up = (self.IsVendorItem and self:IsVendorItem(rg.itemID))
						and (self.GetVendorPrice and self:GetVendorPrice(rg.itemID))
						or (self.GetSnipeLiveMarketPrice and self:GetSnipeLiveMarketPrice(rg.itemID))
						or (self.GetAuctionPrice and self:GetAuctionPrice(rg.itemID))
					if up and up > 0 then
						cost = cost + up * (rg.quantity or 1)
					else
						priced = false
					end
				end
				local unitCost = priced and (cost / math.max(1, rec.numMade or 1)) or (math.huge - 1)
				if not bestID or unitCost < bestCost then
					bestID = rID
					bestRec = rec
					bestCost = unitCost
				end
			end
		end
	end
	return bestID, bestRec
end

-- Динамическая пересборка подкрафтов в очереди, когда в сумках появилось сырьё
-- (например, наловленная снайпером руда для слитков) или когда готовые слитки уже докуплены.
function ns:ReconcileQueueSubcrafts()
	if reconcilingSubcrafts then
		return false
	end
	if not (self.db and self.db.options and self.db.options.autoSubcrafts ~= false) then
		return false
	end
	if UnitCastingInfo then
		local castName = UnitCastingInfo("player")
		if (issecretvalue and issecretvalue(castName)) or castName then
			return false
		end
	end
	local queue = self:GetQueue()
	if #queue == 0 then
		return false
	end

	reconcilingSubcrafts = true
	local changed = false

	-- 1. Поджимаем или убираем авто-добавленные подкрафты (autoDynamic), если готовые материалы уже докуплены
	do
		local totalDemand = {}
		local nonDynSupply = {}
		for _, step in ipairs(queue) do
			local rec = self:GetRecipeRecord(step.recipeID)
			if rec then
				if rec.reagents then
					for _, rg in ipairs(rec.reagents) do
						totalDemand[rg.itemID] = (totalDemand[rg.itemID] or 0) + (rg.quantity * (step.count or 1))
					end
				end
				if not step.autoDynamic and rec.outputItemID and rec.outputItemID > 0 then
					nonDynSupply[rec.outputItemID] = (nonDynSupply[rec.outputItemID] or 0) + ((step.count or 1) * (rec.numMade or 1))
				end
			end
		end
		local dynSupply = {}
		for i = #queue, 1, -1 do
			local step = queue[i]
			if step.isSubcraft and step.autoDynamic then
				local rec = self:GetRecipeRecord(step.recipeID)
				local outID = rec and rec.outputItemID
				if outID and outID > 0 then
					local numMade = math.max(1, rec.numMade or 1)
					local need = totalDemand[outID] or 0
					local owned = (self:GetBagCount(outID) or 0) + (self:GetBankCount(outID) or 0)
					local otherSupply = (nonDynSupply[outID] or 0) + (dynSupply[outID] or 0)
					local maxNeededOut = math.max(0, need - owned - otherSupply)
					local maxCrafts = math.ceil(maxNeededOut / numMade)
					if maxCrafts <= 0 then
						table.remove(queue, i)
						changed = true
					elseif maxCrafts < (step.count or 1) then
						step.count = maxCrafts
						dynSupply[outID] = (dynSupply[outID] or 0) + (maxCrafts * numMade)
						changed = true
					else
						dynSupply[outID] = (dynSupply[outID] or 0) + ((step.count or 1) * numMade)
					end
				end
			end
		end
	end

	-- 2. Вставляем/увеличиваем изученные подкрафты, если в сумках уже хватает сырья (поддержка цепочек до 3 уровней)
	local function PlanFromBags(itemID, neededOut, bagPool, visiting, depth)
		if depth >= 3 or neededOut <= 0 then
			return 0, nil
		end
		local prodID, rec = self:FindBestLearnedProducer(itemID, visiting, suppressedSubcrafts)
		if not (prodID and rec) then
			return 0, nil
		end
		visiting[prodID] = true
		local numMade = math.max(1, rec.numMade or 1)
		local targetCrafts = math.ceil(neededOut / numMade)

		-- Быстрый O(1) проход для крафтов, на которые сырьё уже целиком лежит в сумках
		local directCrafts = targetCrafts
		for _, rg in ipairs(rec.reagents) do
			local req = math.max(1, rg.quantity or 1)
			local have = bagPool[rg.itemID] or 0
			directCrafts = math.min(directCrafts, math.floor(have / req))
			if directCrafts <= 0 then
				break
			end
		end
		local actualCrafts = 0
		local subSteps = {}
		if directCrafts > 0 then
			for _, rg in ipairs(rec.reagents) do
				local id = rg.itemID
				bagPool[id] = math.max(0, (bagPool[id] or 0) - directCrafts * (rg.quantity or 1))
			end
			actualCrafts = directCrafts
		end

		-- Для остатка (если нужны рекурсивные подкрафты промежуточного сырья, напр. Железо -> Сталь)
		local remCrafts = targetCrafts - actualCrafts
		if remCrafts > 0 and depth < 2 then
			local simPool = {}
			for k, v in pairs(bagPool) do
				simPool[k] = v
			end
			local recCrafts = 0
			for _ = 1, remCrafts do
				local stepSnap = {}
				for k, v in pairs(simPool) do
					stepSnap[k] = v
				end
				local stepSubs = {}
				local okOne = true
				for _, rg in ipairs(rec.reagents) do
					local id = rg.itemID
					local req = rg.quantity
					local have = stepSnap[id] or 0
					if have >= req then
						stepSnap[id] = have - req
					else
						local short = req - have
						stepSnap[id] = 0
						if self:IsVendorItem(id) then
							okOne = false
							break
						end
						local made, childSubs = PlanFromBags(id, short, stepSnap, visiting, depth + 1)
						if made < short then
							okOne = false
							break
						end
						stepSnap[id] = (stepSnap[id] or 0) + (made - short)
						if childSubs then
							for _, cs in ipairs(childSubs) do
								stepSubs[#stepSubs + 1] = cs
							end
						end
					end
				end
				if not okOne then
					break
				end
				simPool = stepSnap
				for _, cs in ipairs(stepSubs) do
					subSteps[#subSteps + 1] = cs
				end
				recCrafts = recCrafts + 1
			end
			if recCrafts > 0 then
				for k in pairs(bagPool) do
					bagPool[k] = nil
				end
				for k, v in pairs(simPool) do
					bagPool[k] = v
				end
				actualCrafts = actualCrafts + recCrafts
			end
		end
		visiting[prodID] = nil
		if actualCrafts <= 0 then
			return 0, nil
		end
		subSteps[#subSteps + 1] = {
			recipeID = prodID,
			skillLine = rec.skillLine,
			count = actualCrafts,
			isSubcraft = true,
			autoDynamic = true,
		}
		return actualCrafts * numMade, subSteps
	end

	-- Симулируем очередь в порядке выполнения: резервируем уже занятое сырьё и ищем дефициты
	local rawBagPool = {}
	local simHave = {}
	local function GetRawBag(id)
		if rawBagPool[id] == nil then
			rawBagPool[id] = self:GetBagCount(id) or 0
		end
		return rawBagPool[id]
	end
	local function GetSimHave(id)
		if simHave[id] == nil then
			simHave[id] = (self:GetBagCount(id) or 0) + (self:GetBankCount(id) or 0)
		end
		return simHave[id]
	end

	-- Предзаполняем rawBagPool для всех реагентов в сумках, чтобы PlanFromBags видел актуальные остатки
	if self.charDB and self.charDB.bags then
		for id, cnt in pairs(self.charDB.bags) do
			if type(cnt) == "number" and cnt > 0 then
				rawBagPool[id] = cnt
			end
		end
	end

	local idx = 1
	while idx <= #queue do
		local step = queue[idx]
		local rec = self:GetRecipeRecord(step.recipeID)
		local insertedBefore = 0
		if rec and rec.reagents then
			for _, rg in ipairs(rec.reagents) do
				local id = rg.itemID
				local need = rg.quantity * (step.count or 1)
				local avail = math.max(0, GetSimHave(id))
				local take = math.min(avail, need)
				simHave[id] = avail - take
				-- Списываем занятое этим шагом сырьё из rawBagPool (чтобы не посчитать его дважды)
				local bagHave = GetRawBag(id)
				rawBagPool[id] = math.max(0, bagHave - math.min(bagHave, need))

				local deficit = need - take
				if deficit > 0 and not self:IsVendorItem(id) then
					local visiting = { [step.recipeID] = true }
					local made, newSteps = PlanFromBags(id, deficit, rawBagPool, visiting, 0)
					if made > 0 and newSteps then
						-- Схлопываем одинаковые шаги из newSteps с сохранением топологического порядка
						local merged, mergedByID = {}, {}
						for _, nsStep in ipairs(newSteps) do
							local prev = mergedByID[nsStep.recipeID]
							if prev then
								prev.count = prev.count + nsStep.count
							else
								merged[#merged + 1] = nsStep
								mergedByID[nsStep.recipeID] = nsStep
							end
						end
						local minMergeIdx = 1
						for _, addStep in ipairs(merged) do
							local existingBefore = nil
							local existingIdx = nil
							for j = minMergeIdx, idx + insertedBefore - 1 do
								if queue[j].recipeID == addStep.recipeID and queue[j].isSubcraft then
									existingBefore = queue[j]
									existingIdx = j
									break
								end
							end
							if existingBefore then
								existingBefore.count = (existingBefore.count or 1) + addStep.count
								minMergeIdx = existingIdx + 1
							else
								local insPos = idx + insertedBefore
								table.insert(queue, insPos, addStep)
								insertedBefore = insertedBefore + 1
								minMergeIdx = insPos + 1
							end
						end
						simHave[id] = (simHave[id] or 0) + math.max(0, made - deficit)
						changed = true
					end
				end
			end
			if rec.outputItemID and rec.outputItemID > 0 then
				local outQty = (step.count or 1) * (rec.numMade or 1)
				simHave[rec.outputItemID] = GetSimHave(rec.outputItemID) + outQty
			end
		end
		idx = idx + insertedBefore + 1
	end

	reconcilingSubcrafts = false
	return changed
end

function ns:OnInventoryUpdated()
	local qChanged = false
	if self.ReconcileQueueSubcrafts and self:ReconcileQueueSubcrafts() then
		qChanged = true
	end
	if self.SyncAltDelegatedOrders and self:SyncAltDelegatedOrders(false) then
		qChanged = true
	end
	if qChanged then
		self.queueRev = (self.queueRev or 1) + 1
	end
	if self.ScheduleAuctionatorSync then
		self:ScheduleAuctionatorSync(true)
	elseif self.SyncAuctionatorShoppingList then
		self:SyncAuctionatorShoppingList(true, true)
	end
	if self.RefreshVendorBar then
		self:RefreshVendorBar()
	end
	if self.RefreshBankBar then
		self:RefreshBankBar()
	end
	if self.RefreshVisibleUI then
		self:RefreshVisibleUI()
	end
end

-- Отслеживание успешного крафта предмета по UNIT_SPELLCAST_SUCCEEDED (без потери остатка заказа!)
local castFrame = CreateFrame("Frame")
for _, ev in ipairs({
	"UNIT_SPELLCAST_SUCCEEDED",
	"UNIT_SPELLCAST_FAILED",
	"UNIT_SPELLCAST_INTERRUPTED",
}) do
	if castFrame.RegisterUnitEvent then
		pcall(castFrame.RegisterUnitEvent, castFrame, ev, "player")
	else
		pcall(castFrame.RegisterEvent, castFrame, ev)
	end
end

castFrame:SetScript("OnEvent", function(_, event, unit, _, rawSpellID)
	if issecretvalue and (issecretvalue(unit) or issecretvalue(rawSpellID)) then
		return
	end
	if unit ~= "player" then
		return
	end
	local spellID = tonumber(rawSpellID)
	if not spellID then
		return
	end
	if event == "UNIT_SPELLCAST_SUCCEEDED" and spellID then
		local queue = ns:GetQueue()
		local isSubcraft = false
		local matchedIndex = nil
		for i, step in ipairs(queue) do
			if step.recipeID == spellID then
				matchedIndex = i
				isSubcraft = (step.isSubcraft == true)
				break
			end
		end
		-- Крафт рецепта: следом придут сумки и скан профессии, перерисовку окна откладываем до них
		if (matchedIndex or (ns.liveRecipes and ns.liveRecipes[spellID]) or (ns.RecipeData and ns.RecipeData[spellID]))
			and ns.MarkCraftSettle then
			ns:MarkCraftSettle()
		end
		if ns.NotifyModules then
			ns:NotifyModules("OnCraftSucceeded", spellID, isSubcraft)
		end
		if matchedIndex then
			local step = queue[matchedIndex]
			step.count = (step.count or 1) - 1
			if step.count <= 0 then
				table.remove(queue, matchedIndex)
				PromoteOrphanSubcrafts(queue)
			end
			ns:OnQueueUpdated(true)
		end
		if C_Timer and C_Timer.After and ns.GetRecipeCooldownRemaining and ns.RecipeData and ns.RecipeData[spellID] then
			C_Timer.After(0.25, function()
				local cd = ns:GetRecipeCooldownRemaining(spellID)
				if cd and cd > 0 and ns.RefreshVisibleUI then
					ns:RefreshVisibleUI()
				end
			end)
		end
	elseif event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
		if spellID == ns.activeCastRecipeID then
			ns.activeCastRecipeID = nil
		end
	end
end)

