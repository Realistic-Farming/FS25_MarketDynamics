# Changelog

All notable changes to FS25_MarketDynamics will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

---

## [Unreleased]

### Fixed
- A futures contract that the base game pays now stays marked that way after a save and reload, so Market Dynamics does not pay or fine it a second time.

## [1.4.0.0] - 2026-10-12

> **This is not a final release.** It gives everyone, testers and players, new or returning, everything we have built so far, so nobody has to wait on an old version any longer. The Realistic Farming suite is far from done: we are still building and expanding every mod, and completing it could take months, possibly a year. Expect changes and rough edges along the way, and please report anything that looks wrong.

> **Update Random World Events at the same time.** This release and Random World Events 2.3.0.0 are a pair: event price changes now go through Market Dynamics. An older Random World Events beside this version is safe but its price events do nothing.

### Changed
- Market prices move with the in-game calendar: quotes step once per farming hour and history is kept per day, so prices behave the same at any time speed. World events and supply spikes expire on the same clock.
- With Time Guard installed and Experimental Systems on, the calendar economy follows Time Guard's shared clock.
- Random World Events' price changes now come through Market Dynamics (see above).
- The Market Dynamics Esc page: the price graph has more room, event settings and New Contract are on the glance page, and the old "Open full Market" link is gone.
- Market actions have keyboard defaults (Right Shift) that do not collide with other suite mods.

### Fixed
- Saved prices and futures contracts are restored by product name, so adding or removing a mod that registers fill types no longer moves a price history or a contract onto the wrong product.
- Multiplayer: market history reaches joining and seated players.
- The aggregated median line no longer mixes livestock prices per head with crop prices per litre.
- The market graph samples once every 20 seconds and reuses its numbers, so it costs less frame time.
- Translations: the Esc pages fall back to English instead of showing raw keys, the Korean "Field Detail" label is fixed, the page legend shows a plain dot between page names, and the English description reads correctly in the mod manager.

### Added
- **RandomWorldEvents prices through one path (EC-6).** MarketDynamics now publishes `rweConsumerContractVersion = 1` and a server-only `refreshConsumerPrices()` that recomposes every current quote through the registered consumer modifiers and the clamp, then publishes them on the normal flush. It changes no base price, volatility, stack modifier, history or save state, and returns false on a client or while saved market state is still loading. Ships in the same release as the paired RandomWorldEvents update; update both mods together.
- **Calendar-paced quotes (MD-15 / RSF-F203).** Economic work is now admitted from the canonical monotonic clock instead of raw-dt timer accumulation: one quote step per crossed whole farming hour, one seasonal base refresh and one endpoint-day history sample per new farming day, one world-event roll per accumulated opportunity interval, and absolute canonical expiry for events and BC supply spikes. Serializer v3 persists the canonical fields (with v2 migration); the `MDM-CALENDAR/1` wire format carries the server's exact base/current quote as decimal strings so clients keep the received quote instead of a float32-truncated recomposition. TimeGuard ticks drive the calendar when present, with native environment messages and per-frame polling as fallbacks.
- **Control Center actions** (suite Control Center, requires SettingsHub): `MDM_MARKET_SCREEN`, `MDM_CREATE_CONTRACT`, `MDM_OPEN_SETTINGS`.
- **Playtest fixes:** MarketScreen + graph, MdPriceFormat, RF PDA guest page and Esc profiles, modDesc alignment.

### Removed
- **The built-in RandomWorldEvents price reader (EC-6).** MarketDynamics no longer watches RandomWorldEvents' active event and stacks its own `rwe_*` price factors. The paired RandomWorldEvents registers its own consumer modifier instead, so an event is priced once. The SeasonalCropStress supply pressure in the same bridge is unchanged.

### Fixed
- **Saved prices and futures contracts follow the product name, not the raw fill type index (D7).** Adding or removing a mod that registers fill types shifts every later index; a save restored by index alone put a price history or a contract on the wrong product. The save and the StateLedger block now carry each fill type name and restore by it; a legacy save without names is restored by index once and the log says so.

---

## [1.3.0.0] - 2026-08-04

### Added
- **Release gate.** Market Dynamics now carries a lock registry that keeps experimental systems off until they are deliberately released. The gate is an explicit opt-in, independent of the difficulty setting. No systems are gated yet - this release wires the mechanism only.

---

## [1.2.0.1] - 2026-05-25

### Fixed
- Swapped out the â–²/â–¼ indicators since FS25 does not like it
- Fixed `nill` error from missing l10n string
- Updated all translation files (new keys have been added)

---

## [1.2.0.0] - 2026-05-24

### Added
- **Commodity list sorting** â€” Click the Crop, Price, or Change column header in the Prices tab to sort the list by that field. Click again to reverse the sort direction. An â–²/â–¼ indicator shows the active sort column and direction. Default remains alphabetical by name.

### Fixed
- **Realistic Economy Mod compatibility** â€” MDM now uses the live `EconomyManager.getPricePerLiter` at mission load time (not a source-time snapshot), so economy mods that adjust base prices after MDM loads are automatically picked up as MDM's price base. MDM's own volatility, world events, and futures contracts then apply on top.

---

## [1.1.9.3] - 2026-05-05

### Fixed
- Added a new HUD for when there is a active contract
- Added a dialog that shows up when a event has started
- Added new strings to all 25 translation files

---

## [1.1.9.2] - 2026-05-05

### Fixed
- Added missing deliveryStartTime and bcManaged fields to MarketSerializer and network sync (#64)
- Fixed BCIntegration deadline offset to use daysPerPeriod (#64)
- Added UPIntegration hooks and fixed modifier removal keys (#64)
- Added onLoad and getExtraData fallbacks to all stateless events for save load safety (#64)
- Fixed TradeDisruptionEvent duplicate extra filltype application (#64)
- Added session start grace period to MarketDynamics to prevent immediate contract defaults on server restart (#63, #60)
- Implemented MDMMarketSyncEvent to sync server prices and active events to clients, fixing desyncs (#62)
- Added deterministic oldest-first contract fulfillment logic
- Registered missing dialogs and added nil guards across core systems

---

## [1.1.9.1] - 2026-05-02

### Added
- **Browse Types (extended)** â€” You can now add individual fill types directly to events via the browser UI

### Changed
- Commodity handling expanded â€” events now support **all fill types**, not just crops
- Multiplayer / dedicated server event settings improved for better consistency and reliability

### Fixed
- Contract completion issue that could prevent contracts from finishing correctly

---

## [1.1.9.0] - 2026-05-02

### Added
- **Browse Fill Types Dialog** â€” New scrollable list in the Event Settings UI that shows all currently tracked fill types. Players can now browse valid crop names and click to automatically populate the "Add Fill Type" input field, eliminating manual typing errors.
- **Interactive Browsing** â€” Browse rows now feature hover highlighting and a selection callback system for seamless integration with the Event Fill Type editor.

### Fixed
- Resolved `attempt to index nil with 'new'` crash when attempting to open the Browse Types dialog due to missing source registration in `modDesc.xml`.
- Fixed a `GuiOverlay.renderOverlay` crash caused by assigning nil to element overlays; now using transparent color tables to safely bypass engine rendering.
- Fixed a "white box" visual glitch in the browse dialog by disabling default `ButtonElement` background overlays.
- Corrected profile property naming (`textFocusedColor`) to ensure automatic text highlighting works as expected in the Giants Engine.

---

## [1.1.5.1] - 2026-04-29

### Fixed
- Custom input dialog text field Y-position corrected (was clipping outside container on some resolutions)
- Admin commands reworked for reliability and cleaner output formatting
- Time unit toggle moved into the contract dialog for better UX flow

---

## [1.1.5.0] - 2026-04-29

### Added
- Custom contract quantity â€” new text-input dialog lets you enter any amount instead of being limited to presets
- Custom delivery window â€” type any number of in-game or real-world days for contract deadlines
- MDM Settings Panel â€” new in-game settings UI accessible from the server settings screen

### Fixed
- Save file moved from `savegameDirectory/modSettings/` to `savegameDirectory/` directly, preventing dedicated servers from rejecting uploaded savegames that contain subfolders (#47)
- Existing saves from v1.1.4.x are automatically migrated to the new path on first load
- Qty preset buttons in the contract dialog no longer overflow outside the dialog visual boundary (#46)
- Custom input dialog height increased so hint text is fully visible

---

## [1.1.4.1] - 2026-04-28

### Fixed
- Contract list no longer duplicates or desyncs on dedicated servers
- Contracts now correctly sync to all clients after server load (#43)

---

## [1.1.4.0] - 2026-04-26

### Fixed
- MDM settings tab no longer overwrites the MP Server Settings tab in the ESC menu

---

## [1.1.3.0] - 2026-04-26

### Fixed
- Multiplayer contract sync reliability improvements
- KingMods escape key conflict resolved (#33)
- Comprehensive README added with feature overview and keyboard shortcuts (#32)
- German translation updated

---

## [1.1.2.0] - 2026-04-22

### Added
- Three new world events: **ColdSnap**, **FinancialPanic**, and **ProteinPremium**

---

## [1.1.1.0] - 2026-04-09

### Changed
- BetterContracts integration renamed to **FuturesMission** throughout â€” no functional change, aligns with the correct mod name

### Fixed
- Multiplayer futures contract network sync (#31)
- Network sync and delivery time calculation edge cases
- Duplicate BC contracts no longer created in `onBCContractCreated`
- Game time now uses `MDMUtil.getGameTime` (absolute) instead of `g_currentMission.time`

---

## [1.1.0.0] - 2026-03-29

### Added
- **BetterContracts integration** â€” full BCâ†”MDM handshake; futures contracts exposed to the BC UI
- `BCIntegration.getContractsForFarm` for savegame migration support
- 4 new API functions exposed for BetterContracts cross-mod use
- InfoDialog shown when New Contract is pressed with BetterContracts active

### Fixed
- Price display $0 bug on first load
- Contract click not registering in some UI states
- Volatility calculation edge cases
- Delivery lockout not correctly enforced
- Game freeze prevented when pressing New Contract with BetterContracts active

---

## [1.0.9.2] - 2026-04-22 *(pre-release tag)*

### Added
- ColdSnap, FinancialPanic, ProteinPremium world events

---

## [1.0.0.0] - 2026-03-24

### Added
- **Futures contract system** â€” lock in a price for a future harvest; penalty applies for missed delivery
- **Contract admin dialog** â€” server admins can view, manage, and delete contracts in-game
- **World Events system** â€” randomized global events (trade disruption, drought, bumper harvest, etc.) that shift crop prices
- **Market Settings** â€” dedicated ESC > Settings tab for event frequency, futures penalty, volatility scale, and price toggle
- **UsedPlus integration** â€” futures contract payouts credit the UsedPlus market API when detected
- **25-language localization** â€” full translations shipped at launch
- Contract creation dialog with quantity presets and delivery window selection
- Price history graph per crop on the Market Screen
- HUD settlement notifications when a contract pays out or expires
- Cross-mod API via `g_currentMission.MarketDynamics`

### Fixed
- 7-bug audit pass covering tab UX, N key inputEvent, setTextColor crash
- Native `fs25_dialogButtonBox` used for all dialogs (correct FS25 button bar pattern)
- Dedicated server support â€” simulation runs headless with no GUI dependencies
- Settings tab no longer conflicts with the vanilla settings screen

---

## [0.1.0] - 2026-03-19 *(pre-release)*

### Added
- Initial public pre-release
- MarketEngine with daily + intraday price volatility
- WorldEventSystem with 4 starter events
- FuturesMarket with contract creation and delivery tracking
- MarketSerializer (save/load per savegame)
- Market Screen UI with price graph and contract list tab
- SellingStation hook for automatic futures delivery tracking
- Build script for packaging and deployment
