-- MarketDynamics.lua
-- Central coordinator. Creates and owns all subsystems, drives the update loop.
-- Global reference: g_MarketDynamics
--
-- Subsystem ownership:
--   marketEngine   MarketEngine       price state, volatility, modifier stack
--   worldEvents    WorldEventSystem   event registry, scheduling, expiry
--   futuresMarket  FuturesMarket      contract creation and settlement
--   serializer     MarketSerializer   save/load to modSettings XML
--
-- Lifecycle (hooks installed at the bottom of this file at source time):
--   Mission00.load              — create coordinator, set g_MarketDynamics
--   Mission00.loadMission00Finished — init engine, register events, activate
--   Mission00.onStartMission    — load saved state from XML
--   FSBaseMission.update        — tick all subsystems
--   FSBaseMission.draw          — delegate to g_MDMHud if market screen is open
--   FSCareerMissionInfo.saveToXMLFile — persist state
--   FSBaseMission.delete        — cleanup
--
-- Author: tison (dev-1)

MarketDynamics = MarketDynamics or {}
MarketDynamics.__index = MarketDynamics

function MarketDynamics.new(modDir, modName)
    local self = setmetatable({}, MarketDynamics)

    self.modDir   = modDir
    self.modName  = modName
    self.isActive = false
    self._loadPhase = true
    -- Transient, never saved: true once this side holds a complete market
    -- state (server: after restore; client: after its first full snapshot).
    -- Read by the F205 graph sampler (RSF-F204).
    self._marketStateReady = false

    -- Player-configurable settings (persisted by MarketSerializer, edited via SettingsUI)
    -- Add new settings here and wire them in MarketSerializer + SettingsUI.
    self.settings = {
        pricesEnabled        = true,   -- When false, PriceHook passes through to vanilla prices
        debugMode            = false,  -- MDMLog.debugEnabled mirror (also set directly on MDMLog)
        eventsEnabled        = true,   -- When false, WorldEventSystem skips probability rolls
        eventFrequency       = 1.0,   -- Probability scale: 0.4=Rare, 1.0=Normal, 2.0=Frequent
        futuresPenalty       = 0.15,  -- Default penalty fraction on unfulfilled contracts
        showEventNotifications = true, -- Master on/off for world-event alerts
        eventNotificationBanner = false, -- false = pop-up dialog (default), true = discreet banner (#94)
        showContractHUD       = true,  -- Show custom HUD for active contracts
        useRealDays          = false, -- When true, contract delivery windows track real-world time
        disabledEvents       = {},    -- { [eventId] = true } — events that won't roll
        eventCustomFillTypes = {},    -- { [eventId] = { fillTypeName, ... } }
        -- Release-gate opt-in (default false), orthogonal to difficulty. See ReleaseGate.lua.
        experimentalSystems  = false,
    }

    -- Subsystems
    self.marketEngine  = MarketEngine.new()
    self.worldEvents   = WorldEventSystem.new()
    self.futuresMarket = FuturesMarket.new()
    self.serializer    = MarketSerializer

    -- Consumer price modifier registry: external mods register multiplier callbacks
    -- via registerPriceModifier(name, fn). Each registered fn receives a context table
    -- and returns a multiplier that is applied to the final price.
    self.priceModifiers = {}

    -- EC-6 (brief v1.7 section 3.2): read-only capability for FS25_RandomWorldEvents.
    -- 1 means this MarketDynamics has no RandomWorldEvents reader of its own, prices
    -- RandomWorldEvents only through the registered consumer modifier, and offers
    -- refreshConsumerPrices(). A plain number: never saved, never sent, and read by
    -- no MarketDynamics code. A later MarketDynamics that changes that meaning raises it.
    self.rweConsumerContractVersion = 1

    -- Expose BCIntegration so external mods (e.g. BetterContracts) can reach it via
    -- g_MarketDynamics.bcIntegration without depending on the global table name.
    self.bcIntegration = BCIntegration

    self.rweIntegration = MDMRWEIntegration.new(self.marketEngine)

    -- Calendar path state (MD-15 / RSF-F203). The economic clock is the
    -- canonical monotonic time; observation admission replaces raw-dt timer
    -- accumulation. Cursors are anchored at the first valid observation and
    -- persisted by the serializer (v3).
    self.lastObservedMs   = nil   -- monotonic high-water of observations
    self.processedHour    = nil   -- last whole farming hour that produced a quote step
    self.refreshDay       = nil   -- last farming day that refreshed seasonal bases
    self.lastHistoryDay   = nil   -- last farming day that appended an endpoint sample
    self._clockOffset     = nil   -- legacyNow - monoNow; reprojects public fields on change
    self.quoteDirty       = false -- pending final-quote publication (stack changes, hour steps)
    self.displayDirty     = false -- pending display publication (offset reprojection, expiry)
    -- Event opportunity phase (reference contract C): fractional accumulator
    -- over 300000 * daysPerPeriod ms; one roll per accumulated whole interval.
    self.eventPhaseObservedMs = 0
    self.eventPhaseDays       = nil
    self.eventPhase           = 0
    -- Calendar source latch: "timeguard" | "native" | "poll".
    self.calendarSource   = nil
    self._calendarLatched = false

    -- Economic model latch (MD-15 brief section 2 / RSF-F203 "Paired
    -- activation"): "incumbent" | "calendar". Selected once per mission by the
    -- server in onStartMission after saved settings are restored; never
    -- re-read mid-session; nil on a pure client (it never selects).
    self.economicModel  = nil
    self._modelLatched  = false

    local modInfo = g_modManager:getModByName(modName)
    MDMLog.info("MarketDynamics created — v" .. (modInfo and modInfo.version or "?"))
    return self
end

--- Release-gate opt-in. True when the player has explicitly enabled experimental
--- (LOCKED) systems. Orthogonal to difficulty: the two locks stack, see ReleaseGate.lua.
---@return boolean
function MarketDynamics:allowsExperimentalSystems()
    return self.settings.experimentalSystems == true
end

--- True when this session latched the calendar (MD-15) economic model.
---@return boolean
function MarketDynamics:usesCalendarModel()
    return self.economicModel == "calendar"
end

-- Strict per-mission server latch of the economic model (MD-15 brief :35,
-- RSF-F203 :135). Runs once, on the server, after saved settings are selected
-- (own XML, then the StateLedger override). The calendar model is chosen only
-- for settings.experimentalSystems == true; nil, false or a missing settings
-- table select the incumbent. Deliberately NOT routed through the fail-open
-- ReleaseGate.isSystemLive or its EXPERIMENTAL table, and never re-read
-- mid-session: a toggle during play takes effect at the next mission start.
-- Pure clients never select (economicModel stays nil).
function MarketDynamics:_latchEconomicModel()
    if self._modelLatched then return self.economicModel end
    if g_server == nil then return nil end
    self._modelLatched = true

    local settings = self.settings
    if type(settings) == "table" and settings.experimentalSystems == true then
        self.economicModel = "calendar"
    else
        self.economicModel = "incumbent"
    end
    MDMLog.info("MarketDynamics: economic model latched for this mission: " .. self.economicModel)
    return self.economicModel
end

-- Called after mission is fully loaded. Safe to access all game APIs from here.
-- Initialisation order matters: engine must be inited before isActive=true so
-- that PriceHook's vanilla-price snapshot happens without MDM interference.
function MarketDynamics:onMissionLoaded(mission)
    self.marketEngine:init()         -- snapshot vanilla base prices
    self:_registerDefaultEvents()    -- drain MDM_pendingRegistrations
    self.isActive = true             -- PriceHook now routes through MDM
    BCIntegration.init(self.marketEngine, self.futuresMarket)
    UPIntegration.init()
    self.settingsPanel = MDMSettingsPanel.new(self.settings)
    
    MDMAdminCommands_register()

    -- Dialog loader: init + register modal dialogs (client only — no GUI on dedicated servers)
    -- Use g_client ~= nil rather than g_currentMission.isServer: the .isServer property
    -- is unreliable on headless dedicated servers and can be nil during onMissionLoaded.
    if g_client ~= nil then
        MDMDialogLoader.init(self.modDir)
        MDMDialogLoader.register("MDMContractDialog",        MDMContractDialog,        "xml/gui/MDMContractDialog.xml")
        MDMDialogLoader.register("MDMContractAdminDialog",   MDMContractAdminDialog,   "xml/gui/MDMContractAdminDialog.xml")
        MDMDialogLoader.register("MDMCustomInputDialog",     MDMCustomInputDialog,     "xml/gui/MDMCustomInputDialog.xml")
        MDMDialogLoader.register("MDMEventSettingsDialog",   MDMEventSettingsDialog,   "xml/gui/MDMEventSettingsDialog.xml")
        MDMDialogLoader.register("MDMEventFillTypeDialog",   MDMEventFillTypeDialog,   "xml/gui/MDMEventFillTypeDialog.xml")
        MDMDialogLoader.register("MDMBrowseFillTypesDialog", MDMBrowseFillTypesDialog, "xml/gui/MDMBrowseFillTypesDialog.xml")
    end

    -- Detect optional companion mods
    self.rweIntegration:detect()

    -- The calendar tick source is latched in onStartMission, on the server,
    -- only after the economic model is selected (calendar path only).

    -- Register the HUD with MasterHUD (if installed) so it owns the single
    -- suspend-aware draw loop. No-ops safely if MasterHUD is absent; the own
    -- FSBaseMission.draw path (MarketDynamics:draw) stands down when this is active.
    MDMMasterHUDBridge.register(self)

    -- Route the client-initiated contract action through NetworkSync's server-authoritative
    -- action channel when present; the own MDMContractRequestEvent is the fallback. No-op if
    -- NetworkSync is absent. Server->client state broadcasts stay on their own events.
    MDMNetworkSyncBridge.register(self)

    -- OM-213 organic market premium: register the "OrganicPremium" price modifier
    -- (reads SoilFertilizer's organic provenance; a no-op when SF is absent).
    OrganicPremiumBridge.register()

    -- [MD-16] Clear the captured sale components. These are mission-local and
    -- nothing saves them, so a second savegame loaded in the same process would
    -- otherwise start out holding the FIRST save's records and revision counter
    -- until every fill type happened to recalculate.
    -- Guarded because this file must keep working with the MD-16 modules absent,
    -- the same stance MarketEngine already takes for the capture itself.
    if Md16SaleComponents ~= nil then
        Md16SaleComponents.reset()

        -- [MD-16] Prove the retirement constant still names the modifier the
        -- bridge actually registers. The retirement excludes a modifier BY NAME
        -- at the composition point, so if these two strings ever drift apart the
        -- premium silently keeps paying and nothing else in the mod would notice.
        Md16SaleComponents.verifyRetiredModifierBinding()
    end

    -- [MD-16] Nothing from an earlier mission is open, and the md16.saleInputs
    -- consumer is registered on THIS mission's StockGuard handle now, on the
    -- server, so log.txt shows at load whether sale grading can run. A sale
    -- registers it on first need if StockGuard was not ready yet.
    if Md16SalePhase ~= nil then Md16SalePhase.reset() end
    if Md16Resolvers ~= nil then
        Md16Resolvers.releaseLease()
        if g_server ~= nil then pcall(Md16Resolvers.saleInputsLease) end
    end

    MDMLog.info("MarketDynamics: mission loaded, system active")
end

-- Called when the player's savegame session actually starts (load saved data here)
function MarketDynamics:onStartMission(mission)
    -- Use g_server ~= nil as the authoritative server check.
    -- g_currentMission.isServer is unreliable on headless dedicated servers — it can be
    -- nil or false during onStartMission even though the process IS the server, causing
    -- the server to skip loading its XML and instead send a sync-request to itself,
    -- which leaves all contracts empty after every rejoin (issue #51).
    -- Load user event config (extra fill types per event) before loading savegame state
    -- so that any config-based modifiers from active events are applied correctly.
    local savegameDir = (g_currentMission and g_currentMission.missionInfo and
                         g_currentMission.missionInfo.savegameDirectory) or ""
    MDMEventConfig.load(savegameDir)

    if g_server ~= nil then
        self.serializer:load(self)

        -- StateLedger (bedrock) override: when the shared master file carries a
        -- MarketDynamics_State block, it is the load source of truth for the durable
        -- market state (contracts, prices, cooldowns, lastGameTime). It overrides the
        -- state just imported from FS25_MarketDynamics.xml (kept as the safety copy).
        -- Runs before cleanupStaleEntries + reregisterActiveContracts so the ledger
        -- state flows through the same post-load pipeline. No-ops when StateLedger is
        -- absent or the block is empty (own XML stays primary).
        MDMStateLedgerBridge.register(self)
        if MDMStateLedgerBridge.hasState() then
            MDMStateLedgerBridge.applyState(self)
        end

        -- Remove stale entries from removed mods before anything uses the data.
        self.marketEngine:cleanupStaleEntries()
        MDMEventConfig.validateAndClean()
        UPIntegration.reregisterActiveContracts(self.futuresMarket.contracts)

        -- Strict per-mission model latch, after saved settings are selected
        -- (own XML + ledger override above). Fixed for the whole session.
        local model = self:_latchEconomicModel()

        if model == "calendar" then
            -- Anchor the calendar cursors to the current monotonic time so the
            -- first quote step after restore fires within the current farming
            -- hour instead of replaying unobserved hours from a stale or missing
            -- cursor (v2-to-v3 first-anchor migration lives here too).
            self.serializer:finalizeRestore(self)
            -- Only the selected calendar path subscribes to TimeGuard/native
            -- ticks; the incumbent never receives a calendar tick.
            self:_latchCalendarSource()
        else
            -- Incumbent selected (possibly after a v3 save): project the
            -- canonical event dates into the legacy fields and drop the live
            -- calendar cursor so the incumbent timers own subsequent progress
            -- (RSF-F203 :137).
            self.serializer:projectIncumbentRestore(self)
            -- The incumbent's daily work follows the game's day change.
            self:_latchIncumbentDay()
        end
        self._marketStateReady = true
        MDMLog.info("MarketDynamics: savegame data loaded")
    else
        -- When NetworkSync is active it delivers the full state to joining clients, so the
        -- own contract-sync request is only the fallback path.
        if not (MDMNetworkSyncBridge ~= nil and MDMNetworkSyncBridge.stateActive) then
            MDMContractSyncRequestEvent.sendToServer()
            MDMLog.info("MarketDynamics: requested contract sync from server")
        end
    end

    -- Register with SettingsHub (if installed) so FarmTablet's System Settings
    -- app can list Market Dynamics' settings. No-ops safely if SettingsHub is absent.
    MDMSettingsHubBridge.register(self)

    self._loadPhase = false
end

-- Per-frame tick. dt = REAL milliseconds from FSBaseMission.update (only
-- Environment:update scales it by the time scale, environment/Environment.lua:279).
-- Exactly one economic path runs per session, chosen by the server latch:
--   incumbent  raw-dt MarketEngine intraday and WorldEventSystem timers (real
--              time), the daily shift and the RWE crop-stress check on the
--              game's DAY_CHANGED (_onIncumbentDayChanged, MAINTENANCE row 303),
--              and BC mission-time spike expiry (the default while LOCKED);
--   calendar   MD-15 / RSF-F203 admission from the canonical monotonic clock in
--              _reconcile (no raw-dt accumulation: a time jump or speed change
--              yields one current result, never invented history).
-- A pure client has no model and runs neither simulation.
function MarketDynamics:update(dt)
    if not self.isActive then return end
    
    -- Wait at least 1 second for session sync, and ensure environment is valid
    if g_currentMission and g_currentMission.time < 1000 then return end
    
    local now = MDMUtil.getMonotonicTime()
    if now <= 0 then return end -- environment not yet initialized

    -- Safety: If we just loaded, wait until the clock has caught up to the monotonic time of
    -- the save. This prevents immediate contract defaults if the day/time hasn't finished
    -- syncing. It is the monotonic clock, never the legacy day count: the engine re-maps that
    -- when days per month change, and a lower value would stop this whole update for months.
    -- Cleared at the first pass, so it can only ever hold once per load.
    if self.lastSavedContractTime then
        if MDMUtil.getMonotonicTime() < self.lastSavedContractTime then
            return
        end
        self.lastSavedContractTime = nil
    end

    -- Load-phase guard: skip all expire/restore/price-shift logic during the
    -- initial join/load window. The onStartMission() clears this flag once all
    -- saved state is restored. Without this guard, events can expire and contracts
    -- can default prematurely on MP join because the simulation catches up to saved
    -- timestamps before the client has received its full initial state.
    if self._loadPhase then
        -- The incumbent timer must not accumulate during loading and fire on resume.
        self.marketEngine.intradayTimer = 0
        return
    end

    if self.economicModel == "calendar" then
        -- Calendar-path reconciliation: offset reprojection, hourly quote
        -- admission, seasonal base refresh, endpoint-day history, event phase +
        -- expiry, and pending publication flush. Idempotent per observation.
        self:_reconcile()
    elseif self.economicModel == "incumbent" then
        self:_updateIncumbent(dt)
    end

    -- BUILD 22:27b: warm the price-trend ring here rather than only inside a GUI.
    -- MDMMarketScreenGraph.update samples one point per 20s, and draw needs 2, but it
    -- was called ONLY from MarketScreen:update and the Esc Prices page - both of which
    -- run only while that screen is open. So the trend could not plot until the player
    -- had stared at the page for 40 continuous seconds, which is exactly the "PRICE
    -- TREND still empty" report. Sampling beside the engine tick that moves the prices
    -- means the ring is already warm when a screen opens. Same 20s interval, same real
    -- prices from engine.prices - no invented samples, no extra sampling rate.
    if MDMMarketScreenGraph ~= nil and type(MDMMarketScreenGraph.update) == "function" then
        pcall(MDMMarketScreenGraph.update, dt)
    end
    self.rweIntegration:update(dt, self.economicModel) -- CS stress → price modifiers (clock per model); RWE prices itself (EC-6)
    self.futuresMarket:checkExpiry()          -- settle contracts past delivery date
    self.futuresMarket:checkTimeScaleDrift()  -- warn if timeScale changed mid real-day contract
    if self.economicModel == "calendar" then
        BCIntegration.update()                -- expire BC supply spikes on the canonical clock
    else
        BCIntegration.updateIncumbent()       -- expire BC supply spikes on mission time
    end

    if self.settingsPanel then
        self.settingsPanel:update(dt)
    end
end

-- ---------------------------------------------------------------------------
-- Incumbent path (LOCKED default)
-- ---------------------------------------------------------------------------

-- Incumbent per-frame dispatch: the pre-MD-15 raw-dt economic tick. Server
-- only. Runs the engine's intraday/daily timers and the world-event timer,
-- then flushes any publication requested by stack writers (RWE/SCS/BC) during
-- this pass. Never touches the calendar cursors or _reconcile.
function MarketDynamics:_updateIncumbent(dt)
    if g_server == nil then return end
    self.marketEngine:update(dt)     -- intraday and daily price ticks
    self.worldEvents:update(dt)      -- event expiry and probability rolls
    self:_flushPublications()
end

-- ---------------------------------------------------------------------------
-- Calendar path (MD-15 / RSF-F203)
-- ---------------------------------------------------------------------------

-- Per-frame reconciliation. Server-only. Reads the canonical monotonic clock
-- and performs, in order:
--   1. clock-offset reprojection of public event fields (display-only work,
--      independent of the economic high-water — reference contract G);
--   2. observation admission: crossed farming hours → one quote step with
--      n = crossed hours; newly observed farming day → seasonal base refresh +
--      one endpoint-day history sample (reference contract C);
--   3. event opportunity phase: one roll per accumulated whole interval,
--      period-length transition resets the phase (reference contract C);
--   4. canonical expiry of active events (absolute comparison, jump-safe);
--   5. flush of pending publications (quote + display).
-- Idempotent: duplicate or out-of-order observations are inert.
function MarketDynamics:_reconcile()
    if g_server == nil then return end
    if self.economicModel ~= "calendar" then return end
    if self._loadPhase then return end
    if g_currentMission == nil or g_currentMission.environment == nil then return end

    local monoNow   = MDMUtil.getMonotonicTime()
    local legacyNow = MDMUtil.getGameTime()
    if monoNow <= 0 then return end

    -- 1. Clock-offset reprojection (display-only).
    local offset = legacyNow - monoNow
    if offset ~= self._clockOffset then
        self._clockOffset = offset
        self.worldEvents:reprojectPublic(monoNow, legacyNow)
        self.displayDirty = true
    end

    -- 2. Observation admission (quote steps, base refresh, history).
    self:_observeCalendar(monoNow)

    -- 3. Event opportunity phase.
    self:_advanceEventPhase(monoNow)

    -- 4. Canonical expiry.
    if self.worldEvents:expireDue(monoNow) > 0 then
        self.displayDirty = true
    end

    -- 5. Flush pending publications.
    self:_flushPublications()
end

-- Observation admission (reference contract C). The first valid observation
-- only anchors the cursors; a crossed whole farming hour produces exactly one
-- quote step with n = crossed hours; a newly observed farming day refreshes
-- seasonal bases and appends one endpoint-day sample. Rewinds and duplicates
-- are inert; the high-water is never lowered.
function MarketDynamics:_observeCalendar(monotonicMs)
    if g_server == nil then return false end
    if self._loadPhase then return false end
    if type(monotonicMs) ~= "number" then return false end
    if monotonicMs ~= monotonicMs or monotonicMs < 0
        or monotonicMs == math.huge or monotonicMs == -math.huge then
        return false
    end

    local HOUR = 3600000
    local DAY  = 86400000
    local h   = math.floor(monotonicMs / HOUR)
    local day = math.floor(monotonicMs / DAY)

    if self.lastObservedMs == nil then
        self.lastObservedMs, self.processedHour, self.refreshDay, self.lastHistoryDay =
            monotonicMs, h, day, day
        return false
    end
    if monotonicMs <= self.lastObservedMs then return false end
    self.lastObservedMs = math.max(self.lastObservedMs, monotonicMs)
    if h <= self.processedHour then return false end

    local n = h - self.processedHour
    self.processedHour = h
    self.marketEngine:applyHourlyMovement(n)
    self.quoteDirty = true

    if day > self.refreshDay then
        self.refreshDay = day
        self.marketEngine:refreshBasePrices(false)
    end
    if day > self.lastHistoryDay then
        self.lastHistoryDay = day
        self.marketEngine:appendDailyHistory()
    end
    return true
end

-- Event opportunity phase (reference contract C). Phase accumulates
-- (monoNow - observed) / (300000 * daysPerPeriod); each whole interval grants
-- one roll at the current endpoint. A period-length transition resets the
-- phase without granting a roll; a rewind keeps the high-water.
function MarketDynamics:_advanceEventPhase(monoNow)
    local env  = g_currentMission and g_currentMission.environment
    local days = (env and env.daysPerPeriod) or 30
    if days ~= self.eventPhaseDays then
        self.eventPhaseObservedMs = math.max(self.eventPhaseObservedMs or monoNow, monoNow)
        self.eventPhaseDays = days
        self.eventPhase = 0
        return
    end
    if monoNow <= (self.eventPhaseObservedMs or monoNow) then return end
    local total = self.eventPhase + (monoNow - self.eventPhaseObservedMs) / (300000 * days)
    local due = math.floor(total)
    self.eventPhaseObservedMs = monoNow
    self.eventPhase = total - due
    if due > 0 then
        self.worldEvents:rollOpportunity()
    end
end

-- Flush pending publications (reference contract G). Flags are cleared BEFORE
-- publishing so a request arriving during publication remains pending for the
-- next flush.
function MarketDynamics:_flushPublications()
    if g_server == nil then return end
    if not (self.quoteDirty or self.displayDirty) then return end
    self.quoteDirty, self.displayDirty = false, false
    self:publishMarketState()
end

-- Publish the current market state to clients (own event, or NetworkSync's
-- state module when present — sendToClients routes internally).
function MarketDynamics:publishMarketState()
    if g_server == nil then return end
    if MDMMarketSyncEvent ~= nil then
        -- Calendar path publisher, fired after a day may have been appended:
        -- history is always included (RSF-F204).
        MDMMarketSyncEvent.sendToClients(true)
    end
end

-- Request a final-quote publication. Called by MarketEngine on every successful
-- server stack mutation (addModifier / removeModifierById). Pure clients cannot
-- create outgoing quote work.
function MarketDynamics:requestQuotePublication()
    if g_server == nil then return end
    self.quoteDirty = true
end

-- Latch the calendar source (RSF-F203 "when present" rule): when FS25_TimeGuard
-- is present its calendar ticks drive the economic clock; otherwise the native
-- environment messages do. The observation admission makes duplicate or
-- out-of-order ticks inert either way, and the per-frame _reconcile remains the
-- safety net. Falls back to per-frame polling when neither is available.
-- Only the server's selected calendar session subscribes (no ticks on the
-- incumbent, none on a pure client).
function MarketDynamics:_latchCalendarSource()
    if self._calendarLatched then return end
    if g_server == nil or self.economicModel ~= "calendar" then return end
    self._calendarLatched = true

    -- [MAINTENANCE row 249] TimeGuard's handle from the mission (TimeGuard main.lua:48), as RSF-F203 :50
    -- asks ("bind to the actual mission handle ... retain the actual provider instance"): TimeGuard
    -- writes g_timeGuard into its own mod environment (getfenv(0), :38), so a bare read here is nil
    -- in a game and the calendar always fell back to the native messages. The instance is kept so
    -- delete detaches from the provider it attached to. The bare global stays as the fallback.
    local tg = (g_currentMission ~= nil and g_currentMission.timeGuard) or g_timeGuard
    if tg ~= nil and type(tg.subscribeTick) == "function" then
        self.calendarSource = "timeguard"
        self._calendarTimeGuard = tg
        tg:subscribeTick("hour", "MDM-calendar", function(ctx) self:_onCalendarTick("hour", ctx) end)
        tg:subscribeTick("day",  "MDM-calendar", function(ctx) self:_onCalendarTick("day", ctx) end)
        MDMLog.info("MarketDynamics: calendar source latched to FS25_TimeGuard ticks")
        return
    end

    if g_messageCenter ~= nil and MessageType ~= nil then
        self.calendarSource = "native"
        g_messageCenter:subscribe(MessageType.HOUR_CHANGED, self._onNativeHourChanged, self)
        g_messageCenter:subscribe(MessageType.DAY_CHANGED,  self._onNativeDayChanged,  self)
        MDMLog.info("MarketDynamics: calendar source latched to native environment messages")
        return
    end

    self.calendarSource = "poll"
    MDMLog.info("MarketDynamics: calendar source latched to per-frame polling")
end

-- TimeGuard tick callback. Reconciles at the tick boundary; the admission model
-- makes this idempotent with the per-frame reconcile. Inert unless this
-- session selected the calendar model (the incumbent never subscribes, and a
-- stray tick must not enter the calendar path).
function MarketDynamics:_onCalendarTick(event, ctx)
    if g_server == nil or self._loadPhase or self.economicModel ~= "calendar" then return end
    self:_reconcile()
end

-- Native message-center callbacks (same idempotent reconcile, same guard).
function MarketDynamics:_onNativeHourChanged()
    if g_server == nil or self._loadPhase or self.economicModel ~= "calendar" then return end
    self:_reconcile()
end

-- MAINTENANCE row 303: the incumbent's daily shift, seasonal base refresh, history
-- sample and crop-stress check run once per in-game day, from the engine's
-- DAY_CHANGED message (environment/Environment.lua:408). They used to add up the
-- frame's dt, which is real time and was never saved, so they waited for 24 real
-- hours of play. Server only, incumbent sessions only, once per mission.
function MarketDynamics:_latchIncumbentDay()
    if self._incumbentDayLatched then return end
    if g_server == nil or self.economicModel ~= "incumbent" then return end
    if g_messageCenter == nil or MessageType == nil or MessageType.DAY_CHANGED == nil then return end
    g_messageCenter:subscribe(MessageType.DAY_CHANGED, self._onIncumbentDayChanged, self)
    self._incumbentDayLatched = true
end

function MarketDynamics:_onIncumbentDayChanged()
    if g_server == nil or self._loadPhase or not self.isActive then return end
    if self.economicModel ~= "incumbent" then return end
    self.marketEngine:onDayChanged()
    self.rweIntegration:onIncumbentDay()
end

function MarketDynamics:_onNativeDayChanged()
    if g_server == nil or self._loadPhase or self.economicModel ~= "calendar" then return end
    self:_reconcile()
end

-- Per-frame draw. Delegates to g_MDMHud if the market screen registers one.
-- When MasterHUD is present it owns the draw loop (MDMMasterHUDBridge.drawStack
-- runs the identical body), so this hook stands down to avoid drawing twice.
function MarketDynamics:draw()
    if not self.isActive then return end
    if MDMMasterHUDBridge and MDMMasterHUDBridge.active then return end
    if MDMMasterHUDBridge then
        MDMMasterHUDBridge.drawStack()
        return
    end
    if g_MDMHud then
        g_MDMHud:draw()
    end
    if self.settingsPanel then
        self.settingsPanel:draw()
    end
end

-- Mouse event pass-through
function MarketDynamics:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if not self.isActive then return end
    if g_MDMHud then
        if button == Input.MOUSE_BUTTON_WHEEL_UP or button == Input.MOUSE_BUTTON_WHEEL_DOWN then
            g_MDMHud:scrollEvent(posX, posY, button)
        else
            g_MDMHud:mouseEvent(posX, posY, isDown, isUp, button)
        end
    end
    if self.settingsPanel then
        self.settingsPanel:onMouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    end
end

-- Toggle Settings Panel
function MarketDynamics:toggleSettings()
    MDMLog.info("[MDM] MarketDynamics:toggleSettings triggered")
    if self.settingsPanel then
        self.settingsPanel:toggle()
    else
        MDMLog.warn("[MDM] MarketDynamics:toggleSettings called but settingsPanel is nil")
    end
end

-- Triggered by FSCareerMissionInfo.saveToXMLFile.
function MarketDynamics:save(xmlFile)
    if not self.isActive then return end
    -- Contracts are server-authoritative. On a dedicated server both the headless
    -- process and each connected client receive the saveToXMLFile hook. If clients
    -- are allowed to write, they overwrite the server's correct contract list with
    -- their own (empty or stale) copy. Guard to server only.
    if g_server == nil then return end
    self.serializer:save(self)
end

function MarketDynamics:delete()
    self.isActive = false
    self._marketStateReady = false
    -- Unsubscribe the latched calendar source: the TimeGuard instance it attached to (row 249,
    -- RSF-F203 :50 "detach at delete"), not a re-read of the global.
    local tg = self._calendarTimeGuard
    if self.calendarSource == "timeguard" and tg ~= nil
        and type(tg.unsubscribeTick) == "function" then
        tg:unsubscribeTick("hour", "MDM-calendar")
        tg:unsubscribeTick("day",  "MDM-calendar")
    elseif self.calendarSource == "native" and g_messageCenter ~= nil then
        g_messageCenter:unsubscribe(MessageType.HOUR_CHANGED, self._onNativeHourChanged, self)
        g_messageCenter:unsubscribe(MessageType.DAY_CHANGED,  self._onNativeDayChanged,  self)
    end
    -- The engine's order is (messageType, callbackTarget, callback), MessageCenter.lua:53.
    if self._incumbentDayLatched and g_messageCenter ~= nil then
        g_messageCenter:unsubscribe(MessageType.DAY_CHANGED, self, self._onIncumbentDayChanged)
        self._incumbentDayLatched = false
    end
    self.rweIntegration:cleanup()
    MDMAdminCommands_remove()
    MDMDialogLoader.cleanup()
    if g_MDMHud then
        g_MDMHud:delete()
    end
    OrganicPremiumBridge.unregister()
    -- [MD-16] Drop the captured components with the mission that produced them.
    if Md16SaleComponents ~= nil then Md16SaleComponents.reset() end
    -- [MD-16] Withdraw the md16.saleInputs consumer from the handle it was
    -- issued on, and drop any sale entry and derived outcome.
    if Md16SalePhase ~= nil then Md16SalePhase.reset() end
    if Md16Resolvers ~= nil then
        Md16Resolvers.releaseLease()
        Md16Resolvers.invalidate()
    end
    MDMLog.info("MarketDynamics: deleted")
end

-- ---------------------------------------------------------------------------
-- Price Modifier Registry
-- ---------------------------------------------------------------------------

---Register a consumer price modifier. The callback receives a context table and must
---return a positive number (multiplier) or nil to opt out of this fill type.
---@param name string  Unique identifier (e.g. mod name or system name)
---@param fn   function(ctx) -> number|nil
function MarketDynamics:registerPriceModifier(name, fn)
    self.priceModifiers[name] = fn
    MDMLog.info("MarketDynamics: registered price modifier '" .. tostring(name) .. "'")
end

---Remove a previously registered consumer price modifier by name.
---@param name string
function MarketDynamics:unregisterPriceModifier(name)
    self.priceModifiers[name] = nil
    MDMLog.info("MarketDynamics: unregistered price modifier '" .. tostring(name) .. "'")
end

---Recompose every current quote through the registered consumer modifiers and the
---clamp, now, and request their publication (EC-6, brief v1.7 section 3.2; offered at
---rweConsumerContractVersion 1). The one way another mod can ask MarketDynamics to
---recompose its current quotes: a consumer whose term just ended or narrowed calls it
---so a cached quote cannot keep that term until the next market update.
---
---Composition and publication stay MarketDynamics-owned. It changes no base price,
---volatility, stack modifier, history or save state: composeAll re-runs _recalculate,
---which only rewrites each entry's current quote. A true return means the recompose
---ran and publication was requested; the quotes reach clients on the next publication
---flush of MarketDynamics' own update pass, which waits out the first second of mission
---time and any saved-time catch-up.
---@return boolean composed  false on a client, or while saved market state is still loading
function MarketDynamics:refreshConsumerPrices()
    if g_server == nil then return false end
    if self._loadPhase then return false end
    self.marketEngine:composeAll()
    self:requestQuotePublication()
    return true
end

-- ---------------------------------------------------------------------------
-- UI Helpers
-- ---------------------------------------------------------------------------

---Announce a world event on the suite's non-blocking notice channel.
---
--- BUILD 15:39 (PB-13). This used to default to a YesNoDialog asking whether to
--- open the Market Screen. A world event starting is not a player decision - the
--- event fires either way and the answer changes nothing about the world - so
--- the modal bought nothing and cost a full-screen dim, a focus steal and a
--- pause, three times in one of Brian's short sessions, on top of an open
--- console. DESIGN 15:00 §6 retires it: every current market event uses the
--- non-blocking line, and no market event qualifies to escalate to a modal.
---
--- Pacing, folding and the queue-while-covered rule all live in MasterHUD's
--- shared notice queue, so Market Dynamics decides only what to say. Without
--- MasterHUD the mod still ships standalone and falls back to the game's own
--- notification list - never back to a dialog.
---@param eventListString string Concatenated list of event names.
function MarketDynamics:showEventNotification(eventListString)
    -- If eventListString is not a string (e.g. nil or self from addTimer), 
    -- try to use the stored pending name.
    if type(eventListString) ~= "string" then
        eventListString = self.pendingEventNotificationName
    end
    self.pendingEventNotificationName = nil

    MDMLog.info("MarketDynamics:showEventNotification triggered for: " .. tostring(eventListString))
    
    if not eventListString or eventListString == "" then
        MDMLog.warn("MarketDynamics: notification triggered but event name is nil/empty")
        return
    end

    if not self.settings.showEventNotifications then 
        MDMLog.info("MarketDynamics: notifications disabled in settings")
        return 
    end
    -- Guard against dedicated server (no GUI)
    if g_client == nil or g_gui == nil then 
        MDMLog.info("MarketDynamics: g_client or g_gui is nil")
        return 
    end

    -- getText returns truthy "Missing '…'" when l10n failed to load; never paint that.
    local title = (MDMUtil and MDMUtil.getModText("mdm_screen_title")) or "Market Dynamics"

    -- One line, no question. The event is already listed on the Market Screen's
    -- Events tab, which is where a player who wants the detail goes.
    local msg = string.format("%s: %s", title, eventListString)

    -- Preferred path: the suite's shared queue. It is the thing that guarantees
    -- one line per in-game-day window, folds a burst into "+N more today", and
    -- stays silent while the tablet or the Esc menu is up.
    local hud = (g_currentMission and g_currentMission.masterHUD) or g_masterHUD
    if hud ~= nil and type(hud.postNotice) == "function" then
        local ok, posted = pcall(hud.postNotice, hud, {
            topic = "mdm_world_event",
            text  = msg,
        })
        if ok and posted then
            MDMLog.info("MarketDynamics: event notice queued on the shared channel")
            return
        end
    end

    -- Standalone fallback: still non-blocking, still not a dialog.
    if g_currentMission and g_currentMission.addIngameNotification then
        g_currentMission:addIngameNotification(FSBaseMission.INGAME_NOTIFICATION_INFO, msg)
        MDMLog.info("MarketDynamics: event notification shown (no MasterHUD)")
    else
        MDMLog.warn("MarketDynamics: addIngameNotification unavailable - notification skipped")
    end
end

-- ---------------------------------------------------------------------------
-- Private
-- ---------------------------------------------------------------------------

function MarketDynamics:_registerDefaultEvents()
    -- Events are self-registering — this just ensures they're called
    -- Each event file calls WorldEventSystem:registerEvent on g_MarketDynamics.worldEvents
    -- Registration happens in events/*.lua after this coordinator is created

    -- Drain deferred registrations pushed by event files at source() time.
    -- Uses MDM_pendingRegistrations (standalone global) because MarketDynamics
    -- didn't exist yet when those files were sourced.
    if MDM_pendingRegistrations then
        for _, reg in ipairs(MDM_pendingRegistrations) do
            self.worldEvents:registerEvent(reg)
        end
        MDM_pendingRegistrations = nil
    end
end
