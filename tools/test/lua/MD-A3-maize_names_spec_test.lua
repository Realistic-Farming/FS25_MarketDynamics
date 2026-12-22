--!load: src/Logger.lua, src/MDMEventConfig.lua, src/events/BumperHarvestEvent.lua, src/events/DroughtEvent.lua, src/events/FinancialPanicEvent.lua, src/events/LivestockBoomEvent.lua, src/events/TradeDisruptionEvent.lua
-- MD-A3: world events name the maize crop "corn"/"CORN", FS25 names it MAIZE.
--
-- Before: Drought, Bumper Harvest, Trade Disruption and Financial Panic look up
-- CORN / DRYCORN, find nothing on a base map, and never move the maize price.
-- Now: the lists name maize (MAIZE) and a custom crop that the built-in list already
-- holds is not applied a second time.
--
-- Entry points: the real onFire / onExpire of each real event file (taken from the
-- registration table the files fill at load), the real MDMEventConfig.applyExtra and
-- removeExtra, and the real Logger. The fill type manager and the price engine are
-- stubs: no game behaviour is proved here. The fill type manager knows WHEAT and
-- MAIZE (the base-game names) and, for the R-166 rows, a map that adds DRYCORN: the
-- decision of 2026-12-15 maps corn and dryCorn to MAIZE in the event lists, once.

Logging = { info = function() end, warning = function() end, error = function() end }
local WHEAT, MAIZE = 2, 3
g_fillTypeManager = {
  getFillTypeByName = function(_, name)
    if name == "WHEAT" then return { index = WHEAT } end
    if name == "MAIZE" then return { index = MAIZE } end
  end,
}

local function newEngine()
  local e = { prices = { [WHEAT] = { modifiers = {} }, [MAIZE] = { modifiers = {} } } }
  function e:addModifier(m) table.insert(self.prices[m.fillTypeIndex].modifiers, m) end
  function e:removeModifierById(idx, id)
    local list = self.prices[idx].modifiers
    for i = #list, 1, -1 do if list[i].id == id then table.remove(list, i) end end
  end
  return e
end

local events = {}
for _, d in ipairs(MDM_pendingRegistrations) do events[d.id] = d end
math.random = function() return 0 end   -- Trade Disruption: every crop is hit

local function setup(custom)
  g_MarketDynamics = { marketEngine = newEngine(), settings = { eventCustomFillTypes = custom or {} } }
  return g_MarketDynamics.marketEngine
end
local function count(engine, idx) return #engine.prices[idx].modifiers end

for _, id in ipairs({ "drought", "bumper_harvest", "trade_disruption", "financial_panic" }) do
  local e = setup()
  events[id].onFire(0.5)
  T.eq(id .. ": maize price carries one modifier", count(e, MAIZE), 1)
  T.eq(id .. ": wheat is unchanged in behaviour (one modifier)", count(e, WHEAT), 1)
  events[id].onExpire(0.5)
  T.eq(id .. ": no maize modifier left after expiry", count(e, MAIZE), 0)
  T.eq(id .. ": no wheat modifier left after expiry", count(e, WHEAT), 0)
end

-- R-166: corn and dryCorn both map to MAIZE, deduped. On a map that does have a
-- DRYCORN type, no list names it, and maize still carries exactly one modifier.
do
  local DRYCORN = 4
  local base = g_fillTypeManager.getFillTypeByName
  g_fillTypeManager.getFillTypeByName = function(self, name)
    if name == "DRYCORN" then return { index = DRYCORN } end
    return base(self, name)
  end
  for _, id in ipairs({ "drought", "bumper_harvest", "trade_disruption", "financial_panic", "livestock_boom" }) do
    local e = setup()
    e.prices[DRYCORN] = { modifiers = {} }
    events[id].onFire(0.5)
    T.eq("R-166 " .. id .. ": no modifier on a DRYCORN type", count(e, DRYCORN), 0)
    T.eq("R-166 " .. id .. ": maize carries exactly one", count(e, MAIZE), 1)
    events[id].onExpire(0.5)
    T.eq("R-166 " .. id .. ": maize clear after expiry", count(e, MAIZE), 0)
  end
  g_fillTypeManager.getFillTypeByName = base
end

-- A save made during a Trade Disruption restores the saved crop names (onLoad).
do
  local DRYCORN = 4
  local base = g_fillTypeManager.getFillTypeByName
  g_fillTypeManager.getFillTypeByName = function(self, name)
    if name == "DRYCORN" then return { index = DRYCORN } end
    return base(self, name)
  end
  local function restore(saved)
    local e = setup()
    e.prices[DRYCORN] = { modifiers = {} }
    events.trade_disruption.onLoad(1.0, saved)
    return e
  end
  local e = restore("wheat,dryCorn")
  T.eq("restore dryCorn: maize carries one modifier", count(e, MAIZE), 1)
  T.eq("restore dryCorn: none on the DRYCORN type", count(e, DRYCORN), 0)
  T.eq("restore dryCorn: the next save names maize", events.trade_disruption.getExtraData(), "wheat,maize")
  events.trade_disruption.onExpire(1.0)
  T.eq("restore dryCorn: maize clear after expiry", count(e, MAIZE), 0)
  e = restore("corn")
  T.eq("restore corn alone: maize carries one modifier", count(e, MAIZE), 1)
  events.trade_disruption.onExpire(1.0)
  T.eq("restore corn alone: maize clear after expiry", count(e, MAIZE), 0)
  e = restore("corn,dryCorn,maize")
  T.eq("restore corn, dryCorn and maize: one modifier", count(e, MAIZE), 1)
  events.trade_disruption.onExpire(1.0)
  T.eq("restore corn, dryCorn and maize: clear after expiry", count(e, MAIZE), 0)
  e = restore("wheat,WHEAT")
  T.eq("restore a built-in and the same custom crop: one modifier", count(e, WHEAT), 1)
  events.trade_disruption.onExpire(1.0)
  T.eq("restore a built-in and the same custom crop: clear after expiry", count(e, WHEAT), 0)
  g_fillTypeManager.getFillTypeByName = base
end

-- invariant: Livestock Boom already named MAIZE
do
  local e = setup()
  events.livestock_boom.onFire(0.5)
  T.eq("livestock_boom: maize still carries one modifier", count(e, MAIZE), 1)
  events.livestock_boom.onExpire(0.5)
  T.eq("livestock_boom: none left", count(e, MAIZE), 0)
end

-- a player who added MAIZE as a custom crop to work around the bug gets one factor
do
  local e = setup({ drought = { "MAIZE" }, trade_disruption = { "MAIZE" } })
  events.drought.onFire(1.0)
  T.eq("drought with custom MAIZE: exactly one modifier on maize", count(e, MAIZE), 1)
  events.drought.onExpire(1.0)
  T.eq("drought with custom MAIZE: none left after expiry", count(e, MAIZE), 0)
  events.trade_disruption.onFire(1.0)
  T.eq("trade_disruption with custom MAIZE: exactly one modifier on maize", count(e, MAIZE), 1)
  events.trade_disruption.onExpire(1.0)
  T.eq("trade_disruption with custom MAIZE: none left after expiry", count(e, MAIZE), 0)
end

-- another event's modifier on the same crop does not block this event's custom crop
do
  local e = setup({ drought = { "MAIZE" } })
  e:addModifier({ id = "some_other_event_maize", fillTypeIndex = MAIZE, factor = 1.2 })
  g_MarketDynamics.settings.eventCustomFillTypes.drought = { "MAIZE", "WHEAT" }
  MDMEventConfig.applyExtra("drought", 1.3)
  T.eq("an unrelated event's modifier does not block a custom crop", count(e, MAIZE), 2)
  MDMEventConfig.removeExtra("drought")
  T.eq("the custom modifier is removed and the other event's stays", count(e, MAIZE), 1)
end

-- a custom crop that the built-in list does not hold is still applied once
do
  local e = setup({ drought = { "MAIZE" } })
  g_MarketDynamics.settings.eventCustomFillTypes.livestock_boom = { "WHEAT" }
  events.livestock_boom.onFire(0.5)
  T.eq("custom WHEAT on livestock_boom: one modifier on wheat", count(e, WHEAT), 1)
  events.livestock_boom.onExpire(0.5)
  T.eq("custom WHEAT on livestock_boom: removed on expiry", count(e, WHEAT), 0)
end

-- fired twice (a reload restores an active event through onLoad = onFire) and expired once
do
  local e = setup()
  events.drought.onFire(0.5)
  events.drought.onExpire(0.5)
  events.drought.onFire(0.5)
  events.drought.onExpire(0.5)
  T.eq("drought fire, expire, fire, expire leaves no maize modifier", count(e, MAIZE), 0)
end
