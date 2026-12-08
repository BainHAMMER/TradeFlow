# Technical Changelog (Repo-only)

Detailed implementation notes for developers. End-user release notes live in [CHANGELOG.md](CHANGELOG.md).

## v1.3.0
### RU
- **Встроенный сканер АХ и нативная БД цен (`UI/AhScanner.lua`, `Core/Prices.lua`, `TradeFlow.toc`, `Modules/Profit/Sniper.lua`, `Modules/Demand/DemandAnalyzer.lua`):** плашка `TradeFlowAhScanBar` над `AuctionHouseFrame`, режимы `StartCraftPriceScan(onlyMyProfs)` (`SearchForItemKeys`, чанки по 100, `MakeItemKey`) и `StartFullAhScan()` (`ReplicateItems` + `ProcessReplicateSlice` по 2500 лотов за кадр с проверкой `ItemCommodityStatus`); `RecordScannedPrices`, `GetNativePriceStats`, `PruneNativePriceDB` (30д `ahPrices` + 28д `priceHistory` раздельно в `realmDB` и `realmDB.neutral`), поднятие `AUCTIONATOR_DAY_0_FALLBACK` выше `PruneNativePriceDB`, приоритет свежих нативных цен в `GetAuctionPrice` и бэкфилл истории в `GetItemPriceHistory`; взаимные блокировки `IsAhScanActive`, `CancelActiveSnipeScan`, `AbortActiveDemandScan`, пропуск `ProcessBrowseResults` и `RequestTopSnipeHitDetails` во время скана.
- **Межальтовая очередь подкрафтов (`Core/Queue.lua`, `UI/QueueView.lua`, `UI/MainFrame.lua`):** декларативная `ns:SyncAltDelegatedOrders(notify)` (в `OnQueueUpdated`, `OnInventoryUpdated` и чекбоксах `profitIncludeAlts`/`autoSubcrafts`), `FindBestAltProducer`, `IsSoulboundItemID`, 2-уровневый `ExpandOnAlt`, защита от циклов (`not cmd.forAlt`), `ns:GetAltQueuedCount(itemID)` с вычетом из `toBuy`, бейджи `QUEUE_FOR_ALT_BADGE` и `SHOPPING_ALT_QUEUE_INFO`.
- **Переключатель рынка в шапке и изоляция записи (`Core/Core.lua`, `Core/Prices.lua`, `UI/MainFrame.lua`, `Modules/Demand/DemandAnalyzer.lua`):** `ns:GetLiveAuctionMarketDB()`, `ns:SetNeutralMarketView(active)`, `ns:ToggleNeutralMarketView()`, кнопка `neutralMarketBtn` (`78x22` слева от `blizzBtn`, `RefreshNeutralMarketButton`), разделение чтения (`GetMarketDB`) и записи (`GetLiveAuctionMarketDB`), защита `RunDemandScan` при расхождении `liveNeutral ~= viewNeutral`.
- **Асинхронный поиск предметов по имени (`Modules/Profit/Sniper.lua`, `Modules/Demand/DemandAnalyzer.lua`, `Modules/Profit/ProfitView.lua`):** расширение `ResolveItemIDFromInput(input, collectUncached)` на все локальные пулы + `Auctionator.Database.db` через неблокирующий `GetItemNameByID`, добавление `ResolveItemIDFromInputAsync` (порции по 50 ID / 0.05с через `RequestLoadItemDataByID` + `ITEM_DATA_LOAD_RESULT` с `issecretvalue` и `itemResolveToken`), очистка полей по `onDone`.
- **Штраф «Самообеспечения» (`Core/Planner.lua`):** замена плоского `toBuy * 10000000` на единый порог `+500000` (`hasNonSelf`) + `toBuy * effUnit * 20` (пол `10000c` только для предметов без цены).

### EN
- **Built-in AH Scanner & Native Price DB (`UI/AhScanner.lua`, `Core/Prices.lua`, `TradeFlow.toc`, `Modules/Profit/Sniper.lua`, `Modules/Demand/DemandAnalyzer.lua`):** `TradeFlowAhScanBar` above `AuctionHouseFrame` with `StartCraftPriceScan(onlyMyProfs)` (`SearchForItemKeys`, 100-item chunks, `MakeItemKey`) and `StartFullAhScan()` (`ReplicateItems` + 2500-item `ProcessReplicateSlice` with `ItemCommodityStatus` check); `RecordScannedPrices`, `GetNativePriceStats`, `PruneNativePriceDB` (30d `ahPrices` + 28d `priceHistory` separately in `realmDB` and `realmDB.neutral`), hoisted `AUCTIONATOR_DAY_0_FALLBACK`, native-first freshness selection in `GetAuctionPrice` and history merge in `GetItemPriceHistory`; mutual guards (`IsAhScanActive`, `CancelActiveSnipeScan`, `AbortActiveDemandScan`), skipping `ProcessBrowseResults` and `RequestTopSnipeHitDetails` mid-scan.
- **Cross-Alt Subcraft Delegation (`Core/Queue.lua`, `UI/QueueView.lua`, `UI/MainFrame.lua`):** declarative `ns:SyncAltDelegatedOrders(notify)` on queue/inventory/setting changes, `FindBestAltProducer`, `IsSoulboundItemID`, 2-level `ExpandOnAlt`, cycle guard (`not cmd.forAlt`), `ns:GetAltQueuedCount(itemID)` deducted from `toBuy`, and `QUEUE_FOR_ALT_BADGE`/`SHOPPING_ALT_QUEUE_INFO` UI badges.
- **Header Market Switcher & Write-DB Isolation (`Core/Core.lua`, `Core/Prices.lua`, `UI/MainFrame.lua`, `Modules/Demand/DemandAnalyzer.lua`):** `GetLiveAuctionMarketDB()`, `SetNeutralMarketView()`, `ToggleNeutralMarketView()`, `neutralMarketBtn` (`78x22` left of `blizzBtn`), read/write DB separation, and `RunDemandScan` live-vs-view guard.
- **Async Cold-Cache Item Name Lookup (`Modules/Profit/Sniper.lua`, `Modules/Demand/DemandAnalyzer.lua`, `Modules/Profit/ProfitView.lua`):** non-flooding `GetItemNameByID` across all pools + `Auctionator.Database.db` plus paced `ResolveItemIDFromInputAsync` (50 IDs / 0.05s via `RequestLoadItemDataByID` + `ITEM_DATA_LOAD_RESULT` with `issecretvalue` & token cancellation) and `onDone` EditBox clearing.
- **Self-Found AH Fallback Penalty (`Core/Planner.lua`):** replaced flat `toBuy * 10000000` with base `+500000` (`hasNonSelf`) + cost-proportional `toBuy * effUnit * 20` (`10000c` floor for unpriced items only).

---

## v1.2.0
### RU
- **Модуль `DemandAnalyzer` (`Modules/Demand/DemandAnalyzer.lua`, `TradeFlow.toc`, `Modules/Profit/ProfitView.lua`):** пакетный скан через `C_AuctionHouse.SearchForItemKeys` + `MakeItemKey` с ожиданием троттлинга, взаимной блокировкой со Снайпером (`IsSnipeBatchActive` / `IsSnipeQueryActive` / `IsDemandScanActive`), защитой от чужих `BROWSE_RESULTS`, 1-минутным авто-сканом (`DEMAND_AUTOSCAN_INTERVAL = 60`), кольцевым буфером истории (`30` замеров), учётом `dropScans`/оборота/`ownSoldUnits`/`undercuts`, бэйджами `[авто]`/`[вручную]`, `BuildPinnedSet` с защитой избранного/ручных целей и `demandWatchExcluded`, кэшем `autoFillCache` по `profitCacheRev`, сортировкой `demand` (с откатом при отключённом модуле) и фильтром `onlyHot`, `BindItemInputBox` (ID/название/Shift-клик/drag-and-drop).
- **Нейтральный АХ (`Core/Core.lua`, `Core/Prices.lua`, `Modules/Profit/ProfitEngine.lua`, `Modules/Profit/ProfitLog.lua`, `Modules/Profit/Sniper.lua`, `UI/MainFrame.lua`):** `DetectNeutralAuctioneer()` (без `UnitExists("target")`), сброс сессии при смене зоны, `GetActiveAuctionCut()` (`0.15` vs `0.05`), опция `separateNeutralAhDB` с `GetMarketDB()` и `GetAuctionPrice(itemID, ignoreNeutral)`, изоляция Снайпера (`GetFactionSnipeReferencePrice` + пауза скана на нейтральном АХ при раздельной БД) и маршрутизация почтовых продаж в `ProfitLog` по фактической комиссии (`saleBase` с приоритетом `iBid`).
- **Сглаживание истории цен и прунинг `SavedVariables` (`Core/Prices.lua`, `Core/Core.lua`, `UI/PriceChart.lua`):** винзоризация по Тьюки IQR в `GetItemPriceAnalysis` (отсекает разовые всплески даже при `n=4`, сохраняет 20-дневные рейдовые циклы), верификация `outputItemID` для линии `craftCost` в `ProfitView`, `PruneAhStockDB` по всем реалмам и нейтральной БД с сохранением целей `demandWatch`, раздельные ключи дедупликации `priceTimeSlots` и очистка нулевых `sellPrices`.
- **Лог заработка и забор из банка (`Modules/Profit/ProfitLog.lua`, `Modules/Profit/ProfitView.lua`, `Core/Queue.lua`, `UI/VendorAuction.lua`):** `ShouldIncludeAltsInLog()`, `MatchesAltLogFilter()`, `GetProfitLogCount(mode)` (с `TrimCashflowLog`), по-персонажные архивы `arch.byChar[charKey]` в `TrimCraftLog`/`TrimCashflowLog` и фильтрация `GetPendingAhGoldSummary`; в `QueueAddRecipe` правило `canFromHave` применено к `planChoice == false`; `InsertOrMergeStep(..., newConsumerStart)` исключает перехват новых подкрафтов ранними шагами; `CollectBankMatches` работает по `item.missing` напрямую, `WithdrawBankShoppingList` вызывает `ScanBagsNow(true)`, переносит целые стаки до сплитов, ведёт `remainingByItem`, поднимает `maxSteps` и повторяет сбойные сплиты (`moveRetries < 2`) без обрыва очереди.

### EN
- **`DemandAnalyzer` Module (`Modules/Demand/DemandAnalyzer.lua`, `TradeFlow.toc`, `Modules/Profit/ProfitView.lua`):** batch AH sampling via `C_AuctionHouse.SearchForItemKeys` + `MakeItemKey` with throttle waiting, mutual Sniper collision guards (`IsSnipeBatchActive` / `IsSnipeQueryActive` / `IsDemandScanActive`), foreign browse protection, 1-minute auto-scan, 30-sample ring buffer, `dropScans`/turnover/`ownSoldUnits`/`undercuts` scoring, `[auto]`/`[manual]` badges, `BuildPinnedSet` & `demandWatchExcluded`, `profitCacheRev`-keyed `autoFillCache`, `demand` sort with disabled fallback, `onlyHot` filter, and shared `BindItemInputBox`.
- **Neutral AH (`Core/Core.lua`, `Core/Prices.lua`, `Modules/Profit/ProfitEngine.lua`, `Modules/Profit/ProfitLog.lua`, `Modules/Profit/Sniper.lua`, `UI/MainFrame.lua`):** `DetectNeutralAuctioneer()` (without `UnitExists("target")`), zone-change reset, `GetActiveAuctionCut()` (`0.15` vs `0.05`), `separateNeutralAhDB` with `GetMarketDB()` and `GetAuctionPrice(itemID, ignoreNeutral)`, Sniper isolation (`GetFactionSnipeReferencePrice` + scan guard), and bid-first invoice routing in `ProfitLog`.
- **Price Spike Smoothing & `SavedVariables` Compaction (`Core/Prices.lua`, `Core/Core.lua`, `UI/PriceChart.lua`):** Tukey IQR winsorizer in `GetItemPriceAnalysis`, `outputItemID`-verified `craftCost` chart lookup, multi-realm + neutral `PruneAhStockDB` preserving `demandWatch`, separated `priceTimeSlots` dedup keys, and zero `sellPrices` cleanup.
- **Profit Log Alts Filter & Bank Withdrawal (`Modules/Profit/ProfitLog.lua`, `Modules/Profit/ProfitView.lua`, `Core/Queue.lua`, `UI/VendorAuction.lua`):** `ShouldIncludeAltsInLog()`, `MatchesAltLogFilter()`, `GetProfitLogCount(mode)` (with `TrimCashflowLog`), `arch.byChar[charKey]` in `TrimCraftLog`/`TrimCashflowLog`, and filtered `GetPendingAhGoldSummary`; `canFromHave` cap applied to `planChoice == false` in `QueueAddRecipe`; `InsertOrMergeStep(..., newConsumerStart)` prevents subcraft hijacking; `CollectBankMatches` scans live bank slots against `item.missing` directly; `WithdrawBankShoppingList` refreshes bags via `ScanBagsNow(true)`, moves full stacks before splits, tracks `remainingByItem`, scales `maxSteps`, and retries transient split failures (`moveRetries < 2`) without aborting other items.

---

## v1.1.0
### RU
- **Централизация UI/Core-хелперов (`Core/Core.lua`, `Core/Prices.lua`, `UI/*.lua`, `Modules/Profit/*.lua`):** вынесены `ns.StylePanel`, `ns.CreateCheckButton` (с фолбэком ширины при `GetStringWidth() < 20`), `ns.CreateDialogFrame`, `ns.CreateListScrollBar`, `ns.AttachTooltip`, `ns.Utf8Lower`, `ns.IsAuctionHouseOpen`, `ns.HasAuctionator`, `ns.GetMerchantSlotItemID/Info`; `CreateAttachedBar` в `VendorAuction.lua`; `NormalizeMoneyString` в `Sniper.lua`; убран дубль `ns:OnMerchantShow()` в `Prices.lua`.
- **Производительность (`Core/Queue.lua`, `Modules/Profit/Sniper.lua`, `UI/MainFrame.lua`, `UI/QueueView.lua`):** кэш `shoppingListCache` и `snipeQueueRemCache` по `(invRev, queueRev, GetPriceRevision(), snipePendingRev)`; дебаунс поиска (`searchDebounceGen`, `0.10s`) с проверкой текста до `GetRecipeCraftCounts` и `RefreshRecipeList(fromLeftFilter)`; лёгкий тик кулдаунов (`RenderQueueOrShoppingRows`); кэш `row._layoutMode` в `QueueView`.
- **Собирательные и классовые профессии (`Core/Core.lua`, `UI/MainFrame.lua`):** снят whitelist по `PROF_SPELLS` в `ScanPlayerProfessions`, `ScanActiveTradeSkill` (`fromTradeSkill`, безопасный `pcall` для `GetTradeSkillTexture`, регистрация живых рецептов в `RecipesBySkill`) и `GetActiveClientSkillLine`; добавлен `ResolveProfessionSpellID` по `spellOffset`/`numAbilities`; расширен ряд кнопок в шапке до 8 с адаптивным шагом (`30/27/24px`).
- **Режим «Самообеспечение» (`Core/Planner.lua`, `UI/RouteView.lua`):** `GATHER_ITEM_TO_PROF` (`186/182/393/356`), рекурсивный `IsSelfGatherable` с защитой от циклов до `gatherCache`, 3-позиционный переключатель `routePriority` (`speed/profit/self`), обнуление стоимости АХ для собственных и добываемых материалов в `EvalStateBuyCost` и финальном подсчёте шагов.
- **Снайпер, Очередь, Лог и Торговец (`Modules/Profit/Sniper.lua`, `Modules/Profit/ProfitLog.lua`, `Core/Queue.lua`, `UI/VendorAuction.lua`):** `ImportShoppingToSnipe`/`GetRecipeSnipePreview` обрабатывают `source ~= "vendor"` и `isSubcraft`-полуфабрикаты; `GetSnipeQueueRemaining` считает `subNeed` по `queueConsumerNeedByItem - nonSubProd - owned`; авто-подкрафт дороже АХ в `QueueAddRecipe` ограничен `canFromHave`; `ScanOwnedAuctionsPending` не умножает `buyoutAmount` на `qty` для `status == Sold`; проверка `GetMoney()` в `BuyVendorShoppingList` и `LearnQueuedTrainerRecipes`.

### EN
- **Shared UI/Core Helpers (`Core/Core.lua`, `Core/Prices.lua`, `UI/*.lua`, `Modules/Profit/*.lua`):** centralized `ns.StylePanel`, `ns.CreateCheckButton` (with `GetStringWidth() < 20` fallback), `ns.CreateDialogFrame`, `ns.CreateListScrollBar`, `ns.AttachTooltip`, `ns.Utf8Lower`, `ns.IsAuctionHouseOpen`, `ns.HasAuctionator`, `ns.GetMerchantSlotItemID/Info`; `CreateAttachedBar` in `VendorAuction.lua`; `NormalizeMoneyString` in `Sniper.lua`; removed duplicate `MERCHANT_SHOW -> OnMerchantShow()` in `Prices.lua`.
- **Performance (`Core/Queue.lua`, `Modules/Profit/Sniper.lua`, `UI/MainFrame.lua`, `UI/QueueView.lua`):** revision-keyed `shoppingListCache` & `snipeQueueRemCache` using `GetPriceRevision()`; `0.10s` debounced search with text-before-craft-counts and `fromLeftFilter`; lightweight cooldown tick (`RenderQueueOrShoppingRows`); `row._layoutMode` cache in `QueueView`.
- **Gathering & Class Professions (`Core/Core.lua`, `UI/MainFrame.lua`):** removed `PROF_SPELLS` whitelist from `ScanPlayerProfessions`, `ScanActiveTradeSkill` (`fromTradeSkill`, guarded `GetTradeSkillTexture`, live recipe registration in `RecipesBySkill`), and `GetActiveClientSkillLine`; added `ResolveProfessionSpellID` via `spellOffset`/`numAbilities`; expanded header to 8 adaptive profession buttons (`30/27/24px`).
- **Self-Found Planner Mode (`Core/Planner.lua`, `UI/RouteView.lua`):** added `GATHER_ITEM_TO_PROF` (`186/182/393/356`), cycle-safe recursive `IsSelfGatherable`, 3-way `routePriority` (`speed/profit/self`), and zeroed AH cost for owned/self-gatherable materials in both beam evaluation and final step totals.
- **Sniper, Queue, ProfitLog & Vendor Fixes (`Modules/Profit/Sniper.lua`, `Modules/Profit/ProfitLog.lua`, `Core/Queue.lua`, `UI/VendorAuction.lua`):** `ImportShoppingToSnipe`/`GetRecipeSnipePreview` handle unpriced non-vendor items & `isSubcraft` intermediates; `GetSnipeQueueRemaining` bounds `subNeed` by `queueConsumerNeedByItem - nonSubProd - owned`; `QueueAddRecipe` caps costlier-than-AH auto-subcrafts to `canFromHave`; `ScanOwnedAuctionsPending` uses `amt` directly for `status == Sold`; added `GetMoney()` checks to vendor/trainer actions.

---

## v1.0.19
### RU
- **График цен и 4-слотовая статистика (`Core/Prices.lua`, `UI/PriceChart.lua`, `UI/MainFrame.lua`, `TradeFlow.toc`):** `ns:GetItemPriceHistory(itemID, 21)` читает `Auctionator.Database.db` / `AUCTIONATOR_PRICE_DATABASE` (`h`/`l`/`a`, `SCAN_DAY_0`); `RecordPriceTimeSlot` сохраняет компактные EMA-бакеты по 4 слотам суток в `realmDB.priceTimeSlots` (лимит 400 предметов, дедуп 30 мин); `ns:GetItemPriceAnalysis` считает сигнал `±10%`, лучший/худший день недели и слот суток; `TradeFlowPriceChartFrame` рисует кривую (`CreateLine` + фолбэк-бары), ориентиры `avgPrice`/`craftCost`, закрывается вместе с `MainFrame` и обновляет локализацию при смене языка.
- **Лимитер Снайпера по очереди и расширение сырья (`Modules/Profit/Sniper.lua`, `Modules/Profit/ProfitLog.lua`, `Core/Core.lua`, `Core/Queue.lua`):** опция `snipeLimitByQueue`, хранилище `charDB.snipeQueuePending`, 3-слойная сверка (`BAG_UPDATE_DELAYED`/`BANKFRAME_OPENED`/`PLAYERBANKSLOTS_CHANGED`, `MAIL_INBOX_UPDATE`, `AUCTION_HOUSE_SHOW` с `ScanBagsNow`); общий `ns:FindBestLearnedProducer(itemID, visited, skipSet)`, `ExpandLearnedRawReagents` и `ComputeIndirectRawNeed`; умная 5-уровневая сортировка целей в `ProfitView.lua`; удаление рудиментного `SyncSnipeShoppingList` с одноразовой очисткой `CleanupLegacySnipeShoppingList`; миграция `_migratedSnipeAutoScanOff`; сброс `confirmingAhComm = nil` в хуке `ConfirmCommoditiesPurchase`.
- **Динамические подкрафты и Список покупок (`Core/Queue.lua`, `UI/QueueView.lua`):** `ns:ReconcileQueueSubcrafts()` с `O(1)` fast-path для прямых крафтов из сумок, рекурсивным планированием цепочек до 3 уровней, защитой топологического порядка `minMergeIdx`, поджатием `autoDynamic` и `suppressedSubcrafts` при ручном удалении; `GetShoppingList()` вычитает `GetPendingMailCount` (`toBuy = max(0, missing - inBank - inMail)`), `QueueView` показывает `| Почта: N` и скрывает альтов при `profitIncludeAlts ~= true`.
- **Pending-голда в Логе (`Modules/Profit/ProfitLog.lua`, `Modules/Profit/ProfitView.lua`):** `OWNED_AUCTIONS_UPDATED` (`QueryOwnedAuctions`) + `ScanMailPendingGold()` → `realmDB.pendingAhGold` и `ns:GetPendingAhGoldSummary()` с защитой от двойного учёта 1ч-транзита и почты; 3 графы (`На АХ`, `В пути`, `В почте`) в шапке Лога; forward-declaration `local RefreshProfitLogUI`.
- **Реорганизация Настроек (`UI/MainFrame.lua`, `Modules/Profit/ProfitView.lua`):** `deductVendorInRoute`, `autoSubcrafts` (с вызовом `ReconcileQueueSubcrafts` + `OnQueueUpdated`) и `profitIncludeAlts` перенесены в `TradeFlowSettingsFrame`.

### EN
- **Price History Chart & 4-Slot Time-of-Day Stats (`Core/Prices.lua`, `UI/PriceChart.lua`, `UI/MainFrame.lua`, `TradeFlow.toc`):** `ns:GetItemPriceHistory(itemID, 21)` reads `Auctionator.Database.db` / `AUCTIONATOR_PRICE_DATABASE`; `RecordPriceTimeSlot` tracks 4 daily EMA buckets in `realmDB.priceTimeSlots` (400-item cap, 30m dedup); `ns:GetItemPriceAnalysis` computes `±10%` signal, best/worst weekday & time-of-day slot; `TradeFlowPriceChartFrame` renders trend lines (`CreateLine` + bar fallback), `avgPrice`/`craftCost` overlays, closes with `MainFrame`, and refreshes locale strings.
- **Queue-Capped Sniper & Raw Reagent Expansion (`Modules/Profit/Sniper.lua`, `Modules/Profit/ProfitLog.lua`, `Core/Core.lua`, `Core/Queue.lua`):** `snipeLimitByQueue`, `charDB.snipeQueuePending` with 3-layer bag/bank/mail/AH reconciliation; shared `ns:FindBestLearnedProducer`, `ExpandLearnedRawReagents`, and `ComputeIndirectRawNeed`; 5-tier smart Sniper sorting; removed legacy `SyncSnipeShoppingList` with one-time `CleanupLegacySnipeShoppingList`; `_migratedSnipeAutoScanOff` migration; `confirmingAhComm = nil` reset in `ConfirmCommoditiesPurchase`.
- **Dynamic Subcraft Reconciliation & Mail-Aware Shopping (`Core/Queue.lua`, `UI/QueueView.lua`):** `ns:ReconcileQueueSubcrafts()` with `O(1)` leaf fast-path, 3-level recursive planning, topological `minMergeIdx` guard, `autoDynamic` trimming, and manual-delete `suppressedSubcrafts`; `GetShoppingList()` subtracts `GetPendingMailCount`, `QueueView` displays `| Mail: N` and hides alts unless `profitIncludeAlts == true`.
- **Pending AH Gold Columns (`Modules/Profit/ProfitLog.lua`, `Modules/Profit/ProfitView.lua`):** `OWNED_AUCTIONS_UPDATED` + `ScanMailPendingGold()` → `realmDB.pendingAhGold` and `ns:GetPendingAhGoldSummary()` with 1h transit/mail dedup; 3 separate columns (`On AH`, `In transit`, `In mail`) in log header; forward-declared `local RefreshProfitLogUI`.
- **Global Settings Consolidation (`UI/MainFrame.lua`, `Modules/Profit/ProfitView.lua`):** moved `deductVendorInRoute`, `autoSubcrafts`, and `profitIncludeAlts` into `TradeFlowSettingsFrame`.

---

## v1.0.18
### RU
- **Надёжный трекинг покупок товаров АХ (`ProfitLog.lua`, `Sniper.lua`):** добавлен хук `C_AuctionHouse.ConfirmCommoditiesPurchase` с отдельной структурой `confirmingAhComm` (не сбрасывается хуком `CancelCommoditiesPurchase`) и замером реального списания голды через `PLAYER_MONEY` (`moneyBefore - curM`, вычитается из `ahSpent` для депозитов); добавлен `ns:GetPendingSnipeCommodityQuote()` в `Sniper.lua` для подхвата квоты снайпера при подтверждении через внешний попап Blizzard; увеличены окна `COMMODITY_PRICE_UPDATED` (30с) и фолбэка `pendingAhComm` (60с).
- **24ч окно подробной Кассы + архив итогов (`ProfitLog.lua`, `Locales/ruRU.lua`, `Locales/enUS.lua`):** `CASHFLOW_RETENTION_SECONDS = 86400`, `GetRolling24hTimestamp()`, `TrimCashflowLog` (свёртывает записи старше 24ч или сверх `MAX_CASHFLOW_ENTRIES = 1000` в `realmDB.cashflowArchive`) и `TrimCraftLog` (свёртывает записи сверх `MAX_LOG_ENTRIES = 500` в `realmDB.profitArchive`); `GetProfitLogSummary` добавляет архивные суммы в режим «Всё время», `ClearProfitLog` сбрасывает архивы; `PROFIT_LOG_TODAY` обновлён на «За 24ч» / «Last 24h».

### EN
- **Reliable AH Commodity Purchase Tracking (`ProfitLog.lua`, `Sniper.lua`):** hooked `C_AuctionHouse.ConfirmCommoditiesPurchase` into a separate `confirmingAhComm` queue (immune to `CancelCommoditiesPurchase`) with exact wallet delta tracking via `PLAYER_MONEY` (`moneyBefore - curM`, excluded from deposit `ahSpent`); added `ns:GetPendingSnipeCommodityQuote()` in `Sniper.lua` so sniper quotes confirmed via Blizzard's BuyDialog are captured; widened `COMMODITY_PRICE_UPDATED` (30s) and fallback `pendingAhComm` (60s) windows.
- **24h Rolling Cashflow Retention & All-Time Archive (`ProfitLog.lua`, `Locales/ruRU.lua`, `Locales/enUS.lua`):** added `CASHFLOW_RETENTION_SECONDS = 86400`, `GetRolling24hTimestamp()`, `TrimCashflowLog` (rolls entries older than 24h or past `MAX_CASHFLOW_ENTRIES = 1000` into `realmDB.cashflowArchive`), and `TrimCraftLog` (rolls entries past `MAX_LOG_ENTRIES = 500` into `realmDB.profitArchive`); `GetProfitLogSummary` merges archives for All-Time totals, `ClearProfitLog` clears archives, and `PROFIT_LOG_TODAY` updated to "За 24ч" / "Last 24h".

---

## v1.0.17
### RU
- **Синхронизация активной профессии, боя и прокси:** `GetActiveClientSkillLine()` и `IsClientRecipeReady()` проверяют `IsTradeSkillReady`/`IsTradeSkillLinked`/`IsTradeSkillGuild`; `TradeFlowSecureProfProxy` переведён на `DIALOG` с очисткой в `OnCombatEnded`; `PLAYER_REGEN_ENABLED` очищает `SPACE` override и дожимает `SuppressBlizzardFrame`; `ScanPlayerProfessions()` итерирует `1..7` вместо `ipairs` (исправляет `nil`-дырку `p3` для Кулинарии/Первой помощи).
- **Защита от secret values (`issecretvalue`):** `ns.SafeNumber`/`ns.SafeString` в `Core.lua`, `RegisterUnitEvent(..., "player")` + `issecretvalue` в `Queue.lua` и `ProfitLog.lua` (`UNIT_SPELLCAST_*`, `CHAT_MSG_LOOT`), `IsPlayerCasting()` в `VendorAuction.lua`, `UnitPosition` в `Sources.lua`.
- **Торговец, банк, тренер, цены:** `BuyVendorShoppingList` (`PumpBuyCalls`, `vendorBuyToken`, проверка `GetMerchantSlotItemID`, `RunSafe`, отмена на `MERCHANT_CLOSED`), `FinishBankWithdraw` держит лок до конца `ReportActual`, `splitAttempted` guard, `actualSpent` guard у тренера, `BAG_UPDATE_DELAYED` без лишнего `OnMerchantShow`, синхронный скан банка на `BANKFRAME_OPENED`/`PLAYERBANKSLOTS_CHANGED`, `price / qty` guard в `Prices.lua`.
- **Снайпер и Профит:** `local L = ns.L` в `ProfitLog.lua`, `OnExternalCommodityPurchase` до `HasAuctionator`, `snipeAutoScan = false` по умолчанию + пауза на вкладках продажи и `AUCTION_HOUSE_AUCTION_CREATED`, `lastEmaStockTs` дедупликация EMA, таймауты до вызовов `C_AuctionHouse` и сброс `buyApiDepth`, `shownP = max(unitP, effUnit)`.

### EN
- **Profession Sync, Combat & Proxy:** `IsTradeSkillReady`/`Linked`/`Guild` checks in `GetActiveClientSkillLine` & `IsClientRecipeReady`; `TradeFlowSecureProfProxy` on `DIALOG` with `OnCombatEnded` cleanup; `PLAYER_REGEN_ENABLED` retries `ClearReplaceEnchantSpace` and `SuppressBlizzardFrame`; `ScanPlayerProfessions()` loops `1..7` instead of `ipairs`.
- **Secret Value Guards:** `ns.SafeNumber`/`ns.SafeString`, `RegisterUnitEvent` + `issecretvalue` in `Queue.lua`, `ProfitLog.lua`, `VendorAuction.lua`, and `Sources.lua`.
- **Vendor, Bank, Trainer & Prices:** Paced `BuyVendorShoppingList` with token/slot/pcall/close guards; `FinishBankWithdraw` lock held until `ReportActual`; `splitAttempted` & trainer `actualSpent` guards; synchronous bank scan on `BANKFRAME_OPENED`/`PLAYERBANKSLOTS_CHANGED`; `Prices.lua` `qty` guard.
- **Sniper & Profit:** Fixed missing `local L = ns.L` in `ProfitLog.lua`; `OnExternalCommodityPurchase` without Auctionator; `snipeAutoScan = false` default + Sell-tab/`AUCTION_HOUSE_AUCTION_CREATED` pause; `lastEmaStockTs` EMA dedup; timeout-before-call & `buyApiDepth` reset; `shownP` fix.

---

## v1.0.16
### RU
- **Быстрый батч-скан Снайпера:** `C_AuctionHouse.SearchForItemKeys` (чанки по 100, `AUCTION_HOUSE_BROWSE_RESULTS_UPDATED`/`ADDED`, `HasFullBrowseResults`/`RequestMoreBrowseResults`, фолбэк на `Auctionator.API.v1.MultiSearchAdvanced`), обход 5с троттлинга в `Core/Prices.lua` (`ProcessBrowseResults`) для активного батча и очистка пропавших хитов.
- **Периодический авто-скан и дозагрузка стакана:** тикер `ScheduleNextSnipeAutoScan` (`1–15s`, `snipeAutoScanInterval`) с защитами `pendingBuy`, `IsThrottledMessageSystemReady`, `lastExternalAhActivityAt`; `RequestTopSnipeHitDetails` (`SendSearchQuery`, 3с таймаут по `detailQueryToken`, `SNIPE_BUY_WAIT` на кнопке до прихода `COMMODITY_SEARCH_RESULTS_UPDATED`).
- **EMA авто-подстройка и управление целями:** `UpdateSnipeMarketEMA` (`alpha=0.25`, `EMA_SAMPLE_INTERVAL=15s`, `EMA_LOW_STREAK_THRESHOLD=4`, `EMA_MAX_UP_MULT=1.5`), `GetSnipeLiveMarketPrice`, `SetSnipeTargetEnabled`, инлайн-`priceBox` с `editingItemID` защитой при скролле/пересортировке, `ResetSnipeTargetPin`, синхронизация `snipeDiscountPct` (`5–80%`).
- **UI и упаковка:** сохранение `windowPos` (`absRight`/`absTop`, `ApplyUIScale(skipSave)`), `TradeFlowMainFrame` переведён на `HIGH` + динамический `FrameLevel + 20` для `TradeFlowSecureProfProxy`, `d.cooldownText` в шапке деталей, тултипы для всех опций `ToggleSettingsFrame` и модулей (`settingsTipKey`), `CHANGELOG_TECH.md` добавлен в `.pkgmeta` `ignore`.

### EN
- **Fast Batch Sniper Scan:** Native `C_AuctionHouse.SearchForItemKeys` (100-item chunks, pagination via `AUCTION_HOUSE_BROWSE_RESULTS_ADDED`, fallback to `MultiSearchAdvanced`), batch-aware `ProcessBrowseResults` in `Core/Prices.lua`, and stale-hit clearing.
- **Periodic Auto-Scan & Hit Breakdown:** `ScheduleNextSnipeAutoScan` (`1–15s`) with `pendingBuy`/throttle/external-activity guards; `RequestTopSnipeHitDetails` (`SendSearchQuery` + 3s `detailQueryToken` guard + `SNIPE_BUY_WAIT` state).
- **EMA Repricing & Target Controls:** `UpdateSnipeMarketEMA`, `GetSnipeLiveMarketPrice`, per-item `enabled` toggle, inline `priceBox` with `editingItemID` scroll/re-sort safety, `ResetSnipeTargetPin`, and dynamic `snipeDiscountPct`.
- **UI & Packaging:** Scale-independent `windowPos` persistence (`ApplyUIScale(skipSave)`), `HIGH` strata on `TradeFlowMainFrame` + dynamic `FrameLevel + 20` on `TradeFlowSecureProfProxy`, `d.cooldownText` header anchor, Settings tooltips (`settingsTipKey`), and `.pkgmeta` ignore for `CHANGELOG_TECH.md`.

---

## v1.0.15
### RU
- **Оптимизация производительности (устранена просадка FPS после крафта):**
  - Перерисовка окна после крафта из очереди объединена в один проход вместо трёх (дебаунс по затишью + окно ожидания сумок и скана профессии), записи `liveRecipes` обновляются на месте без лишних сбросов кэша, добавлено кэширование расчёта докрафта промежуточных реагентов (спасибо `frostmx`, PR #7).
- **Кулдауны на крафты:**
  - Базовое время восстановления рецепта (`GetSpellBaseCooldown`) отображается ещё до крафта (янтарный бейдж `[КД: ...]` в списке рецептов, строка в деталях и тултипе).
  - Активные таймеры КД обновляются в реальном времени (1с тикер, перерисовка только при изменении отформатированного текста без мутации SavedVariables).
- **Умный забор материалов из банка:**
  - Подбор стаков сначала забирает наибольшие целые стаки `<=` нехватки, а на финальный остаток безопасно отделяет ровно нужное количество из наименьшего стака (`SplitContainerItem` с защитой от залоченных слотов, резервированием слотов назначения и фоллбэком на `UseContainerItem`).
- **Экономика, Доход/ч и «Касса»:**
  - В `EvaluateGoldPerHour` при сбыте через распыление учитывается время каста «Распыления» (spell `13262`, fallback `3.0s`), с автоматическим сравнением против более быстрых каналов (`vendor`/`ah`).
  - Исправлен `ns.GetSkillUpReturn` при снятой галке «Продажа торговцу» — вычитается лучшая доступная выручка (включая аукцион `-5%`).
  - В режиме «Касса» скрыта подпись `*/шт.` для `ah_deposit` и строк с `unitP == 0`.

### EN
- **Performance Optimization:** Coalesced post-craft `RefreshVisibleUI` via trailing debounce + `MarkCraftSettle`, in-place `liveRecipes` updates, and `GetCraftableReagentCount`/`GetCraftableReagentFromPool` caching (PR #7 by `frostmx`).
- **Recipe Cooldowns:** Added `GetSpellBaseCooldown` display before crafting and a 1s live cooldown ticker with text-diffing.
- **Smart Bank Withdrawal:** Largest whole stacks `<= rem` first, then lock-guarded `SplitContainerItem` + reverse bag-slot reservation + `UseContainerItem` fallback.
- **Economy, Gold/hr & Cashflow:** Included Disenchant cast time (`13262`) in `EvaluateGoldPerHour`, fixed `GetSkillUpReturn` when `Sell to vendor` is unchecked, and hid `/ea` on `ah_deposit` and `0c/ea` rows.

---

## v1.0.14
### RU
- **Кулдауны на крафты:** отображение оставшегося КД в списке (`[КД: ...]`), деталях, тултипе и очереди (`На КД (...)`); блокировка кнопки «Создать».
- **Учёт залогов АХ в «Кассе»:** хуки `PostItem`/`PostCommodity` + точное сопоставление `PLAYER_MONEY`; возврат залога в письме с АХ автоматически сводит итог к `цена - 5%`.
- **Исправления UI:** `DetachSecureProfProxy` скрывает `GameTooltip` только при `GameTooltip:IsOwned(prev)`; `TradeFlowSecureProfProxy` перенесён на стратум `HIGH` с `SetAllPoints`, исправлен `AnyUp`, добавлена анимация нажатия и авто-отцепление.

### EN
- **Recipe Cooldowns:** Remaining CD shown across recipe list, Details, tooltip, and Queue; Craft button disabled while on CD.
- **AH Deposit Tracking:** `PostItem`/`PostCommodity` hooks + exact `PLAYER_MONEY` reconciliation in Cash mode.
- **UI Fixes:** `GameTooltip:IsOwned(prev)` guard in `DetachSecureProfProxy`; `TradeFlowSecureProfProxy` moved to `HIGH` strata with `SetAllPoints`, `AnyUp`-only click handling, press animation, and auto-detach.

---

## v1.0.13
### RU
- Перепривязка `TradeFlowSecureProfProxy` при неподвижном курсоре после обновления окна.
- Исключение всех крафтовых жезлов и экипировки Наложения чар из расчёта распыления (с `DisenchantBuddy` и без него).

### EN
- Stationary hover re-attach for `TradeFlowSecureProfProxy`.
- Excluded all crafted wands and Enchanting-crafted gear from disenchant calculations (with or without `DisenchantBuddy`).

---

## v1.0.12
### RU
- Счётчик оставшихся крафтов `(M)` за вычетом материалов, зарезервированных в очереди (`GetRemainingCraftableCount`).
- В Калькуляторе прокачки реагенты в сумках/банке оцениваются по рыночной стоимости (упущенная выгода), а не как `0c`.

### EN
- Added remaining craftable badge `(M)` minus active queue reservations (`GetRemainingCraftableCount`).
- Leveling Planner values owned bag/bank reagents at market opportunity cost instead of `0c`.

---

## v1.0.11
- Вынос защищённого каста смены профессии в прокси на `UIParent` — главное окно больше не имеет protected-детей и свободно закрывается/управляется в бою.
- Настроена публикация `CHANGELOG.md` через `.pkgmeta` для CurseForge и GitHub Releases.

## v1.0.10
- Вертикальный скроллбар списка рецептов, сворачивание левой панели (`>>`/`<<`), минимизация окна (`-`/`+`), независимый слайдер масштаба `60%–140%`.
- Исправлены: ПКМ-избранное с синхронизацией `C_TradeSkillUI`, `ADDON_ACTION_BLOCKED` в бою, ошибка разделения стаков при заборе из банка.

## v1.0.9
- Сортировка `Доход/ч`, фильтры неизученных рецептов по источникам, вычет очереди в `В очередь все` и `Shift+ЛКМ`.
- Снайпер аукциона: быстрый выкуп на плашке, окно лимитов (`10g` / `200` / резерв), ручное добавление и `/tf snipe`.
- Журнал заработка («Крафт» и «Касса»), выбор цели Наложения чар + `Пробел`, ПКМ-избранное.

## v1.0.8
- Исправлено закрытие сессии профессии после `/reload`/смены языка, работа с общим окном Blizzard и профессиями вне TradeFlow, кнопка возврата и иконка Горного дела.

## v1.0.7
- Вкладка «Заработок» (сканер, Снайпер, Лог), время крафта и очереди, безопасное переключение профессий, забор материалов из банка, `/tf log`.

## v1.0.6
- Переключатель `Скорость / Прибыль` в планировщике, опция `checkAuctionStock` (глубина стакана AH), исправление плашки банка.

## v1.0.5
- Расчёт распыления (Disenchant) и окно настроек.

## v1.0.4
- Источники неизученных рецептов, интеграция с TomTom, категории, сортировки, галка «Продажа торговцу», кнопка возврата из окна Blizzard.

## v1.0.3
- Очистка статических таблиц, исправление локализации банковских реагентов и настройка автосборки для CurseForge.
