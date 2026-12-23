--!load: src/Logger.lua, src/FuturesMarket.lua, src/MarketSerializer.lua, src/MarketDynamics.lua
-- MD-N1: contracts and the update guard follow game time forward only.
--
-- The engine re-maps currentDay when days per month change (a season start, no reload):
-- 7 -> 19 going from 1 to 3 days per month, 16 -> 10 going from 3 to 1 (a probe in game,
-- 2026-12-03). currentMonotonicDay does not move. The mod used (currentDay - 1) days for
-- every contract time and for the "wait after load" guard, so after the change:
--   * a contract made after the new day value could not take a sale (now < deliveryStartTime),
--   * a deadline moved by the jump (a raise could default a contract at once),
--   * the whole update stopped while now < lastSavedGameTime.
-- Entry points: the real FuturesMarket:createContract / onCropDelivered / checkExpiry, the
-- real MarketDynamics:update, the real MarketSerializer save/load and toTable/applyTable, and
-- the real MDMUtil clocks from src/Logger.lua, over a stub environment.
-- (The runner's Lua has 32-bit integers: every day count below is a float.)

Logging = { info = function() end, warning = function() end, error = function() end }
UPIntegration = { onContractCreated = function() end, save = function() end, load = function() end,
                  onContractFulfilled = function() end, onContractDefaulted = function() end,
                  getPenaltyModifier = function() return 1 end }
MDMContractSyncEvent = { SYNC_UPDATE = 1, sendToClients = function() end }
MoneyType = { OTHER = 0 }
FSBaseMission = { INGAME_NOTIFICATION_OK = 1, INGAME_NOTIFICATION_CRITICAL = 2 }
-- The settlement runs on a server, which the engine marks with g_server.
g_server = { broadcastEvent = function() end }
MDMContractNoticeEvent = { KIND_FULFILLED = 1, KIND_DEFAULTED = 2, announce = function() end }
g_localPlayer = nil
local DAY = 86400000.0
local env = { currentDay = 1, currentMonotonicDay = 1, dayTime = 0 }
local money = 0
g_currentMission = { time = 5000, isServer = true, environment = env,
    missionInfo = { savegameDirectory = "save" },
    addMoney = function(_s, m) money = money + m end, addIngameNotification = function() end }
local function setDay(day, mono, dayTime)
    env.currentDay, env.currentMonotonicDay, env.dayTime = day + 0.0, mono + 0.0, (dayTime or 0) + 0.0   -- floats: the runner's integers are 32-bit
end

-- ── A. a sale after the day count was re-mapped ────────────
local fm = FuturesMarket.new()
local function params(over)
    local p = { farmId = 1, fillTypeIndex = 7, fillTypeName = "WHEAT", quantity = 5000, lockedPrice = 2,
                deliveryTimeMs = MDMUtil.getMonotonicTime() + 30 * DAY, isRealDays = false, createdTimeScale = 1 }
    for k, v in pairs(over or {}) do p[k] = v end
    return p
end

setDay(16, 16)                                   -- 3 days per month, day 16
local idA = fm:createContract(params())
setDay(10, 17)                                   -- one day later, 1 day per month: currentDay re-mapped to 10
fm:onCropDelivered(1, 7, 1000, 2)
T.eq("A1 a sale after a 3 -> 1 days-per-month change still counts toward the contract", fm.contracts[idA].delivered, 1000)

setDay(10, 17)
local idA2 = fm:createContract(params({ farmId = 2 }))         -- made after the change (another farm, so the first contract does not take the litres)
setDay(10, 17, 3600000)                          -- an hour later
fm:onCropDelivered(2, 7, 500, 2)
T.eq("A2 a contract made after the change takes sales", fm.contracts[idA2].delivered, 500)

-- a raise: the legacy count jumps up (7 -> 19), the monotonic day does not
fm = FuturesMarket.new()
setDay(19, 8)
local idA3 = fm:createContract(params())
setDay(19, 8, 3600000)
fm:onCropDelivered(1, 7, 700, 2)
T.eq("A3 a contract made right after a raise takes a sale an hour later", fm.contracts[idA3].delivered, 700)
T.eq("A3b and its start is the monotonic time it was made", fm.contracts[idA3].deliveryStartTime, 7 * DAY)

-- ── B. deadlines do not move with the re-mapping ───────────
fm = FuturesMarket.new()
setDay(7, 7)                                     -- 1 day per month, day 7
local idB = fm:createContract(params({ deliveryTimeMs = 17 * DAY }))   -- 10 days from now (monotonic)
setDay(19, 8)                                    -- 1 -> 3 days per month: currentDay jumps to 19, monotonic day 8
fm:checkExpiry()
T.eq("B1 a raise of days per month does not default a contract 9 days from its deadline", fm.contracts[idB].status, "active")
setDay(19, 18)                                   -- the deadline day, on the monotonic clock
fm:checkExpiry()
T.eq("B2 it defaults when the monotonic clock reaches the deadline", fm.contracts[idB].status, "defaulted")

fm = FuturesMarket.new()
setDay(16, 16)
local idB2 = fm:createContract(params({ deliveryTimeMs = 26 * DAY }))  -- 10 days
setDay(10, 17)                                   -- a lowering: currentDay falls 6 days
setDay(10, 27)
fm:checkExpiry()
T.eq("B3 a lowering does not keep the contract alive past its deadline", fm.contracts[idB2].status, "defaulted")

-- ── C. the update guard ────────────────────────────────────
local function coordinator()
    local expiryRuns = 0
    local self = setmetatable({}, MarketDynamics)
    self.isActive = true
    self._loadPhase = false
    self.economicModel = "none"                  -- neither branch: only the guard and the shared tail run
    self.marketEngine = { intradayTimer = 0 }
    self.rweIntegration = { update = function() end }
    self.futuresMarket = { checkExpiry = function() expiryRuns = expiryRuns + 1 end, checkTimeScaleDrift = function() end }
    BCIntegration = { update = function() end, updateIncumbent = function() end }
    return self, function() return expiryRuns end
end

setDay(16, 16, 3600000)
local legacySaved, monoSaved = MDMUtil.getGameTime(), MDMUtil.getMonotonicTime()
setDay(10, 17, 3600000)                          -- the load happened after the re-mapping: legacy now < legacy saved
do
    local c, runs = coordinator()
    c.lastSavedGameTime = legacySaved            -- what load() sets today
    c.lastSavedContractTime = monoSaved          -- what load() sets with this change
    c:update(16)
    T.eq("C1 update runs after the day count was re-mapped below the saved value", runs(), 1)
    T.eq("C2 and the guard is cleared at the first pass", c.lastSavedContractTime, nil)
    c:update(16)
    T.eq("C3 so the next frame runs too", runs(), 2)
end
do
    local c, runs = coordinator()
    c.lastSavedContractTime = MDMUtil.getMonotonicTime() + 5 * DAY       -- the clock has not caught up
    c:update(16)
    T.eq("C4 update still waits while the monotonic clock is behind the save", runs(), 0)
    T.ok("C5 and the guard is kept", c.lastSavedContractTime ~= nil)
    setDay(10, 22, 3600000)
    c:update(16)
    T.eq("C6 it runs once the clock has caught up", runs(), 1)
end

-- ── D. loading a save ──────────────────────────────────────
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
function fileExists(path) return true end
function getUserProfileAppPath() return "profile/" end
g_fillTypeManager = { getFillTypeNameByIndex = function(_s, i) return i == 7 and "WHEAT" or nil end,
                      getFillTypeIndexByName = function(_s, n) return n == "WHEAT" and 7 or nil end }

local function fresh()
    local f = FuturesMarket.new()
    return { futuresMarket = f, settings = {} }, f
end
local function remaining(c) return c.deliveryTime - MDMUtil.getMonotonicTime() end
local function firstContract(f) local _, c = next(f.contracts); return c end

-- an old save: contract times on the legacy day count, no marker. The game was saved at
-- legacy day 10 (9 days and 0 h into the count) with 4 days left, and is loaded in the same
-- state: legacy day 10, monotonic day 17 (an offset of -7 days).
local savePath
for k in pairs(xmlStore) do xmlStore[k] = nil end
do
    local old = {
        ["marketDynamics#version"] = "2", ["marketDynamics#lastGameTime"] = tostring(9 * DAY),
        ["marketDynamics.futures.contract(0)#id"] = 3, ["marketDynamics.futures.contract(0)#farmId"] = 1,
        ["marketDynamics.futures.contract(0)#fillTypeIndex"] = 7, ["marketDynamics.futures.contract(0)#fillTypeName"] = "WHEAT",
        ["marketDynamics.futures.contract(0)#quantity"] = 1000, ["marketDynamics.futures.contract(0)#lockedPrice"] = 2,
        ["marketDynamics.futures.contract(0)#deliveryTime"] = tostring(13 * DAY),
        ["marketDynamics.futures.contract(0)#deliveryStartTime"] = tostring(8 * DAY),
    }
    local path
    XMLFile.load = function(_, p) path = p; return xmlHandle(old) end
    setDay(16, 16)                               -- the clocks as they were when it was saved
    setDay(10, 17)                               -- then the engine re-mapped: legacy 10, monotonic 17
    g_currentMission.environment = env
    local c, f = fresh()
    local okL, errL = xpcall(MarketSerializer.load, debug.traceback, MarketSerializer, c)
    T.ok("D0 load runs: " .. tostring(errL):gsub("\n", " | "), okL)
    local k = firstContract(f)
    T.ok("D1 the old save's contract loads", k ~= nil)
    T.near("D2 its remaining time is what it was at the save (4 days)", remaining(k), 4 * DAY, 1)
    T.eq("D3 its start follows the same shift", k.deliveryStartTime, 15 * DAY)
    T.eq("D4 and the guard is the save time on the new clock, which now equals the clock", c.lastSavedContractTime, MDMUtil.getMonotonicTime())

    -- save it (the marker is written), load it again with the same non-zero offset: no second conversion
    local before = k.deliveryTime
    for kk in pairs(xmlStore) do xmlStore[kk] = nil end
    MarketSerializer:save(c)
    local savedPath = next(xmlStore)
    T.ok("D5 the save writes the clock marker", savedPath ~= nil and xmlStore[savedPath]["marketDynamics#contractClock"] == "mono")
    XMLFile.load = function(_, p) return xmlHandle(xmlStore[savedPath]) end
    local c2, f2 = fresh()
    MarketSerializer:load(c2)
    T.eq("D6 a second load of the converted save does not convert again", firstContract(f2).deliveryTime, before)
    T.eq("D6b nor the start", firstContract(f2).deliveryStartTime, k.deliveryStartTime)
    T.eq("D6c the guard is the save time on the new clock", c2.lastSavedContractTime, MDMUtil.getMonotonicTime())
    -- a deadline already long past on the new clock stays a real deadline and expires at once
    local past = { ["marketDynamics#version"] = "2", ["marketDynamics#lastGameTime"] = tostring(16 * DAY),
        ["marketDynamics.futures.contract(0)#id"] = 4, ["marketDynamics.futures.contract(0)#farmId"] = 1,
        ["marketDynamics.futures.contract(0)#fillTypeIndex"] = 7, ["marketDynamics.futures.contract(0)#fillTypeName"] = "WHEAT",
        ["marketDynamics.futures.contract(0)#quantity"] = 1000, ["marketDynamics.futures.contract(0)#lockedPrice"] = 2,
        ["marketDynamics.futures.contract(0)#deliveryTime"] = tostring(100.0) }
    setDay(40, 3)                                -- legacy far ahead of monotonic: the shift is positive
    XMLFile.load = function() return xmlHandle(past) end
    local c3, f3 = fresh()
    MarketSerializer:load(c3)
    T.ok("D7 a deadline that would shift to zero or below stays above zero", firstContract(f3).deliveryTime >= 1)
    f3.contracts[4].deliveryStartTime = 0
    f3:checkExpiry()
    T.eq("D8 and the contract expires on the next check", f3.contracts[4].status, "defaulted")
end

-- the same through the StateLedger table
do
    setDay(10, 17)
    local c, f = fresh()
    f.contracts[1] = { id = 1, farmId = 1, fillTypeIndex = 7, fillTypeName = "WHEAT", quantity = 10, lockedPrice = 2,
                       deliveryTime = MDMUtil.getMonotonicTime() + 4 * DAY, deliveryStartTime = MDMUtil.getMonotonicTime(),
                       delivered = 0, valueReceived = 0, status = "active" }
    local t = MarketSerializer:toTable(c)
    T.eq("E1 the table carries the clock marker", t.contractClock, "mono")
    local c2, f2 = fresh()
    MarketSerializer:applyTable(c2, t)
    T.eq("E2 a marked table loads as it is", f2.contracts[1].deliveryTime, f.contracts[1].deliveryTime)
    -- the same table from an older build: no marker, times on the legacy count
    local oldT = { version = 2, lastGameTime = 16 * DAY, contracts = { { id = 2, farmId = 1, fillTypeIndex = 7, fillTypeName = "WHEAT",
        quantity = 10, lockedPrice = 2, deliveryTime = 20 * DAY, deliveryStartTime = 15 * DAY, delivered = 0, valueReceived = 0, status = "active" } } }
    local c3, f3 = fresh()
    MarketSerializer:applyTable(c3, oldT)
    local offset = MDMUtil.getGameTime() - MDMUtil.getMonotonicTime()
    T.eq("E3 an unmarked table is converted once by the clock offset", f3.contracts[2].deliveryTime, 20 * DAY - offset)
    T.eq("E3b and its start", f3.contracts[2].deliveryStartTime, 15 * DAY - offset)
    T.ok("E4 and the guard is derived on the new clock", c3.lastSavedContractTime ~= nil)
    local t3 = MarketSerializer:toTable(c3)
    local c4, f4 = fresh()
    MarketSerializer:applyTable(c4, t3)
    T.eq("E5 its next save and load do not convert again", f4.contracts[2].deliveryTime, f3.contracts[2].deliveryTime)
end


-- the count was re-mapped between the save and this load: the save's own two clocks give the offset
do
    local function oldV3()
        return {
            ["marketDynamics#version"] = "3", ["marketDynamics#lastGameTime"] = tostring(9 * DAY),
            ["marketDynamics#lastMonotonicTime"] = tostring(16 * DAY),
            ["marketDynamics.futures.contract(0)#id"] = 5, ["marketDynamics.futures.contract(0)#farmId"] = 1,
            ["marketDynamics.futures.contract(0)#fillTypeIndex"] = 7, ["marketDynamics.futures.contract(0)#fillTypeName"] = "WHEAT",
            ["marketDynamics.futures.contract(0)#quantity"] = 1000, ["marketDynamics.futures.contract(0)#lockedPrice"] = 2,
            ["marketDynamics.futures.contract(0)#deliveryTime"] = tostring(13 * DAY),
            ["marketDynamics.futures.contract(0)#deliveryStartTime"] = tostring(8 * DAY),
        }
    end
    setDay(4, 17)                                -- legacy 3 days, monotonic 16: the offset now is -13 days, at the save it was -7
    XMLFile.load = function() return xmlHandle(oldV3()) end
    local c, f = fresh()
    MarketSerializer:load(c)
    local k = firstContract(f)
    T.eq("G1 the offset is the one the save was written under (4 days left, not 10)", k.deliveryTime, 20 * DAY)
    T.eq("G2 the start follows it", k.deliveryStartTime, 15 * DAY)
    T.eq("G3 the guard is the save's own monotonic time and does not exceed the clock", c.lastSavedContractTime, 16 * DAY)
    local t = { version = 3, lastGameTime = 9 * DAY, lastMonotonicTime = 16 * DAY, contracts = { { id = 6, farmId = 1, fillTypeIndex = 7,
        fillTypeName = "WHEAT", quantity = 10, lockedPrice = 2, deliveryTime = 13 * DAY, deliveryStartTime = 8 * DAY, delivered = 0,
        valueReceived = 0, status = "active" } } }
    local c2, f2 = fresh()
    MarketSerializer:applyTable(c2, t)
    T.eq("G4 the same through the ledger table", f2.contracts[6].deliveryTime, 20 * DAY)
    T.eq("G5 and its guard", c2.lastSavedContractTime, 16 * DAY)
end

-- invariant: with no days-per-month change, every contract time equals today's value
do
    setDay(30, 30, 1234567)
    T.eq("F1 with no change the two clocks agree", MDMUtil.getGameTime(), MDMUtil.getMonotonicTime())
    local f = FuturesMarket.new()
    local id = f:createContract(params())
    T.eq("F2 a contract made then starts at the same time as before", f.contracts[id].deliveryStartTime, MDMUtil.getGameTime())
end
