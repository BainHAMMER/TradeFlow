# TradeFlow

**TradeFlow** is an all-in-one profession window replacement, smart DAG crafting queue (with cross-alt delegation), 1–300 leveling route calculator, built-in Auction House price scanner & 21-day history database, demand analyzer, and Auction House profit & sniper toolkit for **World of Warcraft Forever (`Interface: 16001`)**.

Works **standalone out of the box** — no external auction addon required (Auctionator, TSM, DisenchantBuddy, Syndicator, and TomTom are supported as optional enhancements).

---

## Key Features (EN)

* **Full Profession Window Replacement (All Professions):** Clean, single-window UI supporting all crafting, gathering (**Mining, Herbalism, Skinning, Fishing**), and class professions — combining your recipe list (UTF-8 Cyrillic/Latin search, category/source filters, Right-Click favorites synced with Blizzard UI, live cooldown timers, `[craftable] (remaining)` badges, and proportional scrollbars), reagent breakdown, leveling planner, profit tools, crafting queue, and shopping list — with a 1-click **"Blizzard UI"** toggle.
* **Compact & Combat-Safe UI:** Collapse the recipe list (`>>`/`<<`), minimize to a compact queue/shopping window (`-`/`+`), adjust independent UI scale (`60%–140%`), and freely open/close the window during combat. Window position and scale are saved across sessions.
* **Smart DAG & Cross-Alt Crafting Queue:**
  * Automatically expands intermediate craftable reagents in topological order across your professions, accounting for bags, bank, and pending AH mail, and dynamically adds learned subcrafts when raw materials arrive in your bags.
  * **Cross-Alt Subcraft Delegation:** With **Include alts** and **Auto-queue intermediate subcrafts** enabled, missing tradable intermediates that the current character cannot craft but an alt knows (e.g. a Silver Rod on your Blacksmith for your Warlock's Runed Silver Rod) are automatically queued on that alt (`[for Character]`) and excluded from your AH/Sniper buyouts.
  * Displays total craft time estimation and supports Enchanting target selection (`Space` to confirm).
* **1–300 Leveling Route Calculator (3 Modes):**
  * Switch between **Faster → Cheaper → Self-found** (`Left/Right-click`).
  * Uses exact orange/yellow/green/grey skill-up probabilities, trainer recipe fees, rank milestones, reagent opportunity cost, optional vendor/disenchant sellback, and AH stock depth.
  * **Self-Found Mode** prioritizes materials already on hand, vendor reagents, and items gatherable by your own gathering professions, penalizing unavoidable AH purchases proportionally to their gold cost.
  * Queue the full route or steps up to the next trainer in one click, and set **TomTom** waypoints for unlearned recipe sources.
* **Built-in AH Price Scanner & 21-Day Price History:**
  * Dedicated compact bar above the Auction House frame with **Scan Craft** (`SearchForItemKeys`, no 15-min cooldown: Left-click scans all ~2,600 craft items & reagents in ~12–15s, Right-click scans only your & alts' professions in ~3–5s) and **Full AH** (`ReplicateItems`, 15-min cooldown, parsed smoothly without UI freeze).
  * Stores prices and 21-day daily history natively — **separately for Faction AH (5% cut) and Neutral AH (15% cut)** — with a 1-click **`AH 5% / Neut 15%`** switcher in the header when **Separate Neutral AH database** is enabled.
* **Price History Chart & Sell-Time Advisor:**
  * Click **Price Chart** (or Middle-click any row in Profit, Sniper, or Demand) for a 21-day price trend chart with Tukey IQR spike-smoothed averages, craft cost overlay, **Sell Now / Hold** market signals, best/worst weekday analysis, and a 4-slot time-of-day tracker (`Night / Morning / Day / Evening`).
* **Demand Analyzer *(toggleable module)*:**
  * Dedicated **Demand** subtab estimating Auction House liquidity (`Hot / Medium / Low`) from stock drops, turnover, own sales, and price undercuts.
  * Auto-tracks the top-20 profitable AH recipes with 1-minute auto-scans while the AH is open, supports manual targets by name (with cold-cache async lookup), ID, `Shift`-click, or drag-and-drop, and adds **Demand** sorting and a **Hot only** filter to the Profit tab.
* **Profit Ranking, Disenchanting & Cashflow Log:**
  * Ranks profitable crafts across your professions (and optionally alts) by **Profit**, **Gold/hr**, **Margin**, or **Demand**, including disenchant expected value (with optional **DisenchantBuddy** data).
  * **Profit Log** in **Craft** and **Cash** modes (rolling 24h detail + All-Time per-character archives), tracking AH sales, purchases, posting deposits, vendor buys, trainer fees, and pending AH gold (**On AH / In transit / In mail**), all respecting the **Include alts** filter.
* **Queue-Aware Auction House Sniper:**
  * Fast targeted batch scanning (`SearchForItemKeys`) with a bar below the Auction House tabs for 1-click buyouts, spending/reserve/quantity limits, optional queue-cap reconciliation (bags + bank + mail), automatic raw reagent expansion, per-item pause/pin/`Auto` EMA repricing, and manual targets (`/tf snipe`).
  * Optional periodic auto-scan (off by default, `1–15s` interval) that automatically pauses while posting auctions or running price scans.
* **Vendor, Bank & Trainer Automation:**
  * 1-click **"Buy Missing"** bar at vendors (paced buying with slot verification), **"Withdraw Materials"** bar at the bank (full stacks first + exact stack splitting), **"Learn Recipes"** bar at trainers, and optional **Auctionator** shopping list sync.
* **Instant RU / EN Switch:** Switch UI language between Russian (`RU`) and English (`EN`) directly from the window header without `/reload`.

### Optional Integrations
* **Auctionator** — optional fallback price/history source & automatic `"TradeFlow"` shopping list sync
* **DisenchantBuddy** — disenchant yield and value calculations
* **Syndicator** — cross-alt inventory counts
* **TomTom** — map waypoints for unlearned recipe sources
* **TradeSkillMaster** — fallback price source

### Slash Commands
* `/tf` or `/tradeflow` — Toggle the TradeFlow window
* `/tf blizz` — Open the default Blizzard Professions window
* `/tf clear` — Clear the active crafting queue
* `/tf snipe <item link, ID, or name> <price>` — Add a manual target to the Auction House Sniper
* `/tf log` — Open the diagnostic log window

---

## Возможности (RU)

* **Полная замена окна профессий (все профессии):** Единое окно для всех крафтовых, собирательных (**Горное дело, Травничество, Снятие шкур, Рыбная ловля**) и классовых профессий — список рецептов (поиск с поддержкой кириллицы, фильтры по категориям и источникам, Избранное по ПКМ с синхронизацией с окном Blizzard, живые таймеры кулдаунов, счётчики `[доступно] (остаток)` и скроллбары), детали рецепта, калькулятор прокачки, вкладка заработка, очередь крафта и список покупок — плюс кнопка **«Окно Blizzard»**.
* **Компактный и безопасный в бою интерфейс:** Сворачивание списка рецептов (`>>`/`<<`), компактный режим очереди (`-`/`+`), отдельный масштаб окна (`60%–140%`), сохранение позиции и свободное открытие/закрытие прямо в бою.
* **Умная очередь крафта (DAG + межальтовые подкрафты):**
  * Автоматически разворачивает промежуточные полуфабрикаты в нужном порядке по всем вашим профессиям с учётом сумок, банка и покупок в почте, а также динамически добавляет изученные подкрафты при появлении сырья в сумках.
  * **Межальтовая очередь:** При включённых **«Учитывать альтов»** и **«Добавлять промежуточные реагенты»** недостающие передаваемые полуфабрикаты, которые текущий персонаж не умеет, но умеет альт (например, «Серебряный жезл» у кузнеца для варлока), автоматически добавляются в очередь альта с меткой `[для Персонаж]` и исключаются из закупки на АХ и в Снайпере.
  * Показывает общее время крафта и поддерживает выбор цели для Наложения чар (`Пробел` для подтверждения).
* **Калькулятор прокачки 1–300 (3 режима):**
  * Переключатель **«Быстрее → Дешевле → Самообеспечение»** (ЛКМ/ПКМ).
  * Учитывает точные шансы скиллапа, стоимость рецептов у тренера, пороги рангов, рыночную стоимость имеющихся реагентов, выручку от продажи торговцу/распыления и глубину стакана АХ.
  * **Режим «Самообеспечение»** опирается на реагенты на руках, товары торговцев и ресурсы, добываемые вашими собирательными профессиями, минимизируя затраты золота при вынужденных закупках.
  * Отправка всего маршрута или шагов «До тренера» в 1 клик, а также метки **TomTom** для источников неизученных рецептов.
* **Встроенный сканер цен АХ и 21-дневная история (работает без Auctionator):**
  * Компактная плашка над окном аукциона с режимами **«Скан крафта»** (`SearchForItemKeys`, без 15-мин КД: ЛКМ — все ~2 600 крафтовых предметов и реагентов за ~12–15 сек, ПКМ — только профессии персонажа и альтов за ~3–5 сек) и **«Полный АХ»** (`ReplicateItems`, раз в 15 мин, разбор без фриза UI).
  * Хранит цены и 21-дневную историю **раздельно для фракционного (5%) и нейтрального (15%) аукциона** с переключателем **`АХ 5% / Нейтр 15%`** в шапке окна при включённой опции «Отдельная база нейтрального АХ».
* **График истории цен и рекомендации по продаже:**
  * Кнопка **«График цен»** (или СКМ по строке в Заработке, Снайпере или Спросе) показывает 21-дневный график цены со сглаживанием разовых всплесков (Тьюки IQR), линию себестоимости, сигнал «выставлять сейчас / придержать», лучшие дни недели и 4-слотовую статистику по времени суток (`Ночь / Утро / День / Вечер`).
* **Анализатор спроса *(отключаемый модуль)*:**
  * Подвкладка **«Спрос»** оценивает ликвидность товаров на АХ (`Горячий / Средний / Низкий`) по падению остатков, обороту, собственным продажам и подрезаниям цены.
  * Авто-трекинг топ-20 прибыльных рецептов АХ, 1-минутный авто-скан при открытом АХ, добавление предметов вручную по названию (с асинхронным догрузом кэша), ID, `Shift`-клику или перетаскиванию, а также сортировка **«Спрос»** и фильтр **«Только горячие»** во вкладке «Заработок».
* **Заработок, распыление и Лог прибыли:**
  * Рейтинг выгодных крафтов (своих и альтов) по **Прибыли**, **Доходу/ч**, **Марже** или **Спросу**, включая расчёт распыления (с поддержкой **DisenchantBuddy**).
  * **Лог заработка** в режимах **«Крафт»** и **«Касса»** (подробные операции за 24ч + по-персонажные архивы «За всё время»), учёт продаж, покупок, залогов АХ, торговцев, тренеров и ожидаемой голды (**На АХ / В пути / В почте**) с фильтрацией по галке «Учитывать альтов».
* **Снайпер аукциона с привязкой к очереди:**
  * Быстрый пакетный скан целей (`SearchForItemKeys`), плашка быстрого выкупа под вкладками АХ, лимиты расходов/резерва/количества, ограничение по очереди крафта (с учётом сумок, банка и почты), автоматическое расширение базового сырья, пауза/фиксация/авто-EMA по каждой цели и ручное добавление (`/tf snipe`).
  * Опциональный авто-скан (выключен по умолчанию, `1–15` сек), автоматически ставящийся на паузу при выставлении лотов или сканировании цен.
* **Автоматизация торговца, банка и тренера:**
  * Плашки в 1 клик: **«Докупить по списку»** у торговца (порционная покупка с проверкой слотов), **«Забрать материалы»** в банке (целые стаки + точное разделение остатков), **«Изучить рецепты»** у тренера и опциональная синхронизация списка покупок в **Auctionator**.
* **Мгновенное переключение языка `RU` / `EN`** прямо в шапке окна без `/reload`.

### Опциональные аддоны
* **Auctionator** — опциональный резервный источник цен/истории и синхронизация списка покупок `TradeFlow`
* **DisenchantBuddy** — расчёт стоимости распыления
* **Syndicator** — учёт реагентов на альтах
* **TomTom** — метки на карте для источников неизученных рецептов
* **TradeSkillMaster** — резервный источник цен

### Команды чата
* `/tf` или `/tradeflow` — Открыть / скрыть окно TradeFlow
* `/tf blizz` — Открыть стандартное окно профессий Blizzard
* `/tf clear` — Очистить очередь крафта
* `/tf snipe <ссылка, ID или название> <цена>` — Добавить цель в Снайпер вручную
* `/tf log` — Открыть окно диагностического лога

---

## License & Data Attribution

**TradeFlow** is licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**. See [LICENSE](LICENSE) for full terms.

The static profession tables in `Data/` (`Recipes.lua`, `Thresholds.lua`, `Trainer.lua`, `Vendor.lua`) are derived from the following open-source projects and databases:
* **[SkillUp Forever](https://github.com/cjber/skillup-forever)** by `cjber` (`GPL-3.0-or-later`) — WoW Forever (`1.60.1.70938`) recipe, threshold, trainer, and vendor tables.
* **[wago.tools](https://wago.tools)** DB2 tables (`wow_classic_beta 1.60.1.70938` / `wow_classic_era 1.15.9.70576`).
* **[CMaNGOS classic-db](https://github.com/cmangos/classic-db)** (`GPL-3.0`) — trainer fees and rank quests.
* **[LibPeriodicTable-3.1](https://www.curseforge.com/wow/addons/libperiodictable-3-1)** (`LGPL-2.1`) — vendor reagent item IDs.
