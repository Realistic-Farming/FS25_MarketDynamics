--!load: src/MarketEngine.lua, src/WorldEventSystem.lua, src/RWEIntegration.lua, src/BCIntegration.lua, src/MarketSerializer.lua, src/MarketDynamics.lua
-- MD-T5: the calendar model unsubscribes from the engine's HOUR_CHANGED and DAY_CHANGED
-- with the wrong argument order.
--
-- The engine's call is unsubscribe(messageType, callbackTarget[, callback]) and it matches
-- on the target (MessageCenter.lua:53; the incumbent branch of MarketDynamics:delete
-- already uses that order). The calendar branch passed the callback second, so nothing
-- matched, and a deleted coordinator kept both subscriptions: a second session in one
-- process then ran _reconcile on the dead coordinator beside the new one.
--
-- Entry point: the real MarketDynamics.new, onStartMission and delete, with a message
-- center that follows the engine's subscribe / unsubscribe / publish
-- (MessageCenter.lua:27-110), as MAINT-303-incumbent_day_clock_spec_test.lua.
-- No game, network or rendering behaviour is proved here.
--   A  the calendar session subscribes HOUR and DAY with itself as the target
--   B  delete removes both
--   C  a published tick after delete does not reach the deleted coordinator
--   D  the incumbent and the TimeGuard branches are unchanged

-- ── bench shim (as MD-15-session_latch_spec_test.lua) ──────────
MDMLog = { info=function() end, warn=function() end, debug=function() end, error=function() end }
local LEGACY_NOW, MONO_NOW = 90000000, 90000000
MDMUtil = {
  getGameTime        = function() return LEGACY_NOW end,
  getMonotonicTime   = function() return MONO_NOW end,
  getMonotonicHour   = function(m) return math.floor((m or MONO_NOW) / 3600000) end,
  getMonotonicDay    = function(m) return math.floor((m or MONO_NOW) / 86400000) end,
  getMonthLengthScale = function() return 1 end,
  getDaysPerMonth    = function() return 1 end,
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
MDMAdminCommands_remove = function() end
MDMDialogLoader = { cleanup = function() end }
OrganicPremiumBridge = { unregister = function() end }

local sends = {}
MDMMarketSyncEvent = { sendToClients = function(includeHistory) sends[#sends + 1] = includeHistory end }

-- The engine's base price, read by the real refreshBasePrices.
local BASE_FROM_ECONOMY = 150
MDMGetVanillaPrice = function(_, fillTypeIndex) return fillTypeIndex == 2 and BASE_FROM_ECONOMY or nil end
g_fillTypeManager = { getFillTypes = function() return { { index = 2 } } end }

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

-- The engine's message center (MessageCenter.lua:27-110): subscribe stores the
-- callback with its target, unsubscribe(messageType, callbackTarget, callback)
-- matches on the target, publish calls callback(callbackTarget, ...).
local function newMessageCenter()
  local mc = { subscribers = {} }
  function mc:subscribe(messageType, callback, callbackTarget, argument)
    local list = self.subscribers[messageType] or {}
    self.subscribers[messageType] = list
    list[#list + 1] = { callback = callback, callbackTarget = callbackTarget, argument = argument }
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
    if #list == 0 then self.subscribers[messageType] = nil end
  end
  function mc:publish(messageType, ...)
    local list = self.subscribers[messageType]
    if list == nil then return end
    local copy = {}
    for i, info in ipairs(list) do copy[i] = info end
    for _, info in ipairs(copy) do
      if info.callbackTarget == nil then info.callback(...)
      else info.callback(info.callbackTarget, ...) end
    end
  end
  function mc:count(messageType, target)
    local n = 0
    for _, info in ipairs(self.subscribers[messageType] or {}) do
      if target == nil or info.callbackTarget == target then n = n + 1 end
    end
    return n
  end
  return mc
end


local function stressed()
  return { stressModifier = { fieldStress = { 0.9, 0.9, 0.1 } } }
end

local function newSession(opts)
  opts = opts or {}
  if opts.client then g_server = nil else g_server = {} end
  g_messageCenter = newMessageCenter()
  g_currentMission = {
    time = 5000,
    environment = { currentDay = 2, dayTime = 3600000, daysPerPeriod = 1, currentMonotonicDay = 2 },
    missionInfo = { savegameDirectory = "sg", savegameIndex = 1 },
    economyManager = {},
  }
  xmlStore = {}
  local mdm = MarketDynamics.new("dir/", "FS25_MarketDynamics")
  if opts.calendar then mdm.settings.experimentalSystems = true end
  local e = mdm.marketEngine
  e.prices[2] = { base = 100, current = 100, volatilityFactor = 1, modifiers = {}, history = {} }
  e._dailyCalls, e._intradayCalls = 0, 0
  local realDaily, realIntraday = MarketEngine._applyDailyShift, MarketEngine._applyIntradayVolatility
  e._applyDailyShift = function(self) self._dailyCalls = self._dailyCalls + 1; return realDaily(self) end
  e._applyIntradayVolatility = function(self) self._intradayCalls = self._intradayCalls + 1; return realIntraday(self) end
  mdm.rweIntegration.cropStressManager = stressed()
  mdm.isActive = true
  mdm:onStartMission({})
  sends = {}
  return mdm, e
end


do
  local cal = newSession({ calendar = true })
  T.eq("A1 a calendar session latched the calendar model", cal.economicModel, "calendar")
  T.eq("A2 with the native source", cal.calendarSource, "native")
  T.eq("A3 it subscribed HOUR_CHANGED with itself as the target", g_messageCenter:count(MessageType.HOUR_CHANGED, cal), 1)
  T.eq("A4 it subscribed DAY_CHANGED with itself as the target", g_messageCenter:count(MessageType.DAY_CHANGED, cal), 1)

  local reconciles = 0
  cal._reconcile = function() reconciles = reconciles + 1 end
  g_messageCenter:publish(MessageType.HOUR_CHANGED)
  T.eq("A5 a live tick reaches the coordinator (control)", reconciles, 1)

  cal:delete()
  T.eq("B1 delete removed the HOUR_CHANGED subscription", g_messageCenter:count(MessageType.HOUR_CHANGED, cal), 0)
  T.eq("B2 delete removed the DAY_CHANGED subscription", g_messageCenter:count(MessageType.DAY_CHANGED, cal), 0)

  reconciles = 0
  g_messageCenter:publish(MessageType.HOUR_CHANGED)
  g_messageCenter:publish(MessageType.DAY_CHANGED)
  T.eq("C1 ticks after delete do not reach the deleted coordinator", reconciles, 0)
end

-- a second session in the same process on one message center
do
  local mc2 = newMessageCenter()
  g_messageCenter = mc2
  local a = MarketDynamics.new("dir/", "FS25_MarketDynamics")
  a.settings.experimentalSystems = true
  a.isActive = true
  a:onStartMission({})
  a:delete()
  local b = MarketDynamics.new("dir/", "FS25_MarketDynamics")
  b.settings.experimentalSystems = true
  b.isActive = true
  b:onStartMission({})
  T.eq("C3 after one delete and one new session exactly one HOUR subscription is left",
    mc2:count(MessageType.HOUR_CHANGED), 1)
  T.eq("C4 and exactly one DAY subscription", mc2:count(MessageType.DAY_CHANGED), 1)
end

-- the other branches: the incumbent removes its day subscription, TimeGuard detaches its ticks
do
  local inc = newSession()
  T.eq("D1 an incumbent session holds one DAY subscription", g_messageCenter:count(MessageType.DAY_CHANGED, inc), 1)
  inc:delete()
  T.eq("D2 and delete removes it", g_messageCenter:count(MessageType.DAY_CHANGED, inc), 0)

  local detached = {}
  g_timeGuard = {
    subscribeTick = function() end,
    unsubscribeTick = function(_, kind, name) detached[#detached + 1] = kind .. ":" .. name end,
  }
  local tgSession = newSession({ calendar = true })
  T.eq("D3 a TimeGuard session latched TimeGuard", tgSession.calendarSource, "timeguard")
  tgSession:delete()
  T.eq("D4 delete detaches both TimeGuard ticks", table.concat(detached, ","), "hour:MDM-calendar,day:MDM-calendar")
  g_timeGuard = nil
end
