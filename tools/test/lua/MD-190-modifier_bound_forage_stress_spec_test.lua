--!load: src/MarketEngine.lua, src/WorldEventSystem.lua, src/RWEIntegration.lua, src/BCIntegration.lua, src/MarketSerializer.lua, src/MarketDynamics.lua
-- Issue #190, decided 2026-12-15 (R-162).
--
-- Witnesses the real engine, crop stress bridge, serializer and coordinator:
--   A  the whole modifier product is held to 0.60 .. 1.80 in MarketEngine:_recalculate
--      before it multiplies base and volatility, for every writer of the stack; a bad
--      factor is skipped and logged once; the consumer term composes above the bound.
--   B  crop stress lifts forage only (six names), at 1.06 and 1.12.
--   C  the critical share counts player-owned fields that carry a crop, by area.
--   D  before autumn the lift follows the live stress; from the first autumn reading the
--      highest factor seen is held until the first spring reading.
--   E  the held factor survives a save and reload (own XML and the ledger twin).
-- No game is run here; the bar goes through the bridge's own update and the
-- coordinator's own save and load.

-- ── bench shim (as MD-15-session_latch_spec_test) ───────────
MDMLog = { info=function() end, warn=function() end, debug=function() end, error=function() end }
local LEGACY_NOW, MONO_NOW = 90000000, 90000000
MDMUtil = {
  getGameTime        = function() return LEGACY_NOW end,
  getMonotonicTime   = function() return MONO_NOW end,
  getMonotonicHour   = function(m) return math.floor((m or MONO_NOW) / 3600000) end,
  getMonotonicDay    = function(m) return math.floor((m or MONO_NOW) / 86400000) end,
  getMonthLengthScale = function() return 1 end,
  resolveEventName   = function(desc, _, id) return (desc and desc.name) or id or "?" end,
}
MessageType = { HOUR_CHANGED = 1, DAY_CHANGED = 2 }
g_timeGuard = nil
g_modManager = { getModByName = function() return nil end }
MDMEventConfig = { load = function() end, validateAndClean = function() end }
MDMStateLedgerBridge = { register = function() end, hasState = function() return false end, applyState = function() end }
MDMSettingsHubBridge = { register = function() end }
MDMNetworkSyncBridge = { stateActive = false, register = function() end }
UPIntegration = {
  reregisterActiveContracts = function() end, save = function() end, load = function() end,
  onWorldEventFired = function() end, onWorldEventExpired = function() end, init = function() end,
}
MDMContractSyncRequestEvent = { sendToServer = function() end }
FuturesMarket = { new = function()
  return { contracts = {}, nextId = 1, checkExpiry = function() end, checkTimeScaleDrift = function() end }
end }
local published = 0
MDMMarketSyncEvent = { sendToClients = function() published = published + 1 end }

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
local SAVE_PATH = "sg/FS25_MarketDynamics.xml"

local function group(name, fn)
  local ok, err = pcall(fn)
  if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end

--- A server coordinator past its load phase with two tracked fill types.
local function newCoordinator()
  g_currentMission = {
    time = 5000,
    environment = { currentDay = 2, dayTime = 3600000, daysPerPeriod = 1, currentMonotonicDay = 2 },
    missionInfo = { savegameDirectory = "sg", savegameIndex = 1 },
  }
  local mdm = MarketDynamics.new("dir/", "FS25_MarketDynamics")
  local e = mdm.marketEngine
  e.prices[2] = { base = 100, current = 100, volatilityFactor = 1.1, modifiers = {}, history = { { price = 90, time = 1000 }, { price = 95, time = 2000 } } }
  e.prices[7] = { base = 50, current = 50, volatilityFactor = 1.0, modifiers = { { id = "bc_spike", fillTypeIndex = 7, factor = 0.92 } }, history = {} }
  mdm.isActive = true
  mdm._loadPhase = false
  mdm.economicModel = "incumbent"
  g_MarketDynamics = mdm
  return mdm
end

local function modifierIds(entry)
  local ids = {}
  for _, m in ipairs(entry.modifiers) do ids[#ids + 1] = m.id end
  return table.concat(ids, ",")
end


local warns = {}
MDMLog.warn = function(m) warns[#warns + 1] = m end
local FT = { WHEAT = 1, SILAGE = 2, GRASS_WINDROW = 3, DRYGRASS_WINDROW = 4, STRAW = 5, FORAGE = 6, CHAFF = 7, MILK = 8, DIESEL = 9 }
g_fillTypeManager = { getFillTypeIndexByName = function(_, n) return FT[n] end }
Season = { SPRING = 0, SUMMER = 1, AUTUMN = 2, WINTER = 3 }

local function group(name, fn)
  local ok, err = pcall(fn)
  if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end

local function entry(base) return { base = base, current = base, volatilityFactor = 1.0, modifiers = {}, history = {} } end

local function newCoordinator()
  g_currentMission = {
    time = 5000,
    environment = { currentDay = 2, dayTime = 3600000, daysPerPeriod = 1, currentMonotonicDay = 2, currentSeason = Season.SPRING },
    missionInfo = { savegameDirectory = "sg", savegameIndex = 1 },
  }
  local mdm = MarketDynamics.new("dir/", "FS25_MarketDynamics")
  for _, i in pairs(FT) do mdm.marketEngine.prices[i] = entry(100) end
  mdm.isActive = true
  mdm._loadPhase = false
  mdm.economicModel = "incumbent"
  g_MarketDynamics = mdm
  return mdm
end

local function ids(e)
  local t = {}
  for _, m in ipairs(e.modifiers) do t[#t + 1] = m.id end
  return table.concat(t, ",")
end

-- Seasonal Crop Stress as the bridge reads it: fieldById (by farmland id), the owner
-- test, and the stress modifier's fieldStress and lastFruitTypeIndex.
local function scs(rows)
  local m = { fieldById = {}, stressModifier = { fieldStress = {}, lastFruitTypeIndex = {} }, owned = {} }
  for id, r in pairs(rows) do
    m.fieldById[id] = { areaHa = r.area, farmland = { id = id } }
    m.stressModifier.fieldStress[id] = r.stress
    m.stressModifier.lastFruitTypeIndex[id] = r.crop and 5 or nil
    m.owned[id] = r.owned ~= false
  end
  m.isFarmlandPlayerOwned = function(id) return m.owned[id] == true end
  return m
end

local FORAGE = { "SILAGE", "GRASS_WINDROW", "DRYGRASS_WINDROW", "STRAW", "FORAGE", "CHAFF" }
local function stressIds(mdm)
  local out = {}
  for name, idx in pairs(FT) do
    local pe = mdm.marketEngine.prices[idx]
    if pe and ids(pe):find("cs_stress_pressure", 1, true) then out[#out + 1] = name end
  end
  table.sort(out)
  return table.concat(out, ",")
end
local FORAGE_SORTED = (function() local t = {}; for _, n in ipairs(FORAGE) do t[#t + 1] = n end; table.sort(t); return table.concat(t, ",") end)()

-- ══════════════════════════════════════════════════════════
-- A. THE BOUND
-- ══════════════════════════════════════════════════════════
group("A", function()
  g_server = {}
  local mdm = newCoordinator()
  local e = mdm.marketEngine
  local p = e.prices[FT.WHEAT]
  p.volatilityFactor = 1.1
  e:addModifier({ id = "drought", fillTypeIndex = 1, factor = 1.35 })
  e:addModifier({ id = "geo", fillTypeIndex = 1, factor = 1.45 })
  T.near("A1 two events inside the band compose as before (1.35 x 1.45 = 1.9575 is above it: bound)", p.current, 100 * 1.1 * 1.8, 1e-9)
  e:removeModifierById(1, "geo")
  T.near("A2 [reached] one event alone is not cut", p.current, 100 * 1.1 * 1.35, 1e-9)
  e:addModifier({ id = "pest", fillTypeIndex = 1, factor = 1.60 })
  T.near("A3 the largest single factor (1.60) with another stacks to the bound, flat", p.current, 100 * 1.1 * 1.8, 1e-9)
  e:addModifier({ id = "trade", fillTypeIndex = 1, factor = 1.25 })
  T.near("A4 a further event while at the bound leaves the price flat", p.current, 100 * 1.1 * 1.8, 1e-9)
  e:removeModifierById(1, "pest"); e:removeModifierById(1, "trade")
  T.near("A5 events ending bring the price back inside the band without a jump past it", p.current, 100 * 1.1 * 1.35, 1e-9)
  e:removeModifierById(1, "drought")

  e:addModifier({ id = "panic", fillTypeIndex = 1, factor = 0.65 })
  T.near("A6 the smallest single factor (0.65) is not cut", p.current, 100 * 1.1 * 0.65, 1e-9)
  e:addModifier({ id = "bumper", fillTypeIndex = 1, factor = 0.75 })
  T.near("A7 a stack below 0.60 is held at the floor", p.current, 100 * 1.1 * 0.60, 1e-9)
  e:removeModifierById(1, "panic"); e:removeModifierById(1, "bumper")

  -- every writer: crop stress, the Better Contracts spike, a player's crop list
  -- (an event factor on a listed crop) and another mod's event all land on one stack.
  e:addModifier({ id = "cs_stress_pressure", fillTypeIndex = 1, factor = 1.12 })
  e:addModifier({ id = "bc_spike", fillTypeIndex = 1, factor = 0.92 })
  e:addModifier({ id = "ev_player_list", fillTypeIndex = 1, factor = 1.40 })
  e:addModifier({ id = "other_mod_event", fillTypeIndex = 1, factor = 1.50 })
  T.near("A8 crop stress, BC spike, a crop-list event and another mod's event are bounded together", p.current, 100 * 1.1 * 1.8, 1e-9)
  T.eq("A9 [reached] the list still shows every modifier (only the price is bounded)", #p.modifiers, 4)
  for _, id in ipairs({ "cs_stress_pressure", "bc_spike", "ev_player_list", "other_mod_event" }) do e:removeModifierById(1, id) end

  -- consumer term composes above the bound (left out for now, as decided)
  e:addModifier({ id = "a", fillTypeIndex = 1, factor = 1.5 })
  e:addModifier({ id = "b", fillTypeIndex = 1, factor = 1.5 })
  mdm:registerPriceModifier("RandomWorldEvents", function() return 1.5 end)
  e:composeAll()
  T.near("A10 the consumer term is not inside the bound: 1.8 x 1.5", p.current, 100 * 1.1 * 1.8 * 1.5, 1e-9)
  e:removeModifierById(1, "a"); e:removeModifierById(1, "b")
  g_MarketDynamics.priceModifiers = {}

  -- volatility factor is outside the bound
  p.volatilityFactor = 2.0
  e:addModifier({ id = "a", fillTypeIndex = 1, factor = 1.5 })
  e:addModifier({ id = "b", fillTypeIndex = 1, factor = 1.5 })
  T.near("A11 the bound multiplies volatility, it does not include it (2.0 x 1.8)", p.current, 100 * 2.0 * 1.8, 1e-9)
  e:removeModifierById(1, "a"); e:removeModifierById(1, "b")
  p.volatilityFactor = 1.0

  -- a factor that is not a finite number above zero
  warns = {}
  e:addModifier({ id = "zero", fillTypeIndex = 1, factor = 0 })
  T.near("A12 a factor of 0 is skipped, not clamped to the floor", p.current, 100, 1e-9)
  e:addModifier({ id = "nan", fillTypeIndex = 1, factor = 0 / 0 })
  e:addModifier({ id = "inf", fillTypeIndex = 1, factor = math.huge })
  e:addModifier({ id = "neg", fillTypeIndex = 1, factor = -2 })
  e:addModifier({ id = "str", fillTypeIndex = 1, factor = "1.5" })
  e:addModifier({ id = "nilf", fillTypeIndex = 1 })
  T.near("A13 NaN, inf, negative, string and nil factors are skipped too", p.current, 100, 1e-9)
  e:addModifier({ id = "good", fillTypeIndex = 1, factor = 1.2 })
  T.near("A14 [reached] a good factor beside the bad ones still counts", p.current, 120, 1e-9)
  local n = #warns
  e:_recalculate(1); e:_recalculate(1)
  T.eq("A15 each bad factor is logged once, not on every recompute", #warns, n)
  T.eq("A16 six bad modifiers gave six log lines", n, 6)
end)

-- ══════════════════════════════════════════════════════════
-- B. FORAGE ONLY
-- ══════════════════════════════════════════════════════════
group("B", function()
  g_server = {}
  local mdm = newCoordinator()
  mdm.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = true }, [2] = { area = 4, stress = 0.9, crop = true } })
  mdm.rweIntegration:onIncumbentDay()
  T.eq("B1 severe stress puts 1.12 on exactly the six forage names", stressIds(mdm), FORAGE_SORTED)
  T.eq("B2 [reached] the factor is 1.12", mdm.rweIntegration.lastCsModifierFactor, 1.12)
  T.near("B3 a forage price moves by 12 percent", mdm.marketEngine.prices[FT.SILAGE].current, 112, 1e-9)
  T.near("B4 wheat, milk and diesel do not move", mdm.marketEngine.prices[FT.WHEAT].current + mdm.marketEngine.prices[FT.MILK].current + mdm.marketEngine.prices[FT.DIESEL].current, 300, 1e-9)

  mdm.rweIntegration.cropStressManager.stressModifier.fieldStress[2] = 0.1
  mdm.rweIntegration:onIncumbentDay()
  T.eq("B5 4 of 8 ha critical (50 percent) is the mild band", mdm.rweIntegration.lastCsModifierFactor, 1.06)
  T.near("B6 forage moves by 6 percent", mdm.marketEngine.prices[FT.STRAW].current, 106, 1e-9)

  -- a name with no base price is skipped; a fill type that appears later is found
  local mdm2 = newCoordinator()
  mdm2.marketEngine.prices[FT.CHAFF] = nil
  mdm2.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = true } })
  mdm2.rweIntegration:onIncumbentDay()
  T.eq("B7 CHAFF has no price: skipped, the other five carry the lift", stressIds(mdm2), "DRYGRASS_WINDROW,FORAGE,GRASS_WINDROW,SILAGE,STRAW")
  mdm2.marketEngine.prices[FT.CHAFF] = entry(100)
  mdm2.rweIntegration:onIncumbentDay()
  T.eq("B8 CHAFF appears later: the next check finds it without a factor change", stressIds(mdm2), FORAGE_SORTED)
  mdm2.rweIntegration:cleanup()
  T.eq("B9 cleanup lifts every forage modifier", stressIds(mdm2), "")

  -- a fill type the manager does not know at the first check, registered later
  local mdm3 = newCoordinator()
  local savedIdx = FT.STRAW
  FT.STRAW = nil
  mdm3.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = true } })
  mdm3.rweIntegration:onIncumbentDay()
  T.ok("B10 STRAW unknown at the first check: not lifted", not ids(mdm3.marketEngine.prices[savedIdx]):find("cs_stress", 1, true))
  FT.STRAW = savedIdx
  mdm3.rweIntegration:onIncumbentDay()
  T.ok("B11 STRAW registered later: the next check lifts it", ids(mdm3.marketEngine.prices[FT.STRAW]):find("cs_stress", 1, true) ~= nil)
end)

-- ══════════════════════════════════════════════════════════
-- C. THE SHARE: OWNED, CROPPED, BY AREA
-- ══════════════════════════════════════════════════════════
group("C", function()
  g_server = {}
  -- one big critical field and three small healthy ones: by area 10 of 13 = 77 percent
  local rows = {
    [1] = { area = 10, stress = 0.9, crop = true },
    [2] = { area = 1, stress = 0.0, crop = true },
    [3] = { area = 1, stress = 0.0, crop = true },
    [4] = { area = 1, stress = 0.0, crop = true },
  }
  local mdm = newCoordinator()
  mdm.rweIntegration.cropStressManager = scs(rows)
  mdm.rweIntegration:onIncumbentDay()
  T.eq("C1 one critical field of 10 ha among three of 1 ha: strong by area (1 of 4 by count would be mild)", mdm.rweIntegration.lastCsModifierFactor, 1.12)

  local small = {
    [1] = { area = 1, stress = 0.9, crop = true },
    [2] = { area = 10, stress = 0.0, crop = true },
  }
  local mdm1 = newCoordinator()
  mdm1.rweIntegration.cropStressManager = scs(small)
  mdm1.rweIntegration:onIncumbentDay()
  T.eq("C2 a small critical field next to a large healthy one: 1 of 11 ha, no lift (1 of 2 by count)", mdm1.rweIntegration.lastCsModifierFactor, nil)

  -- the reload twin: Seasonal Crop Stress writes and restores a 0 row for every field,
  -- NPC fields included. They carry no crop of the player's and are not owned.
  local before = { [1] = { area = 4, stress = 0.9, crop = true }, [2] = { area = 4, stress = 0.0, crop = true } }
  local after = { [1] = before[1], [2] = before[2] }
  for id = 3, 40 do after[id] = { area = 5, stress = 0.0, crop = true, owned = false } end
  for id = 41, 60 do after[id] = { area = 5, stress = 0.0, crop = false, owned = true } end  -- bare owned land
  local mdmA, mdmB = newCoordinator(), newCoordinator()
  mdmA.rweIntegration.cropStressManager = scs(before)
  mdmB.rweIntegration.cropStressManager = scs(after)
  mdmA.rweIntegration:onIncumbentDay(); mdmB.rweIntegration:onIncumbentDay()
  T.eq("C3 [reached] 4 of 8 ha critical gives the mild band before the reload", mdmA.rweIntegration.lastCsModifierFactor, 1.06)
  T.eq("C4 the same stress after a reload (NPC rows and bare land added) gives the same factor", mdmB.rweIntegration.lastCsModifierFactor, 1.06)

  -- the critical threshold is 0.70 and inclusive
  local mdmT = newCoordinator()
  mdmT.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.69, crop = true } })
  mdmT.rweIntegration:onIncumbentDay()
  T.eq("C9 stress 0.69 is not critical", mdmT.rweIntegration.lastCsModifierFactor, nil)
  mdmT.rweIntegration.cropStressManager.stressModifier.fieldStress[1] = 0.70
  mdmT.rweIntegration:onIncumbentDay()
  T.eq("C10 stress 0.70 is critical", mdmT.rweIntegration.lastCsModifierFactor, 1.12)

  -- an unowned critical field does not count at all
  local mdmC = newCoordinator()
  mdmC.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = true, owned = false }, [2] = { area = 4, stress = 0.0, crop = true } })
  mdmC.rweIntegration:onIncumbentDay()
  T.eq("C5 a critical NPC field is not counted", mdmC.rweIntegration.lastCsModifierFactor, nil)

  -- no owned cropped land, a missing area, nothing readable: no factor, no error
  local mdmD = newCoordinator()
  mdmD.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = false } })
  local ok = pcall(mdmD.rweIntegration.onIncumbentDay, mdmD.rweIntegration)
  T.ok("C6 only bare land: no division by zero", ok and mdmD.rweIntegration.lastCsModifierFactor == nil)
  local noArea = scs({ [1] = { area = 4, stress = 0.9, crop = true } })
  noArea.fieldById[1].areaHa = nil
  mdmD.rweIntegration.cropStressManager = noArea
  ok = pcall(mdmD.rweIntegration.onIncumbentDay, mdmD.rweIntegration)
  T.ok("C7 a field with no area is skipped without error", ok and mdmD.rweIntegration.lastCsModifierFactor == nil)
  mdmD.rweIntegration.cropStressManager = { stressModifier = { fieldStress = {} } }
  ok = pcall(mdmD.rweIntegration.onIncumbentDay, mdmD.rweIntegration)
  T.ok("C8 no field map: no error", ok)
end)

-- ══════════════════════════════════════════════════════════
-- D. THE HOLD
-- ══════════════════════════════════════════════════════════
group("D", function()
  g_server = {}
  local mdm = newCoordinator()
  local env = g_currentMission.environment
  local r = mdm.rweIntegration
  local cs = scs({ [1] = { area = 4, stress = 0.9, crop = true } })
  r.cropStressManager = cs

  local function harvest() cs.stressModifier.fieldStress[1] = 0; cs.stressModifier.lastFruitTypeIndex[1] = nil end
  local function sow(stress) cs.stressModifier.fieldStress[1] = stress; cs.stressModifier.lastFruitTypeIndex[1] = 5 end

  -- before autumn the lift follows the live stress: stress that ends in summer ends the lift
  env.currentSeason = Season.SUMMER
  r:onIncumbentDay()
  T.eq("D1 [reached] summer, severe stress: 1.12", r.lastCsModifierFactor, 1.12)
  harvest()
  r:onIncumbentDay()
  T.eq("D2 stress ends in summer: the lift ends in summer", r.lastCsModifierFactor, nil)
  T.eq("D2b and no forage modifier is left", stressIds(mdm), "")
  T.eq("D2c nothing is held in summer", r.heldFactor, nil)

  -- a milder reading in summer is followed down, not held
  sow(0.9); cs.fieldById[2] = { areaHa = 4, farmland = { id = 2 } }
  cs.stressModifier.fieldStress[2] = 0.9; cs.stressModifier.lastFruitTypeIndex[2] = 5; cs.owned[2] = true
  r:onIncumbentDay()
  T.eq("D2d [reached] summer, both fields critical: 1.12", r.lastCsModifierFactor, 1.12)
  cs.stressModifier.fieldStress[2] = 0
  r:onIncumbentDay()
  T.eq("D2e summer: less stress lowers the lift (no hold yet)", r.lastCsModifierFactor, 1.06)
  cs.fieldById[2] = nil; cs.stressModifier.fieldStress[2] = nil; cs.stressModifier.lastFruitTypeIndex[2] = nil; cs.owned[2] = nil

  -- the hold starts at the first reading in autumn
  sow(0.9)
  r:onIncumbentDay()
  harvest()
  env.currentSeason = Season.AUTUMN; r:onIncumbentDay()
  T.eq("D3 [reached] the first autumn reading with the stress gone: nothing to hold", r.lastCsModifierFactor, nil)
  sow(0.9)
  r:onIncumbentDay()
  T.eq("D3b autumn stress lifts and starts the hold", r.heldFactor, 1.12)
  harvest()
  r:onIncumbentDay()
  T.eq("D3c autumn: the harvest does not end the lift", r.lastCsModifierFactor, 1.12)
  env.currentSeason = Season.WINTER; r:onIncumbentDay()
  T.eq("D4 winter: still held", r.lastCsModifierFactor, 1.12)
  T.near("D5 a forage price carries it through winter", mdm.marketEngine.prices[FT.SILAGE].current, 112, 1e-9)
  env.currentSeason = Season.SPRING; r:onIncumbentDay()
  T.eq("D6 spring ends the hold", r.lastCsModifierFactor, nil)
  T.eq("D7 and no forage modifier is left", stressIds(mdm), "")
  T.eq("D7b and nothing is held", r.heldFactor, nil)

  -- stress that starts and ends inside spring has nothing to hold through
  sow(0.9)
  r:onIncumbentDay()
  T.eq("D8 [reached] spring stress lifts", r.lastCsModifierFactor, 1.12)
  harvest()
  r:onIncumbentDay()
  T.eq("D9 spring: the lift ends with the stress, as today", r.lastCsModifierFactor, nil)

  -- a milder reading does not lower a held factor; a higher one raises it (autumn on)
  env.currentSeason = Season.AUTUMN
  sow(0.9)
  cs.fieldById[2] = { areaHa = 4, farmland = { id = 2 } }
  cs.stressModifier.fieldStress[2] = 0; cs.stressModifier.lastFruitTypeIndex[2] = 5; cs.owned[2] = true
  r:onIncumbentDay()
  T.eq("D10 [reached] 4 of 8 ha: mild 1.06 in autumn", r.lastCsModifierFactor, 1.06)
  cs.stressModifier.fieldStress[2] = 0.9
  r:onIncumbentDay()
  T.eq("D11 more stress raises the held factor", r.lastCsModifierFactor, 1.12)
  cs.stressModifier.fieldStress[2] = 0
  r:onIncumbentDay()
  T.eq("D12 less stress does not lower it before spring", r.lastCsModifierFactor, 1.12)
  -- a summer reading after the hold (a year skipped, a season jump) drops it
  env.currentSeason = Season.SUMMER
  harvest(); cs.stressModifier.fieldStress[2] = 0
  r:onIncumbentDay()
  T.eq("D12b summer is not a hold season: the held lift ends", r.lastCsModifierFactor, nil)

  -- unreadable Seasonal Crop Stress tables: no live reading, but the hold rules still run
  local mdm3 = newCoordinator()
  g_currentMission.environment.currentSeason = Season.WINTER
  mdm3.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = true } })
  mdm3.rweIntegration:onIncumbentDay()
  mdm3.rweIntegration.cropStressManager.fieldById = nil
  mdm3.rweIntegration:onIncumbentDay()
  T.eq("D14 [reached] winter, field map unreadable: the held lift stays", mdm3.rweIntegration.lastCsModifierFactor, 1.12)
  g_currentMission.environment.currentSeason = Season.SPRING
  mdm3.rweIntegration:onIncumbentDay()
  T.eq("D15 spring, field map unreadable: the hold still ends", mdm3.rweIntegration.lastCsModifierFactor, nil)

  -- unknown season reads as spring: no hold
  local mdm2 = newCoordinator()
  g_currentMission.environment.currentSeason = nil
  mdm2.rweIntegration.cropStressManager = scs({ [1] = { area = 4, stress = 0.9, crop = true } })
  mdm2.rweIntegration:onIncumbentDay()
  mdm2.rweIntegration.cropStressManager.stressModifier.fieldStress[1] = 0
  mdm2.rweIntegration:onIncumbentDay()
  T.eq("D13 no season readable: no hold", mdm2.rweIntegration.lastCsModifierFactor, nil)
end)

-- ══════════════════════════════════════════════════════════
-- E. SAVE AND RELOAD
-- ══════════════════════════════════════════════════════════
group("E", function()
  g_server = {}
  local mdm = newCoordinator()
  g_currentMission.environment.currentSeason = Season.WINTER
  mdm.rweIntegration.heldFactor = 1.06
  MarketSerializer:save(mdm)
  local x = xmlStore[SAVE_PATH]
  T.eq("E1 the held factor is written", x and x["marketDynamics.cropStress#heldFactor"], "1.06")

  local back = newCoordinator()
  back.rweIntegration.cropStressManager = scs({})
  g_currentMission.environment.currentSeason = Season.WINTER
  MarketSerializer:load(back)
  T.eq("E2 a reload in winter restores the held factor", back.rweIntegration.heldFactor, 1.06)
  T.eq("E3 and the forage modifier is back at once", stressIds(back), FORAGE_SORTED)
  back.rweIntegration.cropStressManager = scs({})
  back.rweIntegration:onIncumbentDay()
  T.eq("E4 the next day check, with nothing cropped yet, keeps it (winter)", back.rweIntegration.lastCsModifierFactor, 1.06)
  g_currentMission.environment.currentSeason = Season.SPRING
  back.rweIntegration:onIncumbentDay()
  T.eq("E5 spring ends it after the reload too", back.rweIntegration.lastCsModifierFactor, nil)

  -- no held factor: nothing is written and nothing is restored (old saves)
  local none = newCoordinator()
  MarketSerializer:save(none)
  T.eq("E6 nothing held: no element written", xmlStore[SAVE_PATH]["marketDynamics.cropStress#heldFactor"], nil)
  local old = newCoordinator()
  MarketSerializer:load(old)
  T.eq("E7 an old save restores nothing", old.rweIntegration.heldFactor, nil)

  -- junk in the file is refused
  for _, junk in ipairs({ "abc", "0", "-3", "nan", "inf", "1" }) do
    xmlStore[SAVE_PATH]["marketDynamics.cropStress#heldFactor"] = junk
    local j = newCoordinator()
    j.rweIntegration.cropStressManager = scs({})
    g_currentMission.environment.currentSeason = Season.WINTER
    MarketSerializer:load(j)
    T.eq("E8 junk '" .. junk .. "' restores nothing", j.rweIntegration.heldFactor, nil)
  end

  -- the ledger twin
  local t = MarketSerializer:toTable(mdm)
  T.eq("E9 the ledger twin carries it", t.cropStressHeld, "1.06")
  local viaLedger = newCoordinator()
  viaLedger.rweIntegration.cropStressManager = scs({})
  g_currentMission.environment.currentSeason = Season.WINTER
  MarketSerializer:applyTable(viaLedger, t)
  T.eq("E10 applyTable restores it", viaLedger.rweIntegration.heldFactor, 1.06)
  local t2 = MarketSerializer:toTable(none)
  T.eq("E11 nothing held: the twin carries nothing", t2.cropStressHeld, nil)

  -- the saved value is only kept where it can be kept and ended
  xmlStore[SAVE_PATH]["marketDynamics.cropStress#heldFactor"] = "1.06"
  local noScs = newCoordinator()
  g_currentMission.environment.currentSeason = Season.WINTER
  MarketSerializer:load(noScs)
  T.eq("E12 Seasonal Crop Stress absent: the saved lift is dropped, not kept for good", noScs.rweIntegration.heldFactor, nil)
  T.eq("E13 and no forage modifier is applied", stressIds(noScs), "")
  local springLoad = newCoordinator()
  springLoad.rweIntegration.cropStressManager = scs({})
  g_currentMission.environment.currentSeason = Season.SPRING
  MarketSerializer:load(springLoad)
  T.eq("E14 loaded in spring: the hold is over, nothing restored", springLoad.rweIntegration.heldFactor, nil)
  local summerLoad = newCoordinator()
  summerLoad.rweIntegration.cropStressManager = scs({})
  g_currentMission.environment.currentSeason = Season.SUMMER
  MarketSerializer:load(summerLoad)
  T.eq("E16 loaded in summer: the hold has not started, nothing restored", summerLoad.rweIntegration.heldFactor, nil)
  local autumnLoad = newCoordinator()
  autumnLoad.rweIntegration.cropStressManager = scs({})
  g_currentMission.environment.currentSeason = Season.AUTUMN
  MarketSerializer:load(autumnLoad)
  T.eq("E17 loaded in autumn: the hold is restored", autumnLoad.rweIntegration.heldFactor, 1.06)
  local cli = newCoordinator()
  cli.rweIntegration.cropStressManager = scs({})
  g_currentMission.environment.currentSeason = Season.WINTER
  g_server = nil
  MarketSerializer:load(cli)
  g_server = {}
  T.eq("E15 a pure client restores nothing (it keeps the quote it is sent)", cli.rweIntegration.heldFactor, nil)
end)
