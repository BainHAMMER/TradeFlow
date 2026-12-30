# Changelog / Список изменений

## v1.3.2-beta.1
### RU
- **Встроенный сканер АХ («Скан крафта» и «Полный АХ»):**
  - **Дозированный прогрев кэша предметов перед сканом:** «Скан крафта» теперь подгружает некешированные данные предметов пачками по 40 ID перед фильтрацией и сборкой ключей `MakeItemKey` — устранены ложные `Лоты не найдены (0)` на предметах из диапазона `249000+` (станки, новые реагенты и т. д.), а все BoP, квестовые, аккаунтные и вендорные свитки надёжно отсекаются до первого запроса к АХ и запоминаются в кэше.
  - **Стабильность скана:** чанки по 50 предметов, пауза `0.25с` между чанками, ожидание `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`, игнор чужой выдачи браузера АХ (например, фонового избранного), исправлен порядок аргументов в итоговом сообщении и расчёт цены за штуку в `Полном АХ` (`ReplicateItems`).
  - Та же защита прогревом кэша перед `MakeItemKey` добавлена в **Анализатор спроса** и **Снайпер** — на свежем входе в игру они больше не ловят ложные `0` по некешированным позициям.
- **Устранены периодические фризы при включённом TSM:**
  - Добавлена мемоизация `GetAuctionPrice` (с кешированием промахов и TTL 60с), чтобы не пересчитывать тяжёлый `TSM_API.GetCustomPriceValue` сотни раз за кадр.
  - Обработчики `GET_ITEM_INFO_RECEIVED` / `ITEM_DATA_LOAD_RESULT` теперь игнорируют фоновую загрузку предметов других аддонов (включая TSM) и не сбрасывают кэш цен АХ при подгрузке имён/иконок.

### EN
- **Built-in AH Scanner (Scan Craft & Full AH):**
  - **Paced client item-cache warmup before scanning:** Scan Craft now loads uncached item data in paced 40-ID slices before BoP filtering and `MakeItemKey` calls — fixing false `0 / no lots found` results on uncached `249000+` items (workstations, reagents, etc.) and filtering out all BoP, quest, account-bound, and vendor recipe scrolls before the first AH query.
  - **Scanner reliability:** 50-item chunks with `0.25s` pacing, `AUCTION_HOUSE_THROTTLED_SYSTEM_READY` support, foreign browse-result guard (ignores background Favorites queries), fixed completion summary formatting, and fixed per-unit buyout calculation in Full AH (`ReplicateItems`).
  - Added the same item-cache warmup guard before `MakeItemKey` in **Demand Analyzer** and **Sniper** to prevent cold-login false zeroes.
- **Fixed periodic freezes when TradeFlow is open alongside TSM:**
  - Memoized `GetAuctionPrice` (both hits and misses, 60s TTL) to avoid repeatedly invoking `TSM_API.GetCustomPriceValue` hundreds of times per UI redraw.
  - Scoped `GET_ITEM_INFO_RECEIVED` / `ITEM_DATA_LOAD_RESULT` strictly to TradeFlow's own item requests (ignoring TSM background item loads) and preserved the AH price cache during UI item-data refreshes.

## v1.3.1
### RU
- **Улучшение маршрутов Калькулятора прокачки по всем профессиям (1-300):**
  - **Редкий сбор в режиме «Самообеспечение»:** редкие дропы из собирательных профессий (шкуры, редкая чешуя/кожа, серебряная/золотая/истинно-серебряная/тёмно-железная руда, самоцветы и элементали из жил, Чёрный лотос и их производные вроде обработанных шкур) теперь имеют повышенный вес при дофарме, но всё уже собранное в сумках/банке по-прежнему используется в первую очередь. Калькулятор больше не отправляет фармить десятки редких шкур или редких жил поверх имеющегося запаса.
  - **Бережливый расход сумок и умный выбор рецептов тренера:** реагенты из сумок/банка в «Самообеспечении» получили малый внутренний вес бережливости (в отображаемом золоте всё так же `0`), чтобы рецепты на 3 кожи всегда были приоритетнее рецептов на 6 кожи; исправлен отрицательный бонус непрерывности и отфильтрованы невыгодные одноразовые рецепты тренера.
  - **Плавный штраф на жёлтые/зелёные рецепты:** убран резкий скачок штрафа при падении шанса ниже 100%, из-за которого в Инженерии и Кузнечном деле предлагалось учить рецепты ради ровно 1 очка навыка.
  - **Проход «последних очков» (<= 5%):** рецепты тренера/вендора с шансом `0 < chance <= 5%` выделены в отдельный резервный эшелон (`lowChanceAtSkill`) — устранены обрывы маршрута на `299/300` в Портняжном деле и Инженерии и на `124` в Плавке без конфликта с дроп-свитками.
  - **Чистый порядок шагов:** улучшено переупорядочивание полуфабрикатов (без нарушения «До тренера в очередь») и добавлено сворачивание независимого пинг-понга `A -> B -> A` с контролем себестоимости.

### EN
- **Leveling Planner Route Quality Overhaul (all professions 1-300):**
  - **Rare gather weights in Self-Found mode:** Rare gathering drops (Hides, rare beast scales/skins, Silver/Gold/Truesilver/Dark Iron ore, vein gems & elementals, Black Lotus, and their derived intermediates such as Cured Hides) now carry a higher farming weight while items already in your bags/bank remain top priority — so gathered hides are used up immediately without ever asking to farm extra hides or rare veins.
  - **Bag conservation & smarter trainer picks:** Added a small internal conservation weight for owned non-vendor mats in Self-Found scoring (displayed gold stays `0`) so 3-leather crafts always beat 6-leather crafts; fixed the negative continuity bonus and filtered out strictly dominated 1-point trainer detours.
  - **Smooth yellow/green RNG penalty:** Removed the discontinuous `+5000` cliff right below 100% chance that caused 1-point trainer learns right at the yellow threshold in Engineering and Blacksmithing.
  - **Low-chance green fallback (`<= 5%`):** Real trainer/vendor/learned recipes with `0 < chance <= 5%` now occupy a dedicated fallback tier (`lowChanceAtSkill`), fixing `299 -> 300` dead ends in Tailoring & Engineering and `124 -> 125` in Smelting without mixing with unpriced drop scrolls.
  - **Cleaner step ordering:** Improved producer-before-consumer reordering while preserving **Queue to trainer**, and added cost-guarded collapse for independent `A -> B -> A` ping-pong steps.

## v1.3.0
### RU
- **Встроенный сканер цен АХ и собственная 21-дневная база (полная работа без Auctionator):**
  - Над окном аукциона появилась компактная плашка `TradeFlow` с индикатором активного рынка (`АХ 5%` / `Нейтр 15%`), размером и свежестью базы и двумя режимами скана:
    - **«Скан крафта»** (`SearchForItemKeys`, без 15-мин КД): **ЛКМ** — все крафтовые предметы и реагенты (~2 600 шт., ~12–15 сек), **ПКМ** — быстро только профессии текущего персонажа и альтов (~3–5 сек), повторный клик **«Стоп»** сохраняет пройденные чанки.
    - **«Полный АХ»** (`ReplicateItems`, раз в 15 мин): забирает все лоты аукциона пачками без фриза UI с отображением таймера перезарядки.
  - TradeFlow теперь ведёт собственную базу цен и 21-дневную дневную историю **раздельно** для фракционного и нейтрального АХ — расчёт прибыли, калькулятор прокачки и «График цен» работают автономно даже без Auctionator (а при его наличии мягко подстраховываются более свежими данными).
- **Межальтовая очередь подкрафтов:**
  - При включённых **«Учитывать альтов»** и **«Добавлять промежуточные реагенты»** недостающие передаваемые полуфабрикаты, которые текущий персонаж не умеет крафтить, но умеет альт (например, «Серебряный жезл» у кузнеца для «Рунического серебряного жезла» варлока), автоматически добавляются в очередь альта с пометкой `[для Персонаж]` (включая подкрафты самого альта вроде выплавки слитков).
  - В Списке покупок заказчика такие позиции помечаются `| Очередь: N [Альт]` и не уходят в закупку на АХ/Снайпер, а при изменении, очистке или выполнении очереди автоматически подчищаются у альта.
- **Переключатель базы `АХ 5% / Нейтр 15%` в шапке окна:**
  - При включённой опции «Отдельная база нейтрального АХ» в шапке окна отображается кнопка-переключатель с количеством сохранённых предметов нейтрального АХ в тултипе — позволяет в 1 клик просматривать любую из баз из любого города, при этом живые сканы всегда пишутся строго в базу физически открытого аукциона.
- **Улучшения поиска и Калькулятора прокачки:**
  - **Поиск предметов по тексту в «Спросе» и «Снайпере»:** расширен на все пулы TradeFlow (включая сумки/банки альтов, `liveRecipes` и базу Auctionator) и дополнен плавным асинхронным догрузом холодного кэша клиента — предметы вроде «Масляный черноротик» теперь находятся сразу, без предварительного поиска на АХ.
  - **Калькулятор прокачки («Самообеспечение»):** штраф за покупные реагенты переведён с плоского штрафа за количество штук на пропорциональный стоимости в золоте — дешёвые реагенты вроде ткани больше не проигрывают дорогим слиткам вроде «Арканитового слитка».

### EN
- **Built-in AH Price Scanner & Native 21-Day Price History (works without Auctionator):**
  - Added a compact `TradeFlow` bar above the Auction House frame showing the active market (`AH 5%` / `Neut 15%`), native DB size/freshness, and two scan modes:
    - **Scan Craft** (`SearchForItemKeys`, no 15-min cooldown): **Left-click** scans all craftable items & reagents (~2,600, ~12–15s); **Right-click** quickly scans only your & alts' professions (~3–5s); click **Stop** anytime to save partial progress.
    - **Full AH** (`ReplicateItems`, 15-min cooldown): captures all AH listings in frame-budgeted slices without UI stutter and shows cooldown remaining.
  - TradeFlow now stores its own price database and 21-day daily price history **separately** for Faction and Neutral AH — profit calculations, leveling planner, and the Price Chart work standalone without Auctionator (while seamlessly using Auctionator/TSM if installed and fresher).
- **Cross-Alt Subcraft Queue Delegation:**
  - When both **Include alts** and **Auto-queue intermediate subcrafts** are enabled, missing tradable intermediate reagents that the current character cannot craft but an alt knows (e.g. Silver Rod on a Blacksmith for a Warlock's Runed Silver Rod) are automatically queued on that alt with a `[for Character]` badge (including the alt's own subcrafts such as smelting bars).
  - Delegated items show `| Queued: N [Alt]` in the requester's Shopping List and are excluded from AH/Sniper buyouts, automatically cleaning up on the alt when the requester's queue changes, clears, or completes.
- **Header `AH 5% / Neut 15%` Market Switcher:**
  - When **Separate Neutral AH database** is enabled, a compact toggle button appears in the header showing active market and saved Neutral AH item count in its tooltip — letting you inspect either database from any city while live AH scans always write strictly to the physically open Auction House's database.
- **Item Search & Self-Found Planner Fixes:**
  - **Cold-cache text item lookup (Demand & Sniper):** expanded local cache lookup across all TradeFlow pools (including alts' bags/banks, `liveRecipes`, and Auctionator DB) with paced asynchronous `RequestLoadItemDataByID` loading so uncached items resolve by name without searching them on the AH first.
  - **Self-Found Leveling Mode:** replaced the flat quantity-based AH fallback penalty with a gold-cost-proportional penalty so cheap multi-unit reagents (e.g. Mageweave Cloth) beat expensive single-unit reagents (e.g. Arcanite Bar) while keeping 100% self-gatherable recipes strictly preferred.

---

## v1.2.0
### RU
- **Анализатор спроса (отключаемый модуль «Спрос»):**
  - Новая подвкладка **«Спрос (N)»** во вкладке «Заработок» с пакетной оценкой ликвидности товаров на аукционе (`Горячий` / `Средний` / `Низкий` / `Нет данных`) по падению остатков, частоте снижений, обороту стока, собственным продажам и подрезаниям цены.
  - Автоматический трекинг топ-20 прибыльных рецептов АХ (с бэйджами `[авто]` и `[вручную]`), 1-минутный авто-скан при открытом АХ (без конфликтов со Снайпером и чужим поиском), добавление любых предметов вручную по названию, ID, `Shift`-клику или перетаскиванию (ручные цели защищены от автоочистки и кнопки «Очистить»), `СКМ` — график цен.
  - Новая сортировка **«Спрос»** и фильтр **«Только горячие»** во вкладке «Заработок».
- **Поддержка нейтрального аукциона (Пиратская бухта / Прибамбасск / Круговзор):**
  - Автоматическое определение нейтрального аукциониста и корректный расчёт комиссии **15%** в оценках заработка и Логе.
  - Новая опция в Настройках — **«Отдельная база для нейтрального АХ»** с изоляцией цен, Снайпера и Анализатора спроса от фракционного аукциона.
- **Умное сглаживание графиков и чистка базы:**
  - В расчёте средней цены и статистики дней недели в «Графике цен» добавлено робастное сглаживание (винзоризация по Тьюки IQR) — разовые суточные всплески больше не искажают среднюю цену, при этом реальные рейдовые циклы сохраняются.
  - Автоматическая очистка устаревших и неотслеживаемых записей `ahStock` по всем реалмам для компактного размера `SavedVariables`.
- **Исправления Лога заработка и забора материалов из банка:**
  - Галка **«Учитывать альтов»** в Настройках теперь фильтрует подвкладку **«Лог»** (операции, итоги «Кассы» и «Крафта», по-персонажный архив «За всё время», ожидаемую голду `На АХ`/`В пути`/`В почте` и счётчик `Лог (N)`).
  - Исправлен неполный забор материалов из банка при нескольких рецептах с общими реагентами в очереди: учёт имеющегося сырья в сумках/банке в плане GPH, защита от перехвата чужих подкрафтов, работа по живым слотам банка, перенос целых стаков до сплитов и повторы при сбое сплита без обрыва остальных предметов.

### EN
- **Demand Analyzer (toggleable `Demand` module):**
  - New **Demand (N)** subtab in the Profit tab estimating Auction House liquidity (`Hot` / `Medium` / `Low` / `No data`) from stock drops, drop frequency, stock turnover, own sales, and price undercuts.
  - Automatic tracking of the top-20 profitable AH recipes (`[auto]` / `[manual]` badges), 1-minute auto-scan while the AH is open (coordinated with Sniper and external queries), manual item entry by name, ID, `Shift`-click, or drag-and-drop (pinned manual targets protected from auto-prune and Clear), and Middle-click to open the Price Chart.
  - Added **Demand** sorting and a **Hot only** filter checkbox to the Profit tab.
- **Neutral Auction House Support (Booty Bay / Gadgetzan / Everlook):**
  - Automatic neutral auctioneer detection with accurate **15%** AH cut in profit calculations and the Profit Log.
  - New Settings option — **Separate database for Neutral AH** — isolating neutral prices, Sniper thresholds, and Demand scans from the faction AH.
- **Price History Spike Smoothing & SavedVariables Compaction:**
  - Added Tukey IQR winsorization to Price Chart average price and weekday statistics so single-day price spikes no longer skew averages while real raid-day price cycles remain intact.
  - Automatic multi-realm pruning of stale/untracked `ahStock` entries to keep `SavedVariables` lean.
- **Profit Log & Bank Withdrawal Fixes:**
  - The **Include alts** setting now filters the **Profit Log** subtab (Craft & Cashflow rows and totals, per-character All-Time archives, pending AH gold `On AH`/`In transit`/`In mail`, and the `Log (N)` badge).
  - Fixed incomplete bank withdrawals when multiple queued recipes share reagents: GPH buy plans now utilize raw materials already owned in bags/bank, new subcrafts no longer get hijacked by earlier queue steps, live bank slots are scanned without stale `inBank` capping, full stacks withdraw before splits, and transient split failures retry without aborting remaining items.

---

## v1.1.0
### RU
- **Собирательные и классовые профессии:** убран жёсткий список разрешённых профессий — **Снятие шкур**, **Травничество**, **Рыбная ловля** и классовые профессии с создаваемыми рецептами (например, «Лагерный стул») теперь полноценно работают в `TradeFlow`, отображаются в шапке (до 8 иконок с адаптивным шагом) и участвуют в очереди, покупках и заработке.
- **Калькулятор прокачки — режим «Самообеспечение»:** новый 3-й режим приоритета (`Быстрее → Дешевле → Самообеспечение`, ЛКМ/ПКМ) строит маршрут прокачки из реагентов в сумках/банке, у торговца и добываемых вашими собирательными профессиями (`Горное дело`, `Травничество`, `Снятие шкур`, `Рыбная ловля`), не учитывая закупочную цену АХ для собственных и добываемых материалов.
- **Улучшенный интерфейс, скроллбары и понятные подсказки (UX):**
  - Добавлены скроллбары с пропорциональным бегунком в **Очередь / Список покупок**, **Калькулятор прокачки** и **Заработок / Снайпер / Лог**.
  - Добавлены подробные тултипы ко всем кнопкам, фильтрам, режимам сортировки и кликам по строкам (`ПКМ` — избранное / листать назад, `СКМ` — график цен из Заработка и Снайпера).
  - Кнопка **«В очередь все»** показывает точный остаток крафтов (`В очередь все (N)`), в поле количества работают `Shift`-клик (±5) и колёсико мыши, в поиске — плейсхолдер, автоскрытие `X` и регистронезависимый поиск по кириллице (также в Снайпере).
  - Разгружена шапка Снайпера (убран дубль «Авто-скан», расширены поля ввода), исправлен возможный наезд текста «Итого» в Списке покупок, окно графика цен теперь перетаскивается за заголовок, закрывается по `Esc` и показывает тултип предмета.
- **Оптимизация производительности и исправления:**
  - Кэширование Списка покупок и остатков очереди Снайпера, дебаунс поиска рецептов (`0.10с`), оптимизация тикера кулдаунов и вёрстки строк очереди, централизация общих UI-хелперов, устранён двойной скан при открытии торговца.
  - **Снайпер «Из очереди»:** корректно подхватывает полуфабрикаты из подкрафтов очереди (например, Масло черноротика) и базовое сырьё, даже если у промежуточного предмета нет цены в Auctionator; защищён от перепокупки после забора с почты.
  - **Очередь, Лог и Торговец:** авто-подкрафт, который дороже покупки на АХ, больше не ставится сверх имеющегося сырья в сумках; исправлен расчёт суммы **«В пути»** для проданных лотов АХ (убрано лишнее умножение на количество); при нехватке золота у торговца или тренера выводится понятное сообщение в чат.

### EN
- **Gathering & Class Professions Support:** removed the hardcoded profession whitelist — **Skinning**, **Herbalism**, **Fishing**, and class professions with craftable recipes now work natively in `TradeFlow` with up to 8 adaptive header buttons and live recipe registration.
- **Self-Found Leveling Mode:** added a 3rd priority mode (`Faster → Cheaper → Self-found`, Left/Right-click) in the Leveling Calculator that plans leveling from bags/bank, vendor goods, and materials gatherable by your gathering professions (Mining, Herbalism, Skinning, Fishing), excluding AH prices for owned and self-gatherable materials.
- **UI/UX Polish, Scrollbars & Tooltips:**
  - Added proportional scrollbars to **Queue / Shopping List**, **Leveling Calculator**, and **Profit / Sniper / Log** lists.
  - Added clear tooltips across all buttons, filters, sort dropdown items, and row click shortcuts (Right-click to favorite or cycle backwards, Middle-click to open Price Chart from Profit/Sniper).
  - **Queue All** now displays the live craftable count (`Queue All (N)`); quantity controls support `Shift`-click (±5) and mouse wheel; recipe and Sniper search support placeholder/auto-hide clear button and UTF-8 Cyrillic case-insensitive matching.
  - Decluttered the Sniper subtab header (wider item/price inputs), prevented Shopping List total overlap, and made the Price Chart draggable by its header with item tooltips and `Esc` close.
- **Performance & Bug Fixes:**
  - Cached Shopping List and Sniper queue-remaining calculations, added `0.10s` search debounce, optimized cooldown ticks and row layout caching, centralized shared UI/Core helpers, and removed duplicate `MERCHANT_SHOW` handling.
  - **Sniper Import from Queue:** now includes queue subcraft intermediates and expands learned raw materials even when intermediates lack an Auctionator price, without over-buying after mailbox looting.
  - **Queue, Profit Log & Vendor:** capped costlier-than-AH auto-subcrafts to raw materials already on hand; fixed **In transit** sold-auction total (stopped double-multiplying `buyoutAmount * quantity` on sold lots); added chat error messages when gold is insufficient at a vendor or trainer.

---

## v1.0.19
### RU
- **График истории цен и рекомендации по продаже:** в «Деталях рецепта» появилась кнопка **«График цен»** — всплывающее окно с 21-дневным графиком цены готового предмета из Auctionator, линиями средней цены и себестоимости крафта, интерактивным тултипом по дням, сигналом «выставлять сейчас / придержать», анализом лучших дней недели и встроенным 4-слотовым трекером лучшего времени суток (`Ночь / Утро / День / Вечер`).
- **Умный Снайпер, привязанный к очереди крафта:**
  - Новая галка **«Ограничить объём очередью крафта»** в настройках Снайпера — выкупает только недостающие реагенты с учётом сумок, банка и уже купленного в почте (авто-сверка при открытии АХ, почты, банка и изменении сумок).
  - При добавлении целей снайпа из рецепта или Списка покупок автоматически добавляется и базовое сырьё (руда, камни, ткань и т.д.), если у персонажа изучен рецепт переработки, с потолком цены от готового полуфабриката.
  - Умная сортировка целей Снайпера: активные хиты → активные цели по близости к порогу → докупленные → не в очереди → на паузе.
  - Убран устаревший список `TradeFlow: Снайпер` в Auctionator (старый список удаляется автоматически); одноразовая миграция снимает старую галку авто-скана у обновившихся пользователей.
- **Динамическая очередь и Список покупок:**
  - Очередь автоматически подставляет изученные подкрафты промежуточных реагентов (включая многоуровневые цепочки вроде `Руда → Слиток → Сталь`), когда сырьё появляется в сумках, и убирает лишние авто-подкрафты при прямой покупке полуфабрикатов.
  - Список покупок теперь вычитает уже купленные на АХ товары в почте (показывая `| Почта: N`) и по умолчанию скрывает остатки альтов.
- **Ожидаемая выручка в Логе заработка:** в шапке Лога появились 3 отдельные графы — **`На АХ`** (активные лоты), **`В пути`** (проданные лоты в 1-часовой доставке) и **`В почте`** (готовые к забору письма) с подробным тултипом и разбивкой по персонажам.
- **Упорядоченные Настройки:** глобальные опции, влияющие на несколько экранов (**«Продажа торговцу»**, **«Добавлять промежуточные реагенты»**, **«Учитывать альтов»**), перенесены в общее окно «Настройки», освободив шапку окна, Детали рецепта и вкладку Заработка.

### EN
- **Price History Chart & Sell-Time Recommendations:** added a **Price Chart** button in Recipe Details opening a popup with a 21-day Auctionator price chart, average price and craft cost reference lines, daily hover tooltips, sell/hold market signals, best/worst weekday analysis, and a lightweight 4-slot time-of-day tracker (`Night / Morning / Day / Evening`).
- **Queue-Aware Sniper & Raw Reagent Expansion:**
  - Added **Limit purchases to crafting queue** in Sniper Settings — caps buyouts to remaining queue needs accounting for bags, bank, and items already bought in mail (auto-reconciled on AH/mail/bank/bag updates).
  - Adding snipe targets from a recipe or Shopping List now also expands learned raw reagents (ores, stones, cloth, etc.) capped by the parent intermediate's target price.
  - Smart Sniper list sorting: active hits → active targets by price closeness → fulfilled → not in queue → paused.
  - Removed the legacy `TradeFlow: Sniper` Auctionator shopping list (auto-cleaned once on AH open) and added a one-time migration turning off legacy `snipeAutoScan = true`.
- **Dynamic Queue Subcrafts & Mail-Aware Shopping List:**
  - The queue automatically inserts learned intermediate subcrafts (up to 3-level chains like `Ore → Iron Bar → Steel Bar`) when raw materials arrive in bags, and trims auto-inserted subcrafts if intermediates are bought directly.
  - The Shopping List now subtracts pending AH purchases in mail (`| Mail: N`) and hides alt counts by default.
- **Pending AH Gold in Profit Log:** added 3 separate header columns — **`On AH`** (active listings), **`In transit`** (1h sold delivery), and **`In mail`** (uncollected sales) with a per-character tooltip breakdown.
- **Cleaner Settings Organization:** moved multi-screen options (**Vendor sell deduction**, **Auto-queue intermediate subcrafts**, **Include alts**) into global Settings, decluttering the header, Details, and Profit tabs.

---

## v1.0.18
### RU
- **Точный учёт покупок на аукционе (Касса и `(факт)`):** устранены пропуски закупок товаров с аукциона при паузе >15 сек перед подтверждением, закрытии окна подтверждения или выкупе через стандартный попап Blizzard после старта снайпером — реальная сумма списания теперь надёжно фиксируется в Кассе и себестоимости крафта.
- **Хранение подробной Кассы за 24 часа + архив за всё время:** детальные операции Кассы хранятся за последние 24 часа (фильтр «Сегодня» заменён на «За 24ч»), а все более старые записи и записи сверх лимита журнала автоматически суммируются в архив «Всё время», не переполняя SavedVariables и не теряя общую статистику.

### EN
- **Accurate Auction House Purchase Tracking (Cashflow & Actual Cost):** fixed missed commodity purchases when pausing >15s before confirming, when the confirmation dialog closes before the server response, or when confirming via Blizzard's popup after starting from the Sniper bar — actual gold spent is now reliably recorded in Cashflow and crafting cost lots.
- **Rolling 24-Hour Cashflow Detail + All-Time Archive:** detailed Cashflow entries are now retained for the last 24 hours ("Today" filter replaced with "Last 24h"), while older and evicted entries are automatically rolled into an All-Time archive so totals stay accurate without bloating SavedVariables.

---

## v1.0.17
### RU
- **Исправлено переключение профессий и запуск крафта:** кнопки «Создать» / «Создать шаг» и переключение профессий в шапке больше не рассинхронизируются с клиентом после открытия аукциона или смены профессии; исправлено чтение рангов Кулинарии и Первой помощи.
- **Стабильность в бою:** устранены Lua-ошибки секретных значений клиента в кулдаунах, очереди крафта, логе распыления и проверке кастов; исправлено зависание кнопки смены профессии и клавиши `Пробел` после выхода из боя.
- **Снайпер и аукцион:** авто-скан теперь выключен по умолчанию и автоматически ставится на паузу при выставлении лотов (вкладка продажи Blizzard / Auctionator); исправлено сообщение отмены выкупа при росте средней цены; починена кнопка «Очистить лог заработка».
- **Торговец, банк и тренер:** большие закупки у торговца идут порциями с проверкой слота (без потерь и случайных покупок при смене торговца); устранены дубли при быстром повторном клике «Забрать материалы» из банка и ложные пометки выученных рецептов у тренера.

### EN
- **Fixed profession switching & crafting launch:** Craft / Craft Next buttons and header switches no longer desync after visiting the Auction House or switching professions; fixed Cooking and First Aid rank reading.
- **Combat stability:** guarded cooldowns, crafting queue casts, disenchant loot tracking, and cast checks against client secret values; fixed leftover secure proxy and Spacebar binding after combat ends.
- **Sniper & Auction House:** auto-scan is now off by default and automatically pauses while on Sell / Auctionator Selling tabs; fixed buyout cancellation price message; fixed Clear Profit Log button crash.
- **Vendor, Bank & Trainer:** large vendor purchases are paced with slot verification; prevented duplicate bank withdrawals on rapid double-click and false-positive learned marks at trainers.

---

## v1.0.16
### RU
- **Ускоренный Снайпер аукциона:** сканирование списка целей теперь занимает доли секунды и не блокирует вкладку покупок; добавлен автоматический опрос при открытом аукционе (интервал `1–15` сек в настройках + быстрая галка «Авто» на плашке).
- **Удобное управление целями Снайпера:**
  - Плашка Снайпера перенесена под нижние вкладки аукциона.
  - В списке Снайпера появились галки вкл/выкл на каждом предмете (пауза без удаления), поле для ручной фиксации точного порога цены и кнопка «Авто» для возврата к авто-подстройке.
  - Добавлена авто-подстройка порогов под текущий рынок и настраиваемый процент скидки (`5–80%`).
  - Для найденных хитов автоматически подгружается точное количество дешёвых штук до выкупа.
- **Удобство и исправления интерфейса:**
  - Окно TradeFlow теперь запоминает своё положение между перезапусками и `/reload` при любом масштабе.
  - Окно TradeFlow больше не становится некликабельным при открытии аукциона.
  - Перенесён таймер кулдауна в правый верхний угол деталей рецепта, упрощены тултипы и добавлены подсказки ко всем пунктам настроек.

### EN
- **Faster Auction House Sniper:** scanning sniper targets now takes a fraction of a second without blocking the Shopping tab; added periodic auto-scanning while the Auction House is open (configurable `1–15s` interval + quick `Auto` toggle on the bar).
- **Sniper Target Controls:**
  - Moved the Sniper bar below the bottom Auction House tabs.
  - Added per-item enable/pause checkboxes, an inline price input to pin exact thresholds, and an `Auto` button to unpin.
  - Added automatic price adjustment to current market prices with a configurable target discount (`5–80%`).
  - Automatically fetches exact cheap lot counts for spotted hits before buyout.
- **UI Improvements & Fixes:**
  - TradeFlow now remembers its window position across `/reload` and game sessions at any UI scale.
  - Fixed the TradeFlow window becoming unclickable when opening the Auction House.
  - Moved the recipe cooldown label to the top-right of Recipe Details, simplified tooltips, and added tooltips to all Settings options.

---

## v1.0.15
### RU
- Убраны просадки FPS после крафта из очереди (спасибо `frostmx`).
- Кулдаун рецептов виден ещё до крафта, а активные таймеры обновляются в реальном времени.
- Забор из банка теперь берёт ровно нужное количество материалов, аккуратно отделяя остаток из наименьшего стака.
- В «Доходе/ч» учитывается время на распыление; исправлена «Цена за +1 навык» при выключенной продаже торговцу; убраны лишние подписи `/шт.` у залогов в «Кассе».

### EN
- Fixed FPS drops after crafting from the queue (thanks to `frostmx`).
- Recipe cooldowns are now visible before crafting, and active timers update live.
- Bank withdrawal now takes the exact needed amount, cleanly splitting the remainder from the smallest stack.
- Gold/hr now includes disenchant cast time; fixed Cost per +1 skill when Sell to vendor is unchecked; hid redundant `/ea` labels on AH deposits in Cash mode.

---

## v1.0.14
### RU
- Появилось отображение кулдаунов на крафты (список рецептов, детали, тултип и очередь).
- В «Кассе» теперь учитываются залоги при выставлении лотов на аукцион.
- Исправлено пропадание тултипов при наведении и работа кнопок переключения профессии.

### EN
- Added recipe cooldown display across the recipe list, details, tooltips, and queue.
- Cash mode now tracks Auction House posting deposits.
- Fixed tooltips disappearing on hover and improved profession switching buttons.

---

## v1.0.13
### RU
- Кнопки переключения профессии в очереди и шапке теперь срабатывают без необходимости уводить курсор.
- Крафтовые жезлы и вещи Наложения чар больше не считаются распыляемыми в расчёте прибыли.

### EN
- Profession switching buttons in the queue and header now work even without moving the cursor away.
- Crafted wands and Enchanting gear are no longer counted as disenchantable in profit calculations.

---

## v1.0.12
### RU
- Рядом с количеством доступных крафтов `[N]` добавлен остаток `(M)` за вычетом уже поставленного в очередь.
- Калькулятор прокачки теперь учитывает рыночную стоимость реагентов в сумках и банке, чтобы не предлагать невыгодные рецепты.

### EN
- Added a `(M)` badge next to `[N]` showing remaining craftable count after subtracting queued items.
- The Leveling Calculator now accounts for the market value of reagents already in your bags and bank.

---

## v1.0.11
### RU
- Окно TradeFlow теперь свободно открывается, закрывается (`X`, `Esc`, `/tf`), сворачивается и масштабируется прямо в бою.

### EN
- The TradeFlow window can now be opened, closed (`X`, `Esc`, `/tf`), minimized, and scaled freely during combat.

---

## v1.0.10
### RU
- Добавлены ползунок прокрутки списка рецептов, сворачивание списка (`>>`/`<<`), минимизация до очереди (`-`/`+`) и масштаб окна (`60%–140%`) в настройках.
- Исправлены добавление в избранное по ПКМ, работа в бою и разделение стаков при заборе из банка.

### EN
- Added a recipe list scrollbar, recipe pane collapse (`>>`/`<<`), compact queue mode (`-`/`+`), and window scale (`60%–140%`) in Settings.
- Fixed right-click favorites, combat errors, and bank stack splitting.

---

## v1.0.9
### RU
- Добавлены сортировка «Доход/ч», фильтры неизученных рецептов по источникам и учёт очереди в «В очередь все».
- В Снайпере появились быстрый выкуп на плашке, лимиты покупок и ручное добавление целей (`/tf snipe`).
- В логе заработка добавлены режимы «Крафт» и «Касса»; добавлены выбор цели для Наложения чар (`Пробел` для подтверждения) и Избранное по ПКМ.

### EN
- Added Gold/hr sorting, unlearned recipe source filters, and queue-aware Queue All.
- Added quick buyout on the Sniper bar, buyout limits, and manual target entry (`/tf snipe`).
- Added Craft & Cash log modes, Enchanting target selection (`Space` to confirm), and right-click Favorites.

---

## v1.0.8
- Исправлено закрытие окна профессии после `/reload` и смены языка, улучшена совместимость со стандартным окном Blizzard и исправлена иконка Горного дела.

## v1.0.7
- Добавлена вкладка «Заработок» (прибыльные рецепты, Снайпер и Лог), время крафта очереди и автозабор материалов из банка.

## v1.0.6
- Добавлены переключатель «Скорость / Прибыль» в калькуляторе прокачки и учёт наличия лотов на аукционе.

## v1.0.5
- Добавлен расчёт распыления и окно «Настройки».

## v1.0.4
- Добавлены источники неизученных рецептов, метки TomTom, категории, сортировки и кнопка возврата из окна Blizzard.

## v1.0.3
- Исправлена локализация банковских реагентов и настроена автосборка релизов.
