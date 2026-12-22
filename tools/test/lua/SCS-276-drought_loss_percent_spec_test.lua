--!load: src/MarketEngine.lua, src/WorldEventSystem.lua, src/RWEIntegration.lua, src/BCIntegration.lua, src/MarketSerializer.lua, src/MarketDynamics.lua
-- Seasonal Crop Stress #276, decision 6: a field is critical when the yield LOSS, read as
-- 1 - getYieldKeepFactor(fieldId), is 0.21 or more (0.70 x the factory Max Yield Loss
-- 0.30), not when fieldStress is 0.70 or more. fieldStress is a share of the player's cap,
-- so it moves with that setting.
--
-- Witnesses the real coordinator, bridge (detect, onIncumbentDay, update) and engine.
-- Seasonal Crop Stress is a model of its published getter:
--   keep = max(1 - cap, (1 - stress x cap) x (1 - heat x 0.30) x (1 - frost x 0.30)),
--   nil while that mod is switched off. No game is run here.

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

-- rows: [farmlandId] = { area, stress, heat, frost, crop, owned }. opt: cap, off, old.
local function scs(rows, opt)
  opt = opt or {}
  local m = { fieldById = {}, stressModifier = { fieldStress = {}, lastFruitTypeIndex = {} }, owned = {},
    cap = opt.cap or 0.30, off = opt.off == true, rows = rows, asked = {} }
  for id, r in pairs(rows) do
    m.fieldById[id] = { areaHa = r.area or 4, farmland = { id = id } }
    m.stressModifier.fieldStress[id] = r.stress or 0
    m.stressModifier.lastFruitTypeIndex[id] = r.crop ~= false and 5 or nil
    m.owned[id] = r.owned ~= false
  end
  m.isFarmlandPlayerOwned = function(id) return m.owned[id] == true end
  if not opt.old then
    function m:getYieldKeepFactor(fieldId)
      self.asked[fieldId] = true
      if self.off then return nil end
      local r = self.rows[fieldId]
      local keep = (1 - self.stressModifier.fieldStress[fieldId] * self.cap)
        * (1 - (r.heat or 0) * 0.30) * (1 - (r.frost or 0) * 0.30)
      return math.max(1 - self.cap, keep)
    end
  end
  return m
end

-- the factor after one day check, through the bridge's own detection
local function factorOf(rows, opt, season)
  local mdm = newCoordinator()
  g_currentMission.environment.currentSeason = season or Season.SUMMER
  g_currentMission.cropStressManager = scs(rows, opt)
  mdm.rweIntegration:detect()
  mdm.rweIntegration:onIncumbentDay()
  return mdm.rweIntegration.lastCsModifierFactor, mdm
end
local function one(stress, opt, extra)
  local row = { stress = stress }
  for k, v in pairs(extra or {}) do row[k] = v end
  return (factorOf({ [1] = row }, opt))
end

group("A the line is a loss of 0.21", function()
  g_server = {}
  T.eq("A1 cap 30%: stress 0.70 (loss 0.21) is critical, as before", one(0.70), 1.12)
  T.eq("A2 cap 30%: stress 0.69 (loss 0.207) is not", one(0.69), nil)
  T.eq("A3 cap 75%: stress 0.30 (loss 0.225) is critical", one(0.30, { cap = 0.75 }), 1.12)
  T.eq("A4 cap 75%: stress 0.27 (loss 0.2025) is not", one(0.27, { cap = 0.75 }), nil)
  T.eq("A5 cap 75%: stress 0.70 (loss 0.525) is critical", one(0.70, { cap = 0.75 }), 1.12)
  T.eq("A6 cap 50%: stress 0.42 (loss 0.21) is critical", one(0.42, { cap = 0.50 }), 1.12)
  T.eq("A7 cap 50%: stress 0.41 (loss 0.205) is not", one(0.41, { cap = 0.50 }), nil)
end)

group("B heat and frost are part of the loss", function()
  g_server = {}
  T.eq("B1 heat alone, loss 0.24, is critical", one(0, nil, { heat = 0.8 }), 1.12)
  T.eq("B2 frost alone, loss 0.24, is critical", one(0, nil, { frost = 0.8 }), 1.12)
  T.eq("B3 drought 0.5 with heat 0.3 (loss 0.2265) is critical", one(0.5, nil, { heat = 0.3 }), 1.12)
  T.eq("B4 drought 0.5 alone (loss 0.15) is not", one(0.5), nil)
end)

group("C which fields count is unchanged", function()
  g_server = {}
  T.eq("C1 land with no owner is not counted",
    (factorOf({ [1] = { stress = 1, owned = false }, [2] = { stress = 0 } })), nil)
  T.eq("C2 bare land is not counted",
    (factorOf({ [1] = { stress = 1, crop = false }, [2] = { stress = 0 } })), nil)
  T.eq("C3 by area: 3 of 10 ha at loss 0.225 is the mild band",
    (factorOf({ [1] = { stress = 0.3, area = 3 }, [2] = { stress = 0, area = 7 } }, { cap = 0.75 })), 1.06)
  T.eq("C4 by area: 6 of 10 ha is the strong band",
    (factorOf({ [1] = { stress = 0.3, area = 6 }, [2] = { stress = 0, area = 4 } }, { cap = 0.75 })), 1.12)
  local f, mdm = factorOf({ [1] = { stress = 0.3 } }, { cap = 0.75 })
  T.eq("C5 [reached] forage is lifted", stressIds(mdm), FORAGE_SORTED)
  T.ok("C6 the getter was asked for the field", g_currentMission.cropStressManager.asked[1] == true)
end)

group("D switched off", function()
  g_server = {}
  T.eq("D1 switched off: the stored stress 0.9 does not count", one(0.9, { off = true }), nil)
  local f, mdm = factorOf({ [1] = { stress = 0.9 } }, nil, Season.AUTUMN)
  T.eq("D2 [reached] autumn, severe: 1.12", f, 1.12)
  g_currentMission.cropStressManager.off = true
  mdm.rweIntegration:onIncumbentDay()
  T.eq("D3 switched off in autumn: the held lift stays until spring", mdm.rweIntegration.lastCsModifierFactor, 1.12)
  g_currentMission.environment.currentSeason = Season.SPRING
  mdm.rweIntegration:onIncumbentDay()
  T.eq("D4 spring ends it", mdm.rweIntegration.lastCsModifierFactor, nil)
end)

group("E a build with no getYieldKeepFactor", function()
  g_server = {}
  T.eq("E1 stress 0.70 is critical", one(0.70, { old = true }), 1.12)
  T.eq("E2 stress 0.69 is not", one(0.69, { old = true }), nil)
end)

group("F no Seasonal Crop Stress, clients, calendar", function()
  g_server = {}
  local mdm = newCoordinator()
  g_currentMission.cropStressManager = nil
  mdm.rweIntegration:detect()
  mdm.rweIntegration:onIncumbentDay()
  mdm.rweIntegration:update(16, "calendar")
  T.eq("F1 absent: no lift and no error", mdm.rweIntegration.lastCsModifierFactor, nil)
  local cli = newCoordinator()
  g_currentMission.cropStressManager = scs({ [1] = { stress = 1 } })
  cli.rweIntegration:detect()
  g_server = nil
  cli.rweIntegration:update(16, nil)
  T.eq("F2 a pure client does not evaluate", cli.rweIntegration.lastCsModifierFactor, nil)
  T.ok("F3 and asks Seasonal Crop Stress nothing", next(g_currentMission.cropStressManager.asked) == nil)
  g_server = {}
  local cal = newCoordinator()
  g_currentMission.environment.currentSeason = Season.SUMMER
  g_currentMission.cropStressManager = scs({ [1] = { stress = 0.3 } }, { cap = 0.75 })
  cal.rweIntegration:detect()
  cal.rweIntegration:update(16, "calendar")
  T.eq("F4 the calendar path reads the loss too", cal.rweIntegration.lastCsModifierFactor, 1.12)
end)
