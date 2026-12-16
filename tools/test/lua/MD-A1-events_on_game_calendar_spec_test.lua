--!load: src/Logger.lua, src/MarketEngine.lua, src/WorldEventSystem.lua, src/RWEIntegration.lua, src/BCIntegration.lua, src/MarketSerializer.lua, src/MarketDynamics.lua, src/events/BiofuelInitiativeEvent.lua, src/events/BumperHarvestEvent.lua, src/events/ColdSnapEvent.lua, src/events/DroughtEvent.lua, src/events/FinancialPanicEvent.lua, src/events/GeopoliticalEvent.lua, src/events/LivestockBoomEvent.lua, src/events/PestOutbreakEvent.lua, src/events/ProteinPremiumEvent.lua, src/events/TradeDisruptionEvent.lua
-- MD-A1 (Class A theme 1, the clock contract): world events run on the game calendar.
--
-- Before: a world event was rolled every 5 game minutes times days per month (calendar
-- model) or every 5 REAL minutes times days per month (default model), with the ten
-- probabilities adding up to 0.53 a roll, so about 90 events started in one game month
-- at 1x, fewer at a higher time scale. A drought lasted 10 to 20 game minutes times days
-- per month, about 1% of a month.
-- Now: each kind has a rate per game year and a duration and a cooldown in game months;
-- one draw is made per game day crossed (a sleep or a skip crosses several), so a game
-- year holds the same events at 1 or 28 days per month and at any time scale, and
-- nothing starts on raw dt. Time Guard is not read: the month length comes from the
-- environment.
--
-- Entry points: the real MarketDynamics.new, onStartMission and update (both models), the
-- engine's DAY_CHANGED message for the default model, the real WorldEventSystem with the
-- ten real event files, and the real Logger.lua clock helpers. No game, network or
-- rendering behaviour is proved here.
--   A  calendar model: events per game year at 1, 15 and 28 days per month
--   B  default model: events per game year at 1x, 60x and 120x, and at 28 days per month
--   C  nothing starts on raw dt or on a repeated clock reading
--   D  durations are in game months at every month length
--   E  an event stays on its price for its whole life, on both models
--   F  cooldown in game months
--   G  settings: events off, one event off, frequency
--   H  a skip draws over the whole span, once
--   I  a days-per-month change mid-run
--   J  pure clients roll nothing
--   K  third-party descriptors with the old fields keep their monthly rate
--   L  Time Guard is not needed
--   M  save and reload in the middle of an event

-- ── bench shim (as MAINT-303-incumbent_day_clock_spec_test.lua) ──────────
Logging = { info = function() end, warning = function() end, error = function() end }
MessageType = { HOUR_CHANGED = 1, DAY_CHANGED = 2 }
g_timeGuard = nil
g_modManager = { getModByName = function() return nil end }
MDMEventConfig = {
  load = function() end, validateAndClean = function() end,
  applyExtra = function() end, removeExtra = function() end, getExtraFillTypes = function() return {} end,
}
MDMStateLedgerBridge = { register = function() end, hasState = function() return false end, applyState = function() end }
MDMSettingsHubBridge = { register = function() end }
MDMNetworkSyncBridge = { stateActive = false, register = function() end }
local starts = {}
UPIntegration = {
  reregisterActiveContracts = function() end, save = function() end, load = function() end,
  onWorldEventExpired = function() end, init = function() end,
  onWorldEventFired = function(id, intensity, durationMs)
    starts[#starts + 1] = { id = id, dur = durationMs, mono = MDMUtil.getMonotonicTime() }
  end,
}
MDMContractSyncRequestEvent = { sendToServer = function() end }
FuturesMarket = { new = function()
  return { contracts = {}, nextId = 1, checkExpiry = function() end, checkTimeScaleDrift = function() end }
end }
MDMAdminCommands_remove = function() end
MDMDialogLoader = { cleanup = function() end }
OrganicPremiumBridge = { unregister = function() end }
MDMMarketSyncEvent = { sendToClients = function() end }
MDMGetVanillaPrice = function(_, fillTypeIndex) return fillTypeIndex == 2 and 150 or nil end
g_fillTypeManager = {
  getFillTypes = function() return { { index = 2 } } end,
  getFillTypeByName = function(_, name) if name == "WHEAT" then return { index = 2 } end end,
}

local xmlStore = {}
local function xmlHandle(t)
  local h = { _t = t }
  function h:setString(k, v) self._t[k] = v end
  function h:setInt(k, v)    self._t[k] = v end
  function h:setFloat(k, v)  self._t[k] = v end
  function h:setBool(k, v)   self._t[k] = v end
  function h:getString(k) local v = self._t[k]; if v ~= nil then return tostring(v) end end
  function h:getInt(k)    local v = self._t[k]; if type(v) == "number" then return v end end
  function h:getFloat(k)  local v = self._t[k]; if type(v) == "number" then return v end end
  function h:getBool(k)   local v = self._t[k]; if type(v) == "boolean" then return v end end
  function h:hasProperty(k)
    for key in pairs(self._t) do
      if key == k or key:sub(1, #k + 1) == k .. "#" or key:sub(1, #k + 1) == k .. "." then return true end
    end
    return false
  end
  function h:save() end
  function h:delete() end
  return h
end
XMLFile = {
  create = function(_, path) xmlStore[path] = {}; return xmlHandle(xmlStore[path]) end,
  load   = function(_, path) if xmlStore[path] then return xmlHandle(xmlStore[path]) end end,
}
function fileExists(path) return xmlStore[path] ~= nil end
function getUserProfileAppPath() return "profile/" end

local function newMessageCenter()
  local mc = { subscribers = {} }
  function mc:subscribe(messageType, callback, callbackTarget)
    local list = self.subscribers[messageType] or {}
    self.subscribers[messageType] = list
    list[#list + 1] = { callback = callback, callbackTarget = callbackTarget }
  end
  function mc:unsubscribe(messageType, callbackTarget, callback)
    local list = self.subscribers[messageType]
    if list == nil then return end
    for i = #list, 1, -1 do
      local info = list[i]
      if info.callbackTarget == callbackTarget and (callback == nil or info.callback == callback) then
        table.remove(list, i)
      end
    end
  end
  function mc:publish(messageType, ...)
    for _, info in ipairs(self.subscribers[messageType] or {}) do
      if info.callbackTarget == nil then info.callback(...) else info.callback(info.callbackTarget, ...) end
    end
  end
  return mc
end


-- A seeded generator of our own: fengari's math.random is coarse (about 2.2 times too many
-- draws below 0.00024), which would read as a bias in a daily draw of 0.0002. Park and
-- Miller's minimal standard generator is exact in doubles and deterministic.
do
  local seed = 1.0
  local function nextU()
    seed = (seed * 16807.0) % 2147483647.0
    return (seed - 1.0) / 2147483646.0
  end
  math.randomseed = function(s)
    seed = (math.floor(s) % 2147483646) + 1.0
    for _ = 1, 20 do nextU() end
  end
  math.random = function(a, b)
    local u = nextU()
    if a == nil then return u end
    if b == nil then return math.floor(u * a) + 1 end
    return a + math.floor(u * (b - a + 1))
  end
end

-- The ten real descriptors, captured before any coordinator drains them.
local DESCS = MDM_pendingRegistrations
local DAY = 86400000.0
local MONTH_KINDS = {}   -- id -> descriptor, for the duration rows
for _, d in ipairs(DESCS) do MONTH_KINDS[d.id] = d end

local env
local function setClock(monoDay, dayTime)
  -- floats: fengari's Lua 5.3 integers are 32 bits, the game's Lua numbers are doubles
  env.currentMonotonicDay = monoDay + 0.0
  env.currentDay = monoDay + 0.0
  env.dayTime = (dayTime or 0) + 0.0
end

-- A session on one model, at a month length. extra = list of descriptors to add.
local function newSession(opts)
  opts = opts or {}
  if opts.client then g_server = nil else g_server = {} end
  g_messageCenter = newMessageCenter()
  local day0 = (opts.day or 100) + 0.0
  env = { currentDay = day0, currentMonotonicDay = day0, dayTime = 0.0, daysPerPeriod = (opts.dpp or 1) + 0.0 }
  g_currentMission = {
    time = 5000, environment = env,
    missionInfo = { savegameDirectory = "sg", savegameIndex = 1 },
    economyManager = {},
  }
  if not opts.keepStore then xmlStore = {} end
  local mdm = MarketDynamics.new("dir/", "FS25_MarketDynamics")
  if opts.calendar then mdm.settings.experimentalSystems = true end
  for k, v in pairs(opts.settings or {}) do mdm.settings[k] = v end
  mdm.marketEngine.prices[2] = { base = 100, current = 100, volatilityFactor = 1, modifiers = {}, history = {} }
  MDM_pendingRegistrations = {}
  for _, d in ipairs(DESCS) do
    local copy = {}
    for k, v in pairs(d) do copy[k] = v end
    MDM_pendingRegistrations[#MDM_pendingRegistrations + 1] = copy
  end
  for _, d in ipairs(opts.extra or {}) do MDM_pendingRegistrations[#MDM_pendingRegistrations + 1] = d end
  mdm:_registerDefaultEvents()
  mdm.rweIntegration.cropStressManager = nil
  mdm.isActive = true
  g_MarketDynamics = mdm
  mdm:onStartMission({})
  starts = {}
  return mdm
end

-- Play `days` game days. The calendar model gets one frame a day (it admits what the
-- clock shows); the default model gets frames of 5 game minutes (fine) or one a day
-- (coarse), each with the real dt of that span at `ts`, and the engine's DAY_CHANGED.
local function play(mdm, days, opts)
  opts = opts or {}
  local ts = opts.ts or 1
  local fine = opts.fine
  local frames = fine and 288 or 1
  local span = DAY / frames
  for _ = 1, days do
    local d = env.currentMonotonicDay + 1
    if mdm.economicModel == "calendar" then
      if fine then
        for f = 1, frames do
          setClock(d - 1, f * span)          -- day d - 1 plus f spans; the last frame is midnight of day d
          if f == frames then setClock(d, 0) end
          mdm:update(16)
        end
      else
        setClock(d, 6 * 3600000)
        mdm:update(16)
      end
    else
      for f = 1, frames do
        if f == frames then
          setClock(d, 0)
          g_messageCenter:publish(MessageType.DAY_CHANGED)
        else
          env.dayTime = f * span
        end
        mdm:update(span / ts)
      end
    end
  end
end

local function perYear(mdm, years, opts)
  local n0 = #starts
  play(mdm, years * 12 * (env.daysPerPeriod or 1), opts)
  return (#starts - n0) / years
end

local function between(x, lo, hi) return x >= lo and x <= hi end

-- Expected starts per game year at the table's rates: each kind is blocked for 12 months
-- after a start, so it starts about rate / (1 + rate) a year. About 0.72 in all.
local LO, HI = 0.5, 1.0

-- =====================================================================
-- A: calendar model
-- =====================================================================
for _, dpp in ipairs({ 1, 15, 28 }) do
  math.randomseed(1000 + dpp)
  local mdm = newSession({ calendar = true, dpp = dpp })
  local years = dpp == 1 and 100 or (dpp == 15 and 40 or 35)
  local r = perYear(mdm, years)
  T.ok(string.format("A%d calendar, %d days per month: events a game year %.2f is in %.2f..%.2f", dpp, dpp, r, LO, HI),
    between(r, LO, HI))
end

-- fine frames (5 game minutes each), few years: the real frame rate, where the old roll
-- grants one draw per 5 game minutes
math.randomseed(1099)
do
  local mdm = newSession({ calendar = true, dpp = 1 })
  local r = perYear(mdm, 3, { fine = true })
  T.ok(string.format("A0 calendar, 1 day per month, fine frames: events a game year %.2f is under 2", r), r < 2)
end

-- =====================================================================
-- B: default model
-- =====================================================================
-- fine frames (5 game minutes each, the real dt of that span at the time scale), few years
for _, ts in ipairs({ 1, 60 }) do
  math.randomseed(2000 + ts)
  local mdm = newSession({ dpp = 1 })
  local r = perYear(mdm, 3, { ts = ts, fine = true })
  T.ok(string.format("B default model, %dx, fine frames: events a game year %.2f is under 2", ts, r), r < 2)
end
-- one frame a day, many years, for the tight band
for _, c in ipairs({ { 1, 1 }, { 1, 60 }, { 1, 120 }, { 15, 60 }, { 28, 60 } }) do
  math.randomseed(2100 + c[1] + c[2])
  local mdm = newSession({ dpp = c[1] })
  local r = perYear(mdm, c[1] == 1 and 100 or 35, { ts = c[2] })
  T.ok(string.format("B default model, %dx, %d days a month: events a game year %.2f is in %.2f..%.2f", c[2], c[1], r, LO, HI),
    between(r, LO, HI))
end

-- =====================================================================
-- C: nothing starts on raw dt or on a repeated clock reading
-- =====================================================================
do
  math.randomseed(3000)
  local mdm = newSession({ dpp = 1 })
  for _ = 1, 20000 do mdm:update(300000) end    -- 70 real days of frames, the game clock does not move
  T.eq("C1 default model: raw dt alone starts no event", #starts, 0)
  local cal = newSession({ calendar = true, dpp = 1 })
  for _ = 1, 5000 do cal:update(300000) end
  T.eq("C2 calendar model: a repeated clock reading starts no event", #starts, 0)
  -- the same day again after a rewind of the clock: no second draw
  setClock(env.currentMonotonicDay + 3, 6 * 3600000)
  local before = #starts
  cal:update(16)
  setClock(env.currentMonotonicDay - 2, 6 * 3600000)
  cal:update(16)
  setClock(env.currentMonotonicDay + 2, 6 * 3600000)
  cal:update(16)
  T.ok("C3 calendar model: the day cursor keeps its high-water after a rewind", #starts - before <= 1)
end

-- =====================================================================
-- D: durations in game months
-- =====================================================================
for _, dpp in ipairs({ 1, 15, 28 }) do
  math.randomseed(4000 + dpp)
  local mdm = newSession({ calendar = true, dpp = dpp, settings = { eventFrequency = 5 } })
  play(mdm, 12 * dpp * 60)
  local bad, seen = 0, 0
  for _, s in ipairs(starts) do
    local d = MONTH_KINDS[s.id]
    local months = s.dur / (DAY * dpp)
    seen = seen + 1
    if not (months >= (d.minDurationMonths or math.huge) - 1e-9 and months <= (d.maxDurationMonths or 0) + 1e-9) then bad = bad + 1 end
  end
  T.ok(string.format("D%d %d days a month: %d starts, every duration inside its game-month range", dpp, dpp, seen), seen >= 20 and bad == 0)
end
do
  T.eq("D4 the drought lasts 6 to 14 game months", tostring(MONTH_KINDS.drought.minDurationMonths) .. "-" .. tostring(MONTH_KINDS.drought.maxDurationMonths), "6-14")
end

-- =====================================================================
-- E: an event stays on its price for its whole life
-- =====================================================================
for _, model in ipairs({ "calendar", "default" }) do
  for _, dpp in ipairs({ 1, 15 }) do
    math.randomseed(5000 + dpp)
    local mdm = newSession({ calendar = model == "calendar", dpp = dpp })
    play(mdm, 1)
    local ok = mdm.worldEvents:forceFireEvent("drought", 1.0)
    local function mods()
      local n = 0
      for _, m in ipairs(mdm.marketEngine.prices[2].modifiers) do if m.id == "drought_wheat" then n = n + 1 end end
      return n
    end
    local drought = mdm.worldEvents.active.drought
    local life = drought and (drought.endsAtMonotonicMs - MDMUtil.getMonotonicTime()) / (DAY * dpp) or 0
    T.ok(string.format("E %s %d: a forced drought starts and carries a price modifier", model, dpp), ok and mods() == 1)
    T.ok(string.format("E %s %d: its life is 6 to 14 game months (%.1f)", model, dpp, life), between(life, 6, 14))
    local mid = {}
    play(mdm, math.floor(5 * dpp))                          -- 5 game months in
    T.eq(string.format("E %s %d: still on the price after 5 game months", model, dpp), mods(), 1)
    play(mdm, math.floor(15 * dpp) - math.floor(5 * dpp))   -- 15 game months in
    T.eq(string.format("E %s %d: gone after 15 game months", model, dpp), mods(), 0)
    T.eq(string.format("E %s %d: not active any more", model, dpp), mdm.worldEvents.active.drought, nil)
  end
end

-- =====================================================================
-- F: cooldown in game months
-- =====================================================================
for _, dpp in ipairs({ 1, 7 }) do
  math.randomseed(6000 + dpp)
  local mdm = newSession({ calendar = true, dpp = dpp, settings = { eventFrequency = 1000 } })
  play(mdm, 12 * dpp * 8)
  local gaps, last, minGap = 0, nil, math.huge
  for _, s in ipairs(starts) do
    if s.id == "drought" then
      if last then minGap = math.min(minGap, (s.mono - last) / (DAY * dpp)); gaps = gaps + 1 end
      last = s.mono
    end
  end
  T.ok(string.format("F%d %d days a month: drought restarts (%d) never within 12 game months (min gap %.1f)", dpp, dpp, gaps, minGap),
    gaps >= 2 and minGap >= 12 - 1e-9)
end

-- =====================================================================
-- G: settings
-- =====================================================================
do
  math.randomseed(7000)
  local off = newSession({ calendar = true, dpp = 1, settings = { eventsEnabled = false } })
  T.eq("G1 events off: no start in 100 game years", perYear(off, 100), 0)
  math.randomseed(7001)
  local one = newSession({ calendar = true, dpp = 1, settings = { disabledEvents = { drought = true } } })
  play(one, 12 * 150)
  local n = 0
  for _, s in ipairs(starts) do if s.id == "drought" then n = n + 1 end end
  T.ok("G2 one event off: it never starts, the others do", n == 0 and #starts > 20)
  math.randomseed(7002)
  local a = perYear(newSession({ calendar = true, dpp = 1 }), 100)
  math.randomseed(7002)
  local b = perYear(newSession({ calendar = true, dpp = 1, settings = { eventFrequency = 2.0 } }), 100)
  T.ok(string.format("G3 frequency 2.0 gives clearly more events (%.2f against %.2f)", b, a), b > 1.35 * a and b < 2.3 * a)
  math.randomseed(7003)
  local c = perYear(newSession({ calendar = true, dpp = 1, settings = { eventFrequency = 0.15 } }), 300)
  T.ok(string.format("G4 frequency 0.15 gives far fewer events (%.2f)", c), c < 0.3 * a)
end

-- =====================================================================
-- H: a skip draws over the whole span, once
-- =====================================================================
do
  math.randomseed(8000)
  local mdm = newSession({ calendar = true, dpp = 1, settings = { eventFrequency = 1000 } })
  mdm:update(16)                       -- the first reading only anchors the cursor
  local d0 = env.currentMonotonicDay
  setClock(d0 + 100, 3600000)
  mdm:update(16)
  T.eq("H1 a skip of 100 game days starts one event, not a storm", #starts, 1)
  mdm:update(16)
  T.eq("H2 the same clock again draws nothing", #starts, 1)
  local hit, trials = 0, 250
  math.randomseed(8001)
  for _ = 1, trials do
    local s = newSession({ calendar = true, dpp = 3 })
    s:update(16)
    setClock(env.currentMonotonicDay + 36, 3600000)   -- one game year at 3 days a month
    s:update(16)
    if #starts > 0 then hit = hit + 1 end
  end
  local frac = hit / trials
  T.ok(string.format("H3 a skip of one game year (36 days at 3 a month) draws over the year: %.2f of trials start an event (0.43..0.68)", frac), between(frac, 0.43, 0.68))
end

-- =====================================================================
-- I: a days-per-month change mid-run
-- =====================================================================
do
  math.randomseed(9000)
  local mdm = newSession({ calendar = true, dpp = 1 })
  local crossed = 0
  local realStep = mdm.worldEvents.stepDays
  mdm.worldEvents.stepDays = function(self, n) crossed = crossed + n; return realStep(self, n) end
  local d0 = env.currentMonotonicDay
  -- 100 years: one year at 1 day a month, the next at 28, and so on
  local days = 0
  for y = 1, 100 do
    env.daysPerPeriod = (y % 2 == 1) and 1 or 28
    local n = 12 * env.daysPerPeriod
    play(mdm, n)
    days = days + n
  end
  T.eq("I1 every game day crossed is drawn once (the first only anchors), the month-length change adds or drops none", crossed, days - 1)
  T.eq("I2 the cursor is the monotonic day", mdm.eventDay, d0 + days - 1.0)
  local r = #starts / 100
  T.ok(string.format("I3 alternating 1 and 28 days a month: events a game year %.2f is in %.2f..%.2f", r, LO, HI), between(r, LO, HI))
end

-- =====================================================================
-- J: pure clients
-- =====================================================================
do
  math.randomseed(9100)
  local cal = newSession({ calendar = true, dpp = 1, client = true, settings = { eventFrequency = 1000 } })
  play(cal, 400)
  T.eq("J1 a pure client rolls no event (calendar session)", #starts, 0)
  local inc = newSession({ dpp = 1, client = true, settings = { eventFrequency = 1000 } })
  g_messageCenter:publish(MessageType.DAY_CHANGED)
  play(inc, 400)
  T.eq("J2 a pure client rolls no event (default session)", #starts, 0)
  g_server = nil
  pcall(function() inc.worldEvents:stepDays(5) end)
  T.eq("J3 stepDays on a client does nothing", next(inc.worldEvents.active), nil)
end

-- =====================================================================
-- K: third-party descriptors with the old fields
-- =====================================================================
for _, dpp in ipairs({ 1, 15 }) do
  math.randomseed(9200 + dpp)
  local legacy = {
    id = "third_party", nameKey = "x", name = "Third party",
    probability = 0.0005, minIntensity = 0.3, maxIntensity = 0.6,
    cooldownMs = 10 * 60 * 1000, minDurationMs = 5 * 60 * 1000, maxDurationMs = 15 * 60 * 1000,
    onFire = function() end, onExpire = function() end,
  }
  local mdm = newSession({ calendar = true, dpp = dpp, extra = { legacy }, settings = { disabledEvents = (function()
    local t = {}
    for id in pairs(MONTH_KINDS) do t[id] = true end
    return t
  end)() } })
  play(mdm, 1000 * dpp)
  local n, minDur, maxDur = 0, math.huge, 0
  for _, s in ipairs(starts) do
    if s.id == "third_party" then n = n + 1; minDur = math.min(minDur, s.dur); maxDur = math.max(maxDur, s.dur) end
  end
  -- 0.0005 a 5 game minute step is about 0.144 starts a game month, whatever the month length
  T.ok(string.format("K%d legacy event, %d days a month: %d starts in 1000 months (about 144)", dpp, dpp, n), between(n, 100, 190))
  T.ok(string.format("K%db legacy durations stay in game ms times days per month (%.0f..%.0f min)", dpp, minDur / 60000, maxDur / 60000),
    minDur >= 5 * 60000 * dpp - 1 and maxDur <= 15 * 60000 * dpp + 1)
end

-- =====================================================================
-- L: Time Guard is not needed
-- =====================================================================
do
  local function boom() error("the events must not read Time Guard") end
  g_timeGuard = { normalizePerDay = boom, getNormalizationFactor = boom }
  math.randomseed(1000 + 15)
  local mdm = newSession({ calendar = true, dpp = 15 })
  local r = perYear(mdm, 80)
  T.ok(string.format("L1 with a Time Guard that errors on any read: events a game year %.2f is in %.2f..%.2f", r, LO, HI), between(r, LO, HI))
  g_timeGuard = nil
end

-- =====================================================================
-- M: save and reload in the middle of an event
-- =====================================================================
for _, model in ipairs({ "calendar", "default" }) do
  math.randomseed(9300)
  local a = newSession({ calendar = model == "calendar", dpp = 15 })
  play(a, 3)
  a.worldEvents:forceFireEvent("drought", 0.5)
  play(a, 15 * 3)   -- 3 game months in
  MarketSerializer:save(a)
  local day = env.currentMonotonicDay
  local b2 = newSession({ calendar = model == "calendar", dpp = 15, keepStore = true, day = day })
  T.ok("M1 " .. model .. ": the event is still active after a reload", b2.worldEvents.active.drought ~= nil)
  T.eq("M2 " .. model .. ": it is on the price again", #b2.marketEngine.prices[2].modifiers, 1)
end
-- =====================================================================
-- N: a days-per-month change in the middle of an event (the engine applies it at a
-- season start and re-maps currentDay; currentMonotonicDay does not jump)
-- =====================================================================
for _, model in ipairs({ "calendar", "default" }) do
  for _, change in ipairs({ { 28, 1 }, { 1, 28 }, { 15, 3 } }) do
    math.randomseed(9400)
    local from, to = change[1], change[2]
    local mdm = newSession({ calendar = model == "calendar", dpp = from })
    play(mdm, 1)
    mdm.worldEvents:forceFireEvent("drought", 1.0)
    play(mdm, 2 * from)                                   -- 2 game months in
    local function monthsLeft(dpp)
      return (mdm.worldEvents.active.drought.endsAtMonotonicMs - MDMUtil.getMonotonicTime()) / (DAY * dpp)
    end
    local before = monthsLeft(from)
    local lastFiredBefore = (MDMUtil.getMonotonicTime() - mdm.worldEvents.registry.drought.lastFiredMonotonicMs) / (DAY * from)
    env.daysPerPeriod = to + 0.0
    env.currentDay = env.currentDay + 60.0 * (to > from and 1 or -1)   -- the engine re-maps currentDay
    play(mdm, 1)
    local after = monthsLeft(to) + 1 / to                 -- one game day passed
    local fired = (MDMUtil.getMonotonicTime() - mdm.worldEvents.registry.drought.lastFiredMonotonicMs) / (DAY * to)
    T.ok(string.format("N %s %d to %d: the remaining life stays %.2f game months (%.2f)", model, from, to, before, after),
      math.abs(after - (before - 1 / from)) < 0.2 + 1 / to)
    T.ok(string.format("N %s %d to %d: the time since the start stays %.2f game months (%.2f)", model, from, to, lastFiredBefore, fired),
      math.abs(fired - (lastFiredBefore + 1 / from)) < 0.2 + 1 / to)
    local act = mdm.worldEvents.active.drought
    T.ok(string.format("N %s %d to %d: the shown end (endsAt) follows the re-mapped day", model, from, to),
      math.abs((act.endsAt - MDMUtil.getGameTime()) - (act.endsAtMonotonicMs - MDMUtil.getMonotonicTime())) < 1)
    play(mdm, math.floor(15 * to))
    T.eq(string.format("N %s %d to %d: gone 15 game months later", model, from, to), mdm.worldEvents.active.drought, nil)
  end
end

-- K3: the old probability drawn once a day is capped at one start a game day
do
  math.randomseed(9500)
  local legacy = {
    id = "busy", nameKey = "x", name = "Busy", probability = 0.03, minIntensity = 0.3, maxIntensity = 0.6,
    minDurationMs = 5 * 60 * 1000, maxDurationMs = 6 * 60 * 1000, onFire = function() end, onExpire = function() end,
  }
  local mdm = newSession({ calendar = true, dpp = 15, extra = { legacy }, settings = { disabledEvents = (function()
    local t = {}
    for id in pairs(MONTH_KINDS) do t[id] = true end
    return t
  end)() } })
  play(mdm, 15 * 12)
  T.ok(string.format("K3 a 0.03 legacy event starts at most once a game day (%d starts in 180 days)", #starts), #starts <= 180 and #starts >= 40)
end

-- N0: the rescale happens in the frame of the change, before any expiry is judged (calendar model)
do
  math.randomseed(9600)
  local mdm = newSession({ calendar = true, dpp = 28 })
  play(mdm, 1)
  mdm.worldEvents:forceFireEvent("drought", 1.0)
  play(mdm, 28)                                          -- 1 game month in, same frame cadence
  local a = mdm.worldEvents.active.drought
  local before = (a.endsAtMonotonicMs - MDMUtil.getMonotonicTime()) / (DAY * 28)
  env.daysPerPeriod = 1.0
  mdm:update(16)                                         -- same clock reading, no day step
  local after = (a.endsAtMonotonicMs - MDMUtil.getMonotonicTime()) / DAY
  T.ok(string.format("N0 the first frame after the change already holds the rescaled life (%.2f -> %.2f months)", before, after),
    math.abs(after - before) < 0.05)
end
