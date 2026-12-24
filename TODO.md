# TODO: FS25_MarketDynamics

> Ecosystem role: **Markets and Economy** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline, kept current.
> Convention: `[ ]` open · `[~]` in progress · `[x]` done · `[!]` blocked. Newest at the top of each section.

## From the ecosystem audit (Arissani)
- [x] Organic market premium (OM-213, MDM half, 2026-08-05): `OrganicPremiumBridge` registers the reserved "OrganicPremium" consumer modifier, reads SF's `getFarmOrganicFraction` for the selling farm (dedi-safe context from MDM's own sellFillType hook), applies `1 + (P - 1) * frac` with P = 1.20 (AWAITING-SPINE Economy dial). Removed the stale PROVISIONAL clamp-B comment. Ships LOCKED; unlock gated on the FarmTablet market-report line. Built on development, PR open.
- [ ] Expose a stable companion read API so peers stop reading internal tables (`marketEngine.prices`, `worldEvents.active`, `futuresMarket`).
- [ ] Handle capitalization is `g_currentMission.MarketDynamics` (capital M); ensure CropDisease and ProStaff briefs use it, and poll `getActiveEvents()` matching by id string.

## Bugs
- [x] Witcombe join load-gates: expire/restore/price-shift fired during MP join before saved state was settled. Added `_loadPhase` flag in MarketDynamics.lua — zeroes timers and skips all subsystems until onStartMission completes. Commit ad958a0, pushed 2026-07-28.
- [x] MP contract-admin exploit (f15715b): contract admin actions now require an actual admin, not just ownership. Closes a multiplayer path where a non-admin farm owner could trigger admin-only contract actions.
- [x] Daily price shift ran 60x too often (6c54f8c): the daily market price shift fired every 24 in-game minutes instead of once per in-game day. Now fires once per in-game day. This is the ledger's MDM `DAILY_INTERVAL` 60x gremlin (MarketEngine.lua), closed.
- [x] Money-authority (F15-class futures settlement): VERIFIED server-gated in live source. Both settlement paths bail on pure clients before `addMoney` (FuturesMarket.lua:217 `_fulfillContract`, :287 `_defaultContract`, via `if g_currentMission.isClient and not g_currentMission.isServer then return`), plus a double-pay guard (:210). The 2026-07-09 money-authority sweep flagged this as ungated, but it grepped `getIsServer` and missed the valid `.isServer`/`.isClient` field guard. Not a bug.
- [x] 2026-07-26 bug sweep: MDM auth gate, MDM persistence, MDM bcManaged bugs fixed and merged to main. All closed.

## Features / enhancements
- [x] Calendar-paced quotes (MD-15 / RSF-F203, 2026-09-08): canonical monotonic clock admission replaces raw-dt timer accumulation. `MarketEngine:update(dt)` retired no-op; `applyHourlyMovement(n)` one step per crossed whole farming hour (MD-15 equation, skipped-interval endpoint approximation); `appendDailyHistory()` one endpoint-day sample; `refreshBasePrices(false)` once per new farming day. World events: opportunity phase (one roll per whole `300000 * daysPerPeriod` interval, period-length change resets), absolute canonical expiry, never-fired = missing record, legacy v2 fallback. BC spikes expire on the canonical hour; RWE/CS checks once per monotonic day. Serializer v3 (canonical fields, `lastHistoryDay`, `lastMonotonicTime`, v2 migration, `selectMarketSnapshot` precedence, `finalizeRestore` cursor anchoring). Wire format `MDM-CALENDAR/1`: server base/current/endsAt as `%.17g` strings, client retains exact received quote. Calendar source: TimeGuard ticks when present, else native messages, else poll. Spec suite 188 assertions green (66 MD-15 + 122 RSF-F203). Ships LOCKED; PR into development.
- [x] Release gate mechanism (2026-08-04): `ReleaseGate.lua` with an EMPTY registry (Arissani 2026-08-03). `experimentalSystems` opt-in (default false, orthogonal to difficulty) through the coordinator settings, `MarketSerializer` save/load, the MP `MDMSettingsSyncEvent`, the SettingsHub mirror and a settings-panel row. `mdmRelease` status command. Nothing gated; a row drops in the moment a system needs locking.
- [ ] `getEligibleEvents()` to unblock ProStaff L20 early-warning (off-cooldown, not-active events).

## Cross-mod integration
- [x] StateLedger: `MarketDynamics_State` bridge live (Phase 1, delegate-when-present; own XML kept as the safety copy). Commit b740771.
- [x] NetworkSync FULLY bridged. (1) Contract ACTION channel via NS Path 3 (`MarketDynamics_Contract`, anti-spoof + ownership preserved; commit 3bd0255). (2) STATE-sync module (id `FS25_MarketDynamics`, channel `MarketDynamics_Sync`; commit ad70e30): one FULL-snapshot carrying all contracts + market prices + active events, onWriteState/onReadState reuse the hardened MDMContractSyncEvent.execute + MDMMarketSyncEvent.applyState paths (no apply rewrite); sendToClients delegate to markStateDirty, join request skipped when NS active. Serialization round-trip verified. Owed: two-machine MP test.
- [x] MasterHUD: MDMHUD + settings panel bridged (Phase 1); own draw stands down when active.
- [x] SettingsHub: `MarketDynamics` module bridged (Phase 1, selfPersisted). ESC-menu injection retained as the standalone fallback (delegate-when-present).
- [ ] Reads: SeasonalCropStress `cropStressManager` (RandomWorldEvents is not read since EC-6; it registers a consumer price modifier). Read by: CropDisease, ProStaff, RandomWorldEvents (`rweConsumerContractVersion`, `refreshConsumerPrices`).

## Docs / localization
- [ ] Keep all 26 languages in step for any new setting.
- [ ] Update README/version on each release.

## Blocked / waiting on
- [!] MasterHUD admin-tab guard decision (waits on: audit answer, internal `isMasterUser` check vs a panel `adminOnly` flag).
- [!] ProStaff early-warning threshold (waits on: Arissani, whether getEligibleEvents applies a minimum probability filter).
- [x] Bedrock migrations: ALL FOUR bridges DONE (StateLedger + MasterHUD + SettingsHub + NetworkSync action channel AND state-sync). Only the whole-wave two-machine MP test remains.

## Esc panel buttons for MDM as door host (2026-08-07)
- [x] MDM builds the shared Esc door (alphabetically first), so its RfPdaMenuPage now carries the bottom-bar button set for every module (Help, Rotation Planner, Field Detail, Open Worker Manager, Open full Market), with showWhenPaused and cross-mod resolution. Deployed and verified in-game.
- [x] Help button shows only on the Soil module; other modules show Back only.

## Module page dots always visible (2026-08-07)
- [x] The Esc RF module page dots were hidden while Worker Costs or Market Dynamics was active, so WC never read as the 3rd module. All four RfPdaMenuPage copies now keep them visible. Built, deployed, PR open.

## 2026-10-04 (Fred): the shared RF Esc door (Wizard, #164)

- [x] The four shared door files at the suite's STOCK page set, byte-same in all ten door mods; StockGuard's STOCK page chrome inert without StockGuard; the herd-advisory panel hidden.
- [~] In game (owed): TESTING row 415.

## 2026-10-05 (Fred): the Esc side panel's info box (Wizard, #166)

- [x] The side info boxes start clear of the selected tab; text bodies 352 and 348 px wide, so line length and the right edge are unchanged; byte-same in all ten door mods.
- [~] In game (owed): TESTING row 450.

## 2026-10-06 (Fred): modDesc.xml encoding repair (MAINTENANCE row 226)

- [x] One garbled run in the English description decoded back, its em dash written as a spaced hyphen; nothing else touched.
- [~] In game (owed): TESTING row 487.

## 2026-10-08 (Fred): Time Guard calendar latch (MAINTENANCE row 249)

- [x] `src/MarketDynamics.lua`: the latch reads the mission's Time Guard first and keeps it; delete unsubscribes from it. Bar `MAINT-249-timeguard_handle_spec_test.lua`, battery `tools/test/mutate_maint249.py`, 2 of 2.
- [~] In game (owed): TESTING row 510.

## 2026-10-13 (Fred (via Desk)): money in the player's currency (#170)

- [x] `MDMHUD.money` (formatMoney); the contract messages, the HUD contract line and both contract dialogs use it; the five money texts in all 26 locale files without "$". Bars: `MD-170-currency_symbol_spec_test.lua`, `currency-symbol-check.mjs`; battery `mutate_md170_currency.py`, 6 of 6.
- [ ] The market screen's price table (`MdPriceFormat.money`) and graph labels: follow a currency mod's conversion once its hook is known (Additional Currencies).
- [~] In game (owed): TESTING row 554.

## 2026-10-13 (Fred (via Desk)): the incumbent's daily work on the game's day change (MAINTENANCE row 303)

- [x] `MarketDynamics:_latchIncumbentDay` subscribes DAY_CHANGED for an incumbent server session; `_onIncumbentDayChanged` runs `MarketEngine:onDayChanged` (daily shift, base refresh, a send with history) and `MDMExternalIntegration:onIncumbentDay` (the crop-stress check); delete unsubscribes in the engine's argument order. `dailyTimer`, `DAILY_INTERVAL_MS`, `csDailyTimer` and `CS_DAILY_INTERVAL_MS` are gone.
- [x] Bar `MAINT-303-incumbent_day_clock_spec_test.lua`, 32 of 32 (development fails 20). Rows rewritten for the new clock: MD-15 calendar quotes A6 and A7, session latch T7, R1 to R3, R6 and Z30, RSF-F204 E4 to E10, EC-6 X3. Battery `tools/test/mutate_maint303.cjs`, 10 of 10.
- [~] In game (owed): TESTING row 556.

## 2026-10-14 (Fred (via Desk)): build packaging (MAINTENANCE row 312)

- [x] `build.py`: keeps Markdown files (`EVENTS_API.md`) and the Python helpers under `translations/` out of the zip. Every build shipped them to players; nothing in the mod loads them.
- [x] Built from a worktree before and after this change: development's zip had 101 entries, three of them `EVENTS_API.md` and two `translations/*.py` helpers; this branch's has 98, with exactly those three removed, every other entry byte-identical (CRC), nothing added.
- Build tooling only, no in-game check (TESTING row 574).

## 2026-11-11 (Fred (via Desk)): MD-16 wired for real (the organic premium pays per load)

- [x] SG-1 stock view read as a dot call, unwrapped from `{ state, reason, view }`; the page validated as the STOCK route, schema 2, READY, FARM, paging version 1 (`Md16Resolvers._resolveSaleStocks`).
- [x] SG-3 read at `handle.sg3.assessMaterialUse`, through a registered `md16.saleInputs` consumer whose read context admits only the sale being qualified (`Md16Resolvers`).
- [x] SG-2 consumed: `Md16SalePhase` qualifies every server sale inside StockGuard's paid phase (`getNativeSaleInputsV1(nil)`, dot), reads `harvestOrganicOriginV1` and the SG-3 grade, reduces through `Md16Material.reduce`/`partRate`, freezes contract litres at the baseline (`Md16FuturesPlan`), and PriceHook answers the native price read once with that rate.
- [x] Bars: `MD-16-sale_phase_wiring_spec_test.lua` (from `addFillLevelFromTool`), the MD-16 spec's provider cases rebuilt on `fixtures/stockguard_handle_mirror.lua`; battery 12 of 12.
- [ ] The preview (`_resolveSaleQuote`) stays BASELINE_ONLY until the PREVIEW read context and the Wizard load-value surface exist.
- [~] In game (owed): the TESTING.md row for this PR; needs StockGuard #75 and SoilFertilizer #1150 for the origin to be known.

## 2026-12-11: bcManaged kept in the own XML (persistence audit D11)

- [x] `MarketSerializer:save` writes `#bcManaged` for each contract (the loader and the ledger block already carried it). Bar `MD-bcmanaged-own_xml_spec_test.lua` (development fails 4); battery `tools/test/mutate_md_bcmanaged.py`, 13 of 13.
- [ ] Not changed here: the legacy event config migration ordering and the career-save hook question from the same audit row.
- [~] In game (not run).

## 2026-12-12: contract requests are checked on the server

- [x] `MDMContractRequestEvent.authorize` (user check, both transports), `cleanCreateParams` (price, name, quantity, deadline), called from `execute`. `MDMNetworkSyncBridge.onAction` calls the same function instead of its own copy.
- [x] Bar and battery as in ROADMAP.md.
- [~] Owed: a multiplayer check with two machines (a client who is not an admin creates a contract for his own farm and it shows the screen price).
- [ ] Known gap: a member of a farm who is not its manager can still create a very large contract for his own farm and forfeit it at once (the penalty is paid by his own farm). Whether create and forfeit should need the farm manager role is a question for the maintainers.
- [ ] Known gap: a refused request is logged on the server only, the screen is not told.
- [ ] Which product name a contract keeps (internal name, titles by index at display) is the fill type name fix (separate PR); this one only bounds the text.

## 2026-12-12: the new-contract penalty hint shows the penalty setting

- [x] `MDMContractDialog:_updateSummary` and the PDA card's New Contract paint: hint is `mdm_default_penalty` plus the rounded percent of `settings.futuresPenalty` (15% when unset, as `FuturesMarket` does). The setting is synced to clients (`MDMSettingsSyncEvent`), so a client shows the server's value.
- [x] Bar `MD-B6-penalty_hint_spec_test.lua`, 18 rows (development fails all 18: the old text differs even at 15%; the false rows are 8% and 25%); battery 16 of 16.
- [~] In game (owed): set the penalty to 8%, open the new-contract dialog and the PDA card, read the hint. Multiplayer client after a settings change.
- [ ] Not done: the rate after the UsedPlus credit modifier; `mdm_default_penalty_hint` is unused and left in all language files.

## 2026-12-12: Contract Details writes "Locked price" once
- [x] `MDMContractAdminDialog:_populate`: the price value cell is `MDMHUD.money(lockedPrice * 1000) .. " " .. unit`; `mdm_locked_price_fmt` keeps one reader, the new-contract summary.
- [x] Bar `MD-B2-locked_price_label_spec_test.lua`, 10 rows (development fails 6 of them, and row A1 of the currency bar once it expects one label); battery 12 of 12.
- [~] In game (owed): open Contract Details on an active contract and read the price row.
- [ ] Not done: the value cell is 270 px wide (`MDMContractAdminDialog.xml:43`); a long amount in a wide currency was not measured.

## 2026-12-19: the modifier stack is bounded and crop stress lifts forage only (#190)

- [x] `MarketEngine:_recalculate`: modifier product clamped to 0.60 to 1.80 (`MODIFIER_PRODUCT_MIN` and `_MAX`), bad factors skipped and logged once per id. `RWEIntegration`: forage names resolved at each check, share by area over owned cropped fields (`cs.fieldById`, `isFarmlandPlayerOwned`, `lastFruitTypeIndex`), `heldFactor` kept from the first autumn reading until the first spring reading and saved (`marketDynamics.cropStress#heldFactor`, ledger key `cropStressHeld`).
- [x] Bar `MD-190-modifier_bound_forage_stress_spec_test.lua` (development fails 30 of 60 rows); battery 39 of 39.
- [~] In game: see the pull request.
- [x] Summer case decided on #203: the hold starts at the first reading in autumn and ends at the first spring reading; before autumn the lift follows the live stress.
- [ ] Not done: README event table, the walk, the Random World Events term.

## 2026-12-15: a farm keeps its newest 20 settled contracts (#184)

- [x] Bar `MD-184-prune_settled_spec_test.lua` through the real `_fulfillContract` and `_defaultContract` and `checkExpiry`; battery `tools/test/mutate_md184_prune_settled.py`, 17 of 17 (also the two Better Contracts handlers).
- [~] In game (owed): settle 21 contracts for one farm, save and reload, read the contract list and the next contract id.
- [ ] Not done: sorting the screens (the maintainers said it is a separate change if wanted).

## 2026-12-22: crop stress prices read the yield loss (Seasonal Crop Stress #276)

- [x] `MDMExternalIntegration:_criticalShare` reads `1 - getYieldKeepFactor(fieldId)` against 0.21; nil (Seasonal Crop Stress switched off) is no loss; a build without the getter keeps `fieldStress` 0.70.
- [~] Ship in the same release as Seasonal Crop Stress part D (SCS#293), or before it.
- [ ] Open for the maintainers: the 0.21 line, and whether heat and frost loss should count (they do now).

## 2026-12-10: world events run on the game calendar (proposal #178, MD-A1)

- [x] `WorldEventSystem:stepDays(n)`, `_syncPeriodLength`, descriptor fields `ratePerYear`, `cooldownMonths`, `minDurationMonths`, `maxDurationMonths` (old fields still work); the ten event files carry the new values; `_advanceEventDays` replaces the 5 minute event phase; default model draws on `DAY_CHANGED`; event expiry reads the monotonic deadline on both models.
- [~] Owed: in-game check; FarmTablet remaining-time display (other mod); decision 3 (Rare = 0.15), decision 6 (reload re-roll), maize names (MD-A3), stack bound (MD-A2), price tick (MD-A4).
- [ ] Third-party events with the old fields keep minute durations until their authors move to the month fields.

## 2026-12-12: contract clock (MD-N1)

- [x] See ROADMAP.md of the same date. Stacked on the contract request trust PR: its deadline check moves to the same clock (never two clocks in one check).
- [~] Owed: a multiplayer check of the clients' "days left" (probe `currentMonotonicDay` on a client after a days-per-month change); a single player run with a real days-per-month change across a season start.
- [ ] Known gap: `BCIntegration.getDeliveryMs` reads `env.daysPerSeason`, which looks like the wrong field (`daysPerPeriod` is the verified one); not changed here.
- [ ] Known gap: world event deadlines still use the legacy day count (`WorldEventSystem`), as do the incumbent's own timers.

## 2026-12-12: mdmEvent and mdmExpire run only on the server

- [x] `isEventOwner` gate in `src/AdminCommands.lua` (`g_currentMission:getIsServer()`); read-only commands unchanged. Bar `MD-E9-console_server_gate_spec_test.lua`; battery `tools/test/mutate_md_e9_console_gate.py`.
- [ ] Not changed: a remote admin firing events on a dedicated server (needs a network event); the dialog force button; its text names `mdmForceEvent`, which does not exist.
- [~] In game (not run).

## 2026-12-19: each selling station keeps its own price, the market multiplies it (#189)
- [x] `PriceHook`: station price times `MarketEngine:getMarketFactor`, client returns the station price, `toolType` forwarded, MD-16 premium as a ratio on top (`Md16SalePhase.rateFor` returns the baseline as a second value), purchasable cap on R, futures record `getPrice` (the station read stands when Dynamic Prices is off or the fill type is untracked).
- [~] In game (owed): a host with a client, the displayed price after a market move.
- [ ] Not done: bale purchases and big bags are not in the purchasable set (the big bag XML starts with wheat as a template default); a map pallet that sets its fill in another fill unit configuration is not read.

## 2026-12-12: a career loads only its own market file

- [x] `MarketSerializer:load` and `save` use only `<savegameDirectory>/FS25_MarketDynamics.xml`; the `savegame<index>` and `tempsavegame` fallbacks are gone. Bar `MD-T8-load_fallback_spec_test.lua`; battery `tools/test/mutate_md_t8_load_fallback.py`.
- [~] In game (not run).

## 2026-12-12: a contract keeps its product across save and load (#176)

- [x] `FuturesMarket:createContract` replaces the caller's name with the registry's internal name; both contract screens send it too. `FuturesMarket.displayName` is the one place that turns a contract into text (title by index, stored name when the index is unresolved); the HUD, the market list, the PDA rows, the admin dialog, the settlement messages and the UsedPlus deal name use it.
- [x] `MarketSerializer.resolveSavedContractFillType` repairs old saves in both restore paths (own XML and the ledger block): internal name, then title in the current language (with or without a "(hint)"), then the saved index when the saved text is not shaped like an internal name and the index is registered.
- [x] Bar `MD-N2-contract_fill_type_name_spec_test.lua`, battery `tools/test/mutate_md_n2.py`, 16 of 16. `prelude.lua` gains `Utils`, `Mission00` and `FSBaseMission` stubs so a screen file can load.
- [~] In game (owed): a German-language single-player game, make a contract, save, reload, sell.
- [ ] Not changed: price rows (already keyed by the registry's name), BetterContracts' own contract names.

## 2026-12-12: a sale fills the oldest contract first, on both paths

- [x] `FuturesMarket:getMatchingContractIds(farmId, fillTypeIndex, now)` returns the matching active ids sorted by number. `FuturesMarket:onCropDelivered` and `Md16FuturesPlan.freeze` both use it (the plan sorted ids as text before).
- [x] Bar `MD-T10-delivery_order_spec_test.lua`, battery `tools/test/mutate_md_t10.py`, 11 of 11.
- [~] In game (owed): two contracts for one product, one sale across both.
- [ ] Open for the maintainers: oldest first (written rule) or nearest deadline first.

## 2026-12-12: contract settlement messages reach every player of the owning farm

- [x] New `MDMContractNoticeEvent` (farm, kind, fill type index and name, delivered, quantity, net amount). `FuturesMarket:_fulfillContract` and `_defaultContract` call `MDMContractNoticeEvent.announce`: the server shows it for its own local player once and broadcasts it with no local-run flag; a client shows it only when its player belongs to the contract's farm. Registered in `modDesc.xml`.
- [x] Four new texts (`mdm_notice_*`) in all 26 language files, English behind `[EN]` where untranslated. `MD-170` and `MD-16` bars adjusted for the new texts and the event file.
- [x] Bar `MD-T7-settlement_notice_spec_test.lua` and `notice-keys-check.mjs`, battery `tools/test/mutate_md_t7.py`, 21 of 21.
- [~] In game (owed, multiplayer): a client's contract defaults and the client sees the amount the server charged.
- [ ] Not stored: a notice for a farm with no member online.
