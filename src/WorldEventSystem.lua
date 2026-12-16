-- WorldEventSystem.lua
-- Manages the registry, scheduling, and firing of world events that affect prices.
--
-- Events register themselves via MDM_pendingRegistrations (a standalone global
-- set by each events/*.lua file before MarketDynamics exists). The coordinator
-- drains that table in MarketDynamics:_registerDefaultEvents().
--
-- Event descriptor shape:
--   id            string   unique identifier (e.g. "drought")
--   name          string   human-readable name (shown in HUD/console)
--   ratePerYear   number   expected starts per game year while the event is free
--   minIntensity  number   0-1 lower bound for intensity roll
--   maxIntensity  number   0-1 upper bound for intensity roll
--   cooldownMonths     number   minimum gap between starts of this event (game months)
--   minDurationMonths  number   minimum active duration (game months)
--   maxDurationMonths  number   maximum active duration (game months)
--
--   Every rate is per calendar unit of game time, so a game year holds the same
--   events at 1 day or at 28 days per month, at any time scale. Nothing here runs
--   on real milliseconds. Time Guard is not needed: the month length is read from
--   the environment (daysPerPeriod) with or without it.
--
--   Older descriptors (third-party events written to EVENTS_API.md) keep working:
--   probability (chance per 5 game minutes x days per month), cooldownMs,
--   minDurationMs and maxDurationMs (in-game ms, scaled by days per month). Their
--   expected starts per game month are unchanged, but they are drawn once per game
--   day, at most one new event per day.
--   onFire(intensity)    function   called when event fires
--   onExpire(intensity)  function   called when event expires
--
-- Public API:
--   registerEvent(event)              — add an event descriptor to the registry
--   stepDays(n)                       — n game days passed: roll for new events (server)
--   update(dt)                        — expire events whose deadline has passed
--   getActiveEvents()                 — list of active event summaries for GUI
--   forceFireEvent(id, intensity)     — fire immediately (admin/testing)
--   forceExpireEvent(id)              — expire immediately (admin/testing)
--
-- Author: tison (dev-1)

WorldEventSystem = WorldEventSystem or {}
WorldEventSystem.__index = WorldEventSystem

local DAY_MS            = 24 * 60 * 60 * 1000.0  -- float: a 28 day month stays exact in a 32-bit-integer Lua 5.3 too
local LEGACY_TICK_MS    = 5 * 60 * 1000   -- the old roll: every 5 game minutes x days per month
local MIN_COOLDOWN_MS   = 20 * 60 * 1000  -- fallback if a legacy descriptor omits cooldownMs
local DEFAULT_RATE_PER_YEAR = 0.1         -- fallback if a descriptor has no rate at all

-- Months in a game year: the engine's constant, 12 on every map.
local function periodsInYear()
    if Environment ~= nil and type(Environment.PERIODS_IN_YEAR) == "number" and Environment.PERIODS_IN_YEAR > 0 then
        return Environment.PERIODS_IN_YEAR
    end
    return 12
end

-- Game milliseconds in one month on the current map setting.
local function monthMs()
    return MDMUtil.getDaysPerMonth() * DAY_MS
end

-- Expected starts per game day for a descriptor (the hazard rate, not a chance).
function WorldEventSystem.getHazardPerDay(event)
    local days = MDMUtil.getDaysPerMonth()
    if type(event.ratePerYear) == "number" then
        return math.max(0, event.ratePerYear) / (periodsInYear() * days)
    end
    if type(event.probability) == "number" then
        -- Legacy: chance p every LEGACY_TICK_MS x days per month of game time.
        local p = math.min(math.max(event.probability, 0), 0.999999)
        local ticksPerDay = DAY_MS / (LEGACY_TICK_MS * days)
        return -math.log(1 - p) * ticksPerDay
    end
    return DEFAULT_RATE_PER_YEAR / (periodsInYear() * days)
end

-- Duration range of a descriptor in game milliseconds, at the current month length.
function WorldEventSystem.getDurationRangeMs(event)
    if event.minDurationMonths ~= nil or event.maxDurationMonths ~= nil then
        local lo = event.minDurationMonths or event.maxDurationMonths
        local hi = event.maxDurationMonths or event.minDurationMonths
        return lo * monthMs(), math.max(lo, hi) * monthMs()
    end
    local scale = MDMUtil.getMonthLengthScale()
    return (event.minDurationMs or (5 * 60 * 1000)) * scale,
           (event.maxDurationMs or (15 * 60 * 1000)) * scale
end

-- Minimum gap between two starts of a descriptor, in game milliseconds.
function WorldEventSystem.getCooldownMs(event)
    if event.cooldownMonths ~= nil then
        return event.cooldownMonths * monthMs()
    end
    return (event.cooldownMs or MIN_COOLDOWN_MS) * MDMUtil.getMonthLengthScale()
end

function WorldEventSystem.new()
    local self = setmetatable({}, WorldEventSystem)

    -- { [id] = event descriptor (with lastFiredAt added at registration) }
    self.registry = {}
    -- { [id] = { event, endsAt, intensity } }  — currently active events
    self.active        = {}
    self.isInitialized = false

    MDMLog.info("WorldEventSystem initialized")
    return self
end

-- Register a new event type. Rejects duplicate IDs.
function WorldEventSystem:registerEvent(event)
    if self.registry[event.id] then
        MDMLog.warn("WorldEventSystem: duplicate event id '" .. event.id .. "' — ignored")
        return
    end
    -- lastFiredAt starts at -math.huge so the first roll is never blocked by cooldown.
    event.lastFiredAt = -math.huge
    -- Canonical cooldown state (RSF-F203): never-fired is a MISSING record, not
    -- a timestamp of zero. Set at firing from current monotonic time.
    event.lastFiredMonotonicMs = nil
    event.cooldownUntilMonotonicMs = nil
    self.registry[event.id] = event
    MDMLog.info("WorldEventSystem: registered event '" .. event.id .. "'")
end

-- Restore an active event from savegame.
-- Called by MarketSerializer:load() after all events are registered.
-- extraData is an optional string persisted by the event's getExtraData() callback;
-- if the event defines onLoad, that is called instead of onFire so per-event state
-- (e.g. which crops were affected) can be deterministically restored.
-- endsAtMonotonicMs is the canonical deadline (v3 saves). When omitted (legacy
-- migration), it is derived from the public endsAt via the current clock offset.
-- Already-expired records are omitted without a new firing/notification.
function WorldEventSystem:loadActiveEvent(id, endsAt, intensity, extraData, endsAtMonotonicMs)
    local event = self.registry[id]
    if not event then
        MDMLog.warn("WorldEventSystem: cannot restore unknown event '" .. tostring(id) .. "'")
        return
    end

    local legacyNow = MDMUtil.getGameTime()
    local monoNow   = MDMUtil.getMonotonicTime()
    local canonicalEndsAt = endsAtMonotonicMs or (monoNow + (endsAt - legacyNow))
    if canonicalEndsAt <= monoNow then
        MDMLog.info("WorldEventSystem: skipping expired restored event '" .. id .. "'")
        return
    end
    -- Public projection at the current clock offset; reprojected by the
    -- coordinator when the offset changes.
    local publicEndsAt = legacyNow + (canonicalEndsAt - monoNow)

    self.active[id] = {
        event = event,
        endsAt = publicEndsAt,
        endsAtMonotonicMs = canonicalEndsAt,
        intensity = intensity,
    }

    -- Prefer onLoad (deterministic restore) over onFire (which may re-roll random state)
    if event.onLoad then
        event.onLoad(intensity, extraData or "")
    elseif event.onFire then
        event.onFire(intensity)
    end

    -- Re-apply UP market modifier with remaining duration.
    UPIntegration.onWorldEventFired(id, intensity, math.max(0, canonicalEndsAt - monoNow))

    MDMLog.info("WorldEventSystem: restored active event '" .. id .. "' (ends in " ..
        string.format("%.1f", (canonicalEndsAt - monoNow) / 60000) .. "m)")
end

-- Expire events whose canonical deadline has passed. Absolute comparison, so a
-- jump removes an already-active event once without recreating it. Returns the
-- number of events removed.
function WorldEventSystem:expireDue(monotonicNow)
    if g_server == nil then return 0 end
    self:_syncPeriodLength(monotonicNow, MDMUtil.getGameTime())  -- rescale before judging deadlines
    local removed = 0
    for id, active in pairs(self.active) do
        if active.endsAtMonotonicMs and monotonicNow >= active.endsAtMonotonicMs then
            self:_expireEvent(id)
            removed = removed + 1
        end
    end
    return removed
end

-- n game days have passed (n >= 1; a sleep or a time skip passes several at once).
-- The coordinator owns the day cursor (a monotonic day on the calendar path, the
-- engine's DAY_CHANGED on the incumbent path); this performs one draw per free
-- event over those n days, with the chance 1 - exp(-hazard x n), and starts at
-- most one event. When events are disabled no draw happens and no backlog is
-- released on re-enable. Pure clients never roll.
function WorldEventSystem:stepDays(n)
    if g_server == nil then return end
    if type(n) ~= "number" or n ~= n or n < 1 then return end
    local settings = g_MarketDynamics and g_MarketDynamics.settings
    self:_syncPeriodLength(MDMUtil.getMonotonicTime(), MDMUtil.getGameTime())
    if not settings or settings.eventsEnabled == false then return end
    self:_rollForEvents(n)
end

-- The engine changes days per month at a season start and re-maps currentDay, but
-- currentMonotonicDay does not jump. An event's life and a kind's cooldown are in game
-- months, so when the month length changes the remaining life and the time since the
-- last start are scaled by new/old days per month: a 10 month drought stays 10 months,
-- not 28 times longer or shorter. Deadlines live on the monotonic clock; a restored
-- default-model event gets its canonical deadline here from the public one. Server only.
function WorldEventSystem:_syncPeriodLength(monoNow, legacyNow)
    local dpp = MDMUtil.getDaysPerMonth()
    local prev = self._daysPerMonth
    self._daysPerMonth = dpp
    for _, active in pairs(self.active) do
        if active.endsAtMonotonicMs == nil then
            active.endsAtMonotonicMs = monoNow + (active.endsAt - legacyNow)
        end
    end
    if prev == nil or prev == dpp then return end
    local ratio = dpp / prev
    for _, active in pairs(self.active) do
        active.endsAtMonotonicMs = monoNow + (active.endsAtMonotonicMs - monoNow) * ratio
    end
    for _, event in pairs(self.registry) do
        if event.lastFiredMonotonicMs then
            event.lastFiredMonotonicMs = monoNow - (monoNow - event.lastFiredMonotonicMs) * ratio
        end
    end
    self:reprojectPublic(monoNow, legacyNow)
end

-- Reproject public endsAt/lastFiredAt from the canonical fields using the
-- current clock offset (legacyNow - monotonicNow). Canonical deadlines and
-- cooldowns are untouched. Called by the coordinator when the offset changes,
-- including at equal or earlier monotonic time.
function WorldEventSystem:reprojectPublic(monotonicNow, legacyNow)
    local offset = legacyNow - monotonicNow
    for id, active in pairs(self.active) do
        if active.endsAtMonotonicMs then
            active.endsAt = active.endsAtMonotonicMs + offset
        end
    end
    for id, event in pairs(self.registry) do
        if event.lastFiredMonotonicMs then
            event.lastFiredAt = event.lastFiredMonotonicMs + offset
        end
    end
end

-- Expire any events past their end time (monotonic deadline) and publish the change. New events are
-- not rolled here: they start from stepDays, once per game day.
function WorldEventSystem:update(dt)
    if g_server == nil then return end

    local changed = false
    local monoNow, legacyNow = MDMUtil.getMonotonicTime(), MDMUtil.getGameTime()
    self:_syncPeriodLength(monoNow, legacyNow)
    self:reprojectPublic(monoNow, legacyNow)
    for id, active in pairs(self.active) do
        if monoNow >= active.endsAtMonotonicMs then
            self:_expireEvent(id)
            changed = true
        end
    end

    if changed and MDMMarketSyncEvent then
        MDMMarketSyncEvent.sendToClients()
    end
end

-- Returns a list of active event summaries for the HUD and GUI.
-- Each entry: { id, name, intensity, endsAt }
function WorldEventSystem:getActiveEvents()
    local result = {}
    for id, active in pairs(self.active) do
        local desc = self.registry[id]
        local name
        if desc ~= nil then
            name = MDMUtil.resolveEventName(desc)
        else
            name = MDMUtil.resolveEventName(nil, nil, id)
        end
        table.insert(result, {
            id        = id,
            name      = name,
            intensity = active.intensity,
            endsAt    = active.endsAt,
        })
    end
    return result
end

-- Force-fire a registered event at a given intensity (0-1). Admin/testing only.
-- intensity defaults to 1.0 (maximum) if omitted.
-- Returns true on success; false + reason string on failure.
function WorldEventSystem:forceFireEvent(id, intensity)
    local event = self.registry[id]
    if not event then
        return false, "unknown event id '" .. tostring(id) .. "'"
    end
    if self.active[id] then
        return false, "event '" .. id .. "' is already active"
    end

    intensity = math.max(0, math.min(1, intensity or 1.0))
    local legacyNow = MDMUtil.getGameTime()
    local monoNow   = MDMUtil.getMonotonicTime()
    local minDur, maxDur = WorldEventSystem.getDurationRangeMs(event)
    local duration = minDur + math.random() * (maxDur - minDur)

    event.lastFiredAt = legacyNow
    event.lastFiredMonotonicMs = monoNow
    event.cooldownUntilMonotonicMs = monoNow + WorldEventSystem.getCooldownMs(event)
    self.active[id] = {
        event = event,
        endsAt = legacyNow + duration,
        endsAtMonotonicMs = monoNow + duration,
        intensity = intensity,
    }

    MDMLog.info("WorldEventSystem: FORCED '" .. id .. "' intensity=" .. string.format("%.2f", intensity))

    if event.onFire then
        event.onFire(intensity)
    end

    if UPIntegration and UPIntegration.onWorldEventFired then
        UPIntegration.onWorldEventFired(id, intensity, duration)
    end

    -- Show notification if this is a local player (Host/SP)
    if g_client ~= nil and g_MarketDynamics then
        local name = MDMUtil.resolveEventName(event)
        g_MarketDynamics.pendingEventNotificationName = name
        addTimer(1000, "showEventNotification", g_MarketDynamics)
    end

    return true, nil
end

-- Force-expire an active event immediately. Admin/testing only.
-- Returns true on success; false + reason string if the event is not active.
function WorldEventSystem:forceExpireEvent(id)
    if not self.active[id] then
        return false, "event '" .. tostring(id) .. "' is not active"
    end
    self:_expireEvent(id)
    return true, nil
end

-- ---------------------------------------------------------------------------
-- Private
-- ---------------------------------------------------------------------------

-- Iterate all registered events and roll each one for firing over `days` game days.
-- An event is eligible if: not disabled, not currently active, and cooldown has elapsed.
-- Cooldown uses the canonical monotonic clock; never-fired is a missing record.
function WorldEventSystem:_rollForEvents(days)
    days = days or 1
    local monoNow   = MDMUtil.getMonotonicTime()
    local settings  = g_MarketDynamics and g_MarketDynamics.settings
    local freqScale = (settings and settings.eventFrequency) or 1.0
    local disabled  = settings and settings.disabledEvents

    -- Cap at one new event per step to prevent event storms.
    -- Shuffle registry order so no single event is systematically favored.
    local eligible = {}
    for id, event in pairs(self.registry) do
        if not (disabled and disabled[id]) and not self.active[id] then
            local cooldown = WorldEventSystem.getCooldownMs(event)
            local lastFired = event.lastFiredMonotonicMs
            if lastFired == nil then
                -- Legacy fallback (incumbent path / v2 restore): the public
                -- field shares the same epoch in normal operation.
                lastFired = event.lastFiredAt
                if lastFired == nil or lastFired == -math.huge then
                    table.insert(eligible, event)  -- never fired: missing record
                elseif (monoNow - lastFired) >= cooldown then
                    table.insert(eligible, event)
                end
            elseif (monoNow - lastFired) >= cooldown then
                table.insert(eligible, event)
            end
        end
    end
    for i = #eligible, 2, -1 do
        local j = math.random(i)
        eligible[i], eligible[j] = eligible[j], eligible[i]
    end
    for _, event in ipairs(eligible) do
        local chance = 1 - math.exp(-WorldEventSystem.getHazardPerDay(event) * freqScale * days)
        if math.random() < chance then
            self:_fireEvent(event, monoNow)
            break
        end
    end
end

-- Fire an event: roll intensity and duration, record in active table, call onFire.
-- Sets both the canonical monotonic deadline and the public legacy projection.
function WorldEventSystem:_fireEvent(event, monoNow)
    local intensity = event.minIntensity + math.random() * (event.maxIntensity - event.minIntensity)
    local minDur, maxDur = WorldEventSystem.getDurationRangeMs(event)
    local duration  = minDur + math.random() * (maxDur - minDur)
    local legacyNow = MDMUtil.getGameTime()

    event.lastFiredAt = legacyNow
    event.lastFiredMonotonicMs = monoNow
    event.cooldownUntilMonotonicMs = monoNow + WorldEventSystem.getCooldownMs(event)
    self.active[event.id] = {
        event = event,
        endsAt = legacyNow + duration,
        endsAtMonotonicMs = monoNow + duration,
        intensity = intensity,
    }

    MDMLog.info("WorldEventSystem: firing '" .. event.id ..
        "' intensity=" .. string.format("%.2f", intensity))

    if event.onFire then
        event.onFire(intensity)
    end

    UPIntegration.onWorldEventFired(event.id, intensity, duration)

    -- Show notification if this is a local player (Host/SP)
    if g_client ~= nil and g_MarketDynamics then
        local desc = self.registry[event.id] or event
        local name = MDMUtil.resolveEventName(desc)
        g_MarketDynamics.pendingEventNotificationName = name
        addTimer(1000, "showEventNotification", g_MarketDynamics)
    end
end

-- Expire an active event: call onExpire, remove from active table.
function WorldEventSystem:_expireEvent(id)
    local active = self.active[id]
    if not active then return end

    MDMLog.info("WorldEventSystem: event '" .. id .. "' expired")

    local event = self.registry[id]
    if event and event.onExpire then
        event.onExpire(active.intensity)
    end

    UPIntegration.onWorldEventExpired(id)
    self.active[id] = nil
end
