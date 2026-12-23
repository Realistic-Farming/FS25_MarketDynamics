# Roadmap: FS25_MarketDynamics

> Ecosystem role: **Markets and Economy** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline.
> Forward-looking only. Shipped history lives in CHANGELOG.md and the releases.

## How to use this file
- Populate the milestones below from the audit baseline once it lands.
- Each item should be small enough to map to a `TODO.md` entry.
- Keep it honest: near-term is committed, mid-term is intended, long-term is aspirational.

## Current baseline
- Version at baseline: v1.2.0.9 (development); bedrock bridges + FarmTablet app shipped, plus the MP contract-admin exploit fix and the daily-timer 60x gremlin fix.
- Audit reference: ecosystem-dev-tracking Point 1-5 (FS25_MarketDynamics, 2026-06-29)
- Baseline date: 2026-06-29 (updated 2026-07-25)

## Near-term (next release cycle)
- [x] Calendar-paced quotes (MD-15 / RSF-F203, 2026-09-08): economic work is admitted from the canonical monotonic clock `(currentMonotonicDay-1)*86400000 + dayTime` instead of raw-dt timer accumulation. `MarketEngine:update(dt)` retired to an inert no-op; `applyHourlyMovement(n)` (one quote step per crossed whole farming hour, MD-15 equation with skipped-interval endpoint approximation), `appendDailyHistory()` (one endpoint-day sample), `refreshBasePrices(false)` (one seasonal refresh per new farming day). World events roll on an accumulated opportunity phase (one roll per whole `300000 * daysPerPeriod` interval) and expire by absolute canonical deadline; BC supply spikes expire on the canonical hour; RWE/CS checks run once per monotonic day. Serializer v3 (canonical fields + `lastHistoryDay` + `lastMonotonicTime`, v2 migration); wire format `MDM-CALENDAR/1` carries server base/current as `%.17g` strings so clients keep the exact received quote. TimeGuard ticks when present, else native environment messages, else per-frame poll. Spec suite 188 assertions green. Ships LOCKED; PR into development.
- [x] Organic market premium (OM-213, MDM half, 2026-08-05): `OrganicPremiumBridge` registers the reserved "OrganicPremium" price modifier (name-keyed registry, clobber-safe). The modifier reads SoilFertilizer's `getFarmOrganicFraction` for the SELLING farm, fed through a dedi-safe context MDM's own sellFillType hook sets from the engine-passed farmId (never `g_currentMission:getFarmId()`), and applies `1 + (P - 1) * frac` with P = 1.20 (named constant, AWAITING-SPINE for the Economy dial). Removes the stale PROVISIONAL comment from clamp B. MarketDynamics stays the sole price owner; no base-game sale path is patched. Ships LOCKED; unlock gated on the FarmTablet market-report line (Wizard lane). Built on development, PR open.
- [x] Release gate mechanism (2026-08-04): wired per Arissani's 2026-08-03 lock set (EMPTY for MDM - the price-modifier contract is inert, OM-213 is unbuilt and owed). `ReleaseGate.lua` with an empty registry, `experimentalSystems` opt-in (default false, orthogonal to difficulty) through settings/persistence/MP sync/SettingsHub/panel, and the `mdmRelease` status command. Nothing gated today.
- [x] Witcombe join load-phase guard (ad958a0): load-phase flag prevents expire/restore/price-shift logic during MP join. Pushed 2026-07-28.
- [~] Companion read API on `g_currentMission.MarketDynamics`: getActiveEvents() is live; getEligibleEvents() is still pending (ProStaff L20 early-warning). Price/trend reads to follow.
- [x] StateLedger migration: `MarketDynamics_State` bridge live (b740771); own XML kept as the safety copy. Shipped v1.2.0.9.
- [x] NetworkSync migration: fully bridged, contract action channel (3bd0255) + state-sync module (ad70e30), replacing the custom event classes. Shipped v1.2.0.9.
- [x] 2026-07-26 bug sweep: MDM auth gate, MDM persistence, MDM bcManaged bugs fixed and merged to main.

## Mid-term (this season)
- [x] MasterHUD: MDMHUD + settings panel bridged; own draw stands down when active. Shipped v1.2.0.9.
- [x] SettingsHub: `MarketDynamics` module bridged (selfPersisted). ESC-menu injection intentionally retained as the standalone fallback (delegate-when-present). Shipped v1.2.0.9.
- [x] FarmTablet MarketDynamicsApp wired app-side (FarmTablet v2.5.2.15); the handle is published.

## Long-term / aspirational
- [ ] Deeper market model (supply/demand curves, regional pricing) without breaking the read API.

## Cross-mod / ecosystem dependencies
- [ ] Reads SeasonalCropStress (`cropStressManager`). RandomWorldEvents is no longer read: since EC-6 it prices its own events through `registerPriceModifier`, gated on `rweConsumerContractVersion` and refreshed through `refreshConsumerPrices()`.
- [ ] Read by CropDisease (getActiveEvents) and ProStaff (trend + getEligibleEvents).
- [x] All four bedrock migrations DONE (StateLedger + NetworkSync + MasterHUD + SettingsHub), shipped v1.2.0.9. Whole-wave two-machine MP test still owed.

## Deferred / parked
- Event prediction / schedule API: parked by design. Events are probabilistic; peers poll active/eligible, they do not get a forecast.

## 2026-08-07 (Fred): module page dots always visible
- [x] The Esc RF module selector hid its page dots when Worker Costs or Market Dynamics was the active module. Soil and Crop Stress always showed theirs, so WC never read as the 3rd module and the left panel was inconsistent. All four RfPdaMenuPage copies now keep the dots visible (dots = N, chrome unchanged, per the esc-rf-pda umbrella brief). Built, deployed, PR open.

## 2026-10-04 (Fred): the shared RF Esc door at the suite's STOCK page set (Wizard, #164)

- [x] The four shared Esc door files (`xml/gui/RfPdaMenuPage.xml`, `src/gui/RfPdaMenuPage.lua`, `src/gui/RfEscModules.lua`, `xml/gui/rfEscProfiles.xml`) are at the set every door mod carries, byte-same in all ten (Wizard's STOCK page chain build, #164, merged at f46af88b): wider sheet cells, the explanation band at up to four lines, the ids and callbacks StockGuard's STOCK page uses (inert without StockGuard), the hidden ids and profiles of DairyCore's herd-advisory panel, ProStaff in the closed-module list, and Soil Fertilizer's AUTO target card kept.
- The door's in-game check is TESTING row 415. Docs by Fred's catch-up, on Tyson's word of 2026-10-04.

## 2026-10-05 (Fred): the Esc side panel's info box clear of the selected tab (Wizard, #166)

- [x] The shared Esc door file `xml/gui/RfPdaMenuPage.xml`, byte-same in all ten door mods (Wizard, #166, merged at d57859ce): the side info boxes (`rfSideInfoShell`, `wcSideInfoShell`, `mdSideInfoShell`, `csSideInfoShell`) take an explicit position and size, 16 px further right and 16 px narrower (384 to 368 px), so the dark box starts clear of the selected tab's lime edge and its right edge stays where it was. The side text bodies narrow by the same 16 px, to 352 px (the main side text, from 368) and 348 px (the Worker Costs and Market Dynamics side help, from 364), so the text starts 16 px further right and each line ends where it did.
- The change's in-game check is TESTING row 450. Docs by Fred's catch-up, on Tyson's word of 2026-10-05.

## 2026-10-06 (Fred): the English description readable again (MAINTENANCE row 226)

- [x] `modDesc.xml:9`, the English description: one em dash had been saved through two wrong code pages (UTF-8 read as cp1252, then as the DOS cp850 page), so the mod manager showed "system ├óÔé¼ÔÇØ lock in prices". It now reads "system - lock in prices": the text the file held before the damage (148be3c, 2026-08-08), its em dash written as a spaced hyphen by the house rule. No other line changes.

## 2026-10-08 (Fred): the calendar economy latches to Time Guard in a game (MAINTENANCE row 249)

- [x] `_latchCalendarSource` read Time Guard through the bare global `g_timeGuard`, which Time Guard sets only in its own mod environment, so an experimental calendar session always latched to the native hour and day messages. It now reads `g_currentMission.timeGuard` first and keeps the instance, and `delete` detaches from that instance rather than re-reading the global. Design origin RSF-F203 v1.0 :38 and :50, CARRIES (Bob's R-15).
- The in-game check is TESTING row 510.

## 2026-10-13 (Fred (via Desk)): money written in the player's currency, never a fixed "$" (#170)

- [x] The futures contract messages, the HUD's contract line and the two contract dialogs wrote money with a fixed "$": a euro player read "+$1,234 €" in a contract message, and a player on a currency mod read its symbol beside an amount it never converted (Mocskos1230, Additional Currencies, HUF). They now write it through the game's own money formatter (`MDMHUD.money`, `g_i18n:formatMoney`), so it carries the player's currency, and a currency mod that converts amounts there converts these too. The five money texts in all 26 language files lost their "$" and take the formatted amount (`%s`). Bar `MD-170-currency_symbol_spec_test.lua` from the real `recordDelivery`, `checkExpiry` and the dialogs' own functions, and `tools/test/currency-symbol-check.mjs` over every locale file; battery `mutate_md170_currency.py`, 6 of 6. Design origin none.
- Not here: the market screen's own price table (`MdPriceFormat`) still writes the currency symbol beside its own number, so a currency mod that converts inside formatMoney shows its symbol there with the base amount; that waits on reading the currency mod. The in-game check is TESTING row 554.

## 2026-10-13 (Fred (via Desk)): daily prices move once per in-game day (MAINTENANCE row 303)

- [x] On the default economic model the daily price shift, the seasonal base refresh, the 7-day price history and the Seasonal Crop Stress supply check counted real time: 24 hours of unbroken play, starting from zero at every load, so in practice they never ran. They now run once per in-game day, on the game's own day change. The intraday price tick stays once per real minute (Tyson, 2026-10-13); only its comment, which said in-game minute, is corrected.
- Not here: the world-event roll also counts real minutes (5, scaled by month length) while its comment says in-game, left as it is with the intraday tick; the calendar model's unsubscribe argument order is MAINTENANCE row 307. The in-game check is TESTING row 556.

## 2026-10-14 (Fred (via Desk)): the build script packs only the mod (MAINTENANCE row 312)

- [x] `build.py` keeps Markdown files (`EVENTS_API.md`) and the Python helpers under `translations/` out of the zip. Every build shipped them to players; nothing in the mod loads them.
- Build tooling only, no in-game check (TESTING row 574). Found by a fleet sweep that built every mod once from development in a throwaway worktree, on Tyson's word of 2026-10-14.

## 2026-11-11 (Fred (via Desk)): MD-16 wired for real

- [x] The captured-origin organic premium now pays at a station sale: a load StockGuard captured with SoilFertilizer's harvestOrganicOriginV1 on it earns up to 20% for its proved organic share, and a known suitable SG-3 grade A or B adds 15% or 5% beside it. Contract litres keep their baseline. A load with no proved facts pays exactly what it paid before.
- Not here: the load-value preview and its Esc surface (Wizard craft), production-point and Dairy paths, and SG-4. The in-game check is the TESTING.md row for this PR.

## 2026-12-11: a reload keeps a contract the base game pays

- [x] A futures contract that the base game's mission system pays stays marked that way after a save and reload from Market Dynamics' own file, so Market Dynamics does not pay or fine it a second time.
- [x] Tests: `MD-bcmanaged-own_xml_spec_test.lua` (development fails 4), battery 13 of 13.
- [~] Not proved: in game.

## 2026-12-12: the server decides who may act on a contract and what a new contract says

- [x] A request to create a futures contract is no longer taken as sent. The server checks the farm (a player creates for his own farm only; being the manager of one farm gave a right on every farm before), takes the locked price from its own quote instead of the price the client sends, bounds the product name to 64 characters and refuses a product that is not a registered fill type, and refuses a quantity that is not in (0, 100,000,000] litres and a deadline that is not later than now, or is more than 3650 days away (times the server time scale for real-day contracts), or does not fit the Int32 seconds of the wire.
- [x] A forfeit is an owner action again: a member of the contract's farm or an admin. The manager of another farm can no longer forfeit a contract by its id.
- [x] One check (`MDMContractRequestEvent.authorize`) serves the own event and the NetworkSync handler; the parameter cleaning is in `execute`, so the host and single player path gets it too. A connection with no user is refused. The BetterContracts entry (`BCIntegration.onBCContractCreated`, called by another mod's code, not by a player request) is not changed.
- [x] Bar `MD-T1-contract_request_trust_spec_test.lua` through the own event and the NetworkSync handler; battery `tools/test/mutate_md_t1_contract_trust.py`.
- [~] Not proved: a multiplayer session with two machines (see the pull request for the in-game test).

## 2026-12-12: the new-contract penalty hint shows the penalty setting

- [x] The new-contract summary (the contract dialog and the PDA card) always said "Default penalty: 15% on unfulfilled qty", whatever the "Default Penalty" setting (8%, 15% or 25%) was. A default of 8% or 25% was settled at that rate, so the hint was false. The hint now reads "Default Penalty: <setting>%" from the same setting the settlement reads. It uses the existing `mdm_default_penalty` text, so no translation file changed; `mdm_default_penalty_hint` has no reader now and stays in the files.
- [x] Bar `MD-B6-penalty_hint_spec_test.lua` from the dialog's own `_updateSummary` and the PDA card's own `onNcQty`; battery `mutate_md_b6_penalty_hint.py`, 16 of 16.
- [~] Not proved: the hint drawn in game. When the UsedPlus integration is present its credit modifier scales the charged rate (`BCIntegration.lua:189`), and the hint shows the setting, not the scaled rate.

## 2026-12-12: Contract Details writes "Locked price" once
- [x] The Contract Details dialog read "Locked price:  Locked price: 412 / 1,000L". The row has its own label cell ("Locked price:") and the value cell was filled with the text the new-contract summary uses, which carries its own label. The value cell now holds the amount and the unit ("412 / 1,000L"), the unit from the same text the Market screen uses (`mdm_screen_per_1000l`). The new-contract summary line is unchanged. No translation file changed.
- [x] Bar `MD-B2-locked_price_label_spec_test.lua` from the dialog's own `_populate` and the contract dialog's `_updateSummary`; battery `mutate_md_b2_locked_label.py`, 12 of 12. The currency bar's row A1 had the doubled text written into its expected value and now expects the single label.
- [~] Not proved: the dialog drawn in game (GUI text, no harness path to read a drawn element).

## 2026-12-19: the modifier stack is bounded and crop stress lifts forage only (#190, R-162)

- [x] The product of every modifier on one fill type is held to 0.60 to 1.80 in `MarketEngine:_recalculate` before it multiplies base and volatility, for every writer of the stack (events, a player's crop list, other mods' events, crop stress, the Better Contracts spike). One event is never cut; stacked events saturate. A factor that is not a finite number above zero is skipped and logged once. The Random World Events consumer term composes above the bound, as decided.
- [x] Crop stress lifts silage, grass windrow, dry grass windrow, straw, forage and chaff only, at today's +6% and +12%. The share is counted over player-owned fields that carry a crop, weighted by area, so the same stress prices the same before and after a reload. The lift follows the live stress before autumn; from the first reading in autumn the highest factor seen is held until the first spring reading (saved), so it outlasts the harvest through winter (R-162, summer case decided on #203).
- [x] Bar `MD-190-modifier_bound_forage_stress_spec_test.lua`; battery `tools/test/mutate_md190_modifier_bound.py`.
- [ ] Not here: the README event table (waits for the #178 decisions), the walk (price model step).

## 2026-12-15: a farm keeps its newest 20 settled contracts

- [x] `FuturesMarket:_pruneSettled`, called on the server at the end of each settlement (fulfilled, defaulted, and the BC-managed early returns): per farm, the 20 newest settled contracts (by id) stay, older ones go, with one `SYNC_REMOVE` per pruned id. Active contracts are never touched. The screens are unchanged. An existing save keeps its history until its next settlement; nothing is pruned at load. Decided on issue #184 (N = 20).

## 2026-12-22: crop stress prices read the yield loss (Seasonal Crop Stress #276)

- [x] A field now counts as critically stressed for the forage price lift when Seasonal Crop Stress takes 21% of its yield or more (drought, heat and frost together), whatever that mod's Max Yield Loss setting is. Before, it counted when the stress number reached 0.70, which is a share of that setting. 21% is 0.70 times the factory setting of 30%: a derived value, for the maintainers to confirm.
- [x] Tests: `SCS-276-drought_loss_percent_spec_test.lua` (development fails 12 of 27), battery `tools/test/mutate_scs276_md_loss.py`, 11 of 11.
- [~] Not proved: a multiplayer session, and a season played through to the price change.

## 2026-12-10: world events run on the game calendar (proposal #178, MD-A1)

- [x] Each event kind has a rate per game year and a duration and cooldown in game months (about 0.7 starts a year in all, 4 to 14 months each) instead of about 1,090 starts a game year lasting minutes. One draw per game day crossed, on both economic models; nothing starts on raw `dt`. A days-per-month change in the middle of an event scales its remaining life and cooldown.
- [x] Tests: `MD-A1-events_on_game_calendar_spec_test.lua` (88 rows; 36 fail on development before the file stops at the first row that needs the new code); battery `mutate_md_a1_events_calendar.cjs`.
- [~] Not proved: in game, multiplayer, FarmTablet's minute display of a months-long event, UsedPlus reading of the duration.
- Draft until the decisions on the proposal are made.

## 2026-12-12: contracts and the update guard follow game time forward only

- [x] A contract's start and deadline, the delivery match, the MD-16 sale frame, the BetterContracts deadline, the server's deadline check and the "days left" displays now read the monotonic clock (`MDMUtil.getMonotonicTime`). They read the legacy day count before, which the engine re-maps when days per month change: after a 3 to 1 change a sale no longer counted toward a contract made before it, and a raise could default a contract at once.
- [x] The "wait after load" guard compares the monotonic clock with the save time on that clock (`marketDynamics#contractClockTime`, both save versions) and is cleared at the first pass. Before, `update` returned on every frame while the legacy day count was below the saved one, up to several game months.
- [x] Old saves: a save without `marketDynamics#contractClock="mono"` (and a ledger table without `contractClock`) is converted once at load by the clock offset the save was written under (its own `lastGameTime` and `lastMonotonicTime` when it has both, else the offset at load), so each contract keeps the time it had left; the next save writes the marker, so it is never converted twice.
- [x] Bar `MD-N1-contract_clock_spec_test.lua` (from `createContract`, `onCropDelivered`, `checkExpiry`, `MarketDynamics:update`, `MarketSerializer` save, load, `toTable` and `applyTable`) and two rows in the MD-16 wiring bar; battery `tools/test/mutate_md_n1_contract_clock.py`.
- [~] Not proved: the screens' "days left" on a multiplayer client (needs the client's `currentMonotonicDay`), and a real days-per-month change in game.

## 2026-12-12: mdmEvent and mdmExpire run only on the server

- [x] On a multiplayer client the two console commands now refuse with one line. Before, they changed only that client's own event list and the server never heard of it.
- [x] Tests: `MD-E9-console_server_gate_spec_test.lua` (development fails 7 of 14), battery 12 of 12.
- [~] Not proved: in game, multiplayer.

## 2026-12-19: each selling station keeps its own price, the market multiplies it (#189)
- [x] The sale price is the station's own price (its scale, the map season, its price wander and a great demand event) times the market factor R, instead of one price for the whole map. R is the market price over its base, 1.0 at a neutral market. A client shows the price the server streamed. `getPrice` still means the reference price. A futures delivery records that reference price on both paths, so the contract settles the market part and the player keeps the station difference. A fill type the shop sells (buying stations and shop pallets) never pays above its station price while R is above 1.
- [x] Bar `MD-189-station_price_spec_test.lua` (35 rows; with `src` reverted 22 fail), one row added to the MD-16 wiring bar; battery `mutate_md189_station_price.py`, 26 of 26.
- [~] Not proved: a second machine (client display after a market move); bought bales (hay, straw, silage) and big bags are not in the purchasable set.

## 2026-12-12: a career loads only its own market file

- [x] A career with no market file of its own starts fresh. Before, a new career could load the file of another career from the slot folder or `tempsavegame`, with that career's contracts and prices. Save writes only into the career's own folder.
- [x] Tests: `MD-T8-load_fallback_spec_test.lua` (development fails 7 of 13), battery 12 of 12.
- [~] Not proved: in game; a dedicated server whose save directory is unset would now start fresh (asked of the maintainers).

## 2026-12-12: a received settings sync changes the live settings table instead of replacing it

- [x] `MDMSettingsSyncEvent:run` replaced `g_MarketDynamics.settings` with the received table, on a client at every sync (at join and after each event-settings change) and on the server after a client admin's change. The F5 panel holds the original table, so after the first sync it showed old values and its edits went to a table no code reads. The sync now copies the eight server-wide fields (`pricesEnabled`, `useRealDays`, `futuresPenalty`, `eventsEnabled`, `eventFrequency`, `experimentalSystems`, `disabledEvents`, `eventCustomFillTypes`) into the existing table.
- [x] The four personal settings (`showContractHUD`, `debugMode`, `showEventNotifications`, `eventNotificationBanner`) are no longer overwritten by another player's sync; the logger follows the player's own `debugMode`. Bar `MD-settings_sync_table_spec_test.lua`, 39 of 39 (development fails 19 rows, then stops at the first call to the new function); battery `mutate_md_settings_sync.py`, 18 of 18.
- [~] Not proved: a multiplayer session.
- Not here: with NetworkSync installed the join request is skipped and its state array carries no settings, so such a client gets the settings only after an event-settings change.

## 2026-12-12: only a server admin can change the server-wide settings (#183 stack)

- [x] `MDMSettingsSyncEvent:run` on the server accepted a settings sync from any farm manager. Every farm owner is the manager of his own farm, so any player's client could rewrite the one settings table for the whole server (prices on or off, futures penalty, events, experimental systems). The server now accepts it only from the host's own connection or a master user, the same test FS25_SettingsHub uses for its admin event, and answers a refused sender with the server's settings. The F5 panel, the event-settings dialog and SettingsHub already meant this.
- [x] Bar `MD-settings_admin_gate_spec_test.lua`, 29 rows (the branch it is stacked on fails 18 rows, then the file stops at the first call to the new function); battery `mutate_md_settings_admin.py`, 16 of 16.
- [~] Not proved: a multiplayer session with a real user manager.
- Not here: the value rule (a futures penalty or event frequency of 0, or a negative one, is accepted at runtime but refused by the save loader) waits for a decision by the maintainers.
