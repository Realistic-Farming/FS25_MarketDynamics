--!load: src/MarketSerializer.lua, src/MarketEngine.lua, src/FuturesMarket.lua
-- A contract the base game's mission system pays (bcManaged) must stay
-- bcManaged across a save and reload of the own XML. FuturesMarket skips its
-- own payout and penalty for such a contract; if the flag is lost on reload
-- (the ledger block carried it, the own XML did not), a reload without the
-- ledger turns it into a normal contract and MDM pays or fines a second time.
-- Runs the real MarketSerializer save/load against a fake XML store and the
-- real FuturesMarket settlement. Logic evidence only: no native XML, no engine.

MDMUtil = { getGameTime = function() return 1000 end, getMonotonicTime = function() return 1000 end }
UPIntegration = { save = function() end, load = function() end,
                  onContractFulfilled = function() end, onContractDefaulted = function() end,
                  getPenaltyModifier = function() return 1 end }
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
g_fillTypeManager = nil
MoneyType = MoneyType or { OTHER = 1 }

local function fakeXML(store)
    store = store or {}
    local x = { store = store }
    function x:setInt(k, v) store[k] = v end
    function x:setFloat(k, v) store[k] = v end
    function x:setString(k, v) store[k] = v end
    function x:setBool(k, v) store[k] = v end
    function x:getInt(k) return store[k] end
    function x:getFloat(k) return store[k] end
    function x:getString(k) local v = store[k] if v == nil then return nil end return tostring(v) end
    function x:getBool(k) return store[k] end
    function x:hasProperty(k)
        for key in pairs(store) do if key == k or key:sub(1, #k + 1) == k .. "#" or key:sub(1, #k + 1) == k .. "." then return true end end
        return false
    end
    function x:save() end
    function x:delete() end
    return x
end

local function coordinator(contracts)
    return { marketEngine = MarketEngine.new(), futuresMarket = { contracts = contracts or {}, nextId = 1 },
             worldEvents = { registry = {}, active = {} }, settings = {} }
end
local function contract(id, managed)
    return { id = id, farmId = 1, fillTypeIndex = 3, fillTypeName = "WHEAT", quantity = 1000, lockedPrice = 2,
             deliveryTime = 9000, deliveryStartTime = 0, delivered = 0, valueReceived = 0, status = "active", bcManaged = managed }
end

g_server = { broadcastEvent = function() end }  -- the settlement guard reads g_server, not the mission flags
MDMContractSyncEvent = { SYNC_UPDATE = 1, sendToClients = function() end }
g_currentMission = { missionInfo = { savegameDirectory = "save" }, isServer = true, isClient = true }
getUserProfileAppPath = function() return "profile/" end
fileExists = function() return true end
local captured
XMLFile = { create = function() captured = fakeXML() return captured end, load = function() return captured end }

-- Save a managed and a normal contract, reload from the own XML only.
local a = coordinator({ [1] = contract(1, true), [2] = contract(2, nil) })
MarketSerializer:save(a)
local keyFor = {}
for k, v in pairs(captured.store) do
    local base = k:match("^(marketDynamics%.futures%.contract%(%d+%))#id$")
    if base then keyFor[v] = base end
end
T.ok("B1 both contracts were written", keyFor[1] ~= nil and keyFor[2] ~= nil)
T.eq("B2 the managed contract writes bcManaged true", captured.store[keyFor[1] .. "#bcManaged"], true)
T.ok("B3 the normal contract does not write true", captured.store[keyFor[2] .. "#bcManaged"] ~= true)

local b = coordinator()
MarketSerializer:load(b)
T.eq("B4 the managed contract is still managed after a reload", b.futuresMarket.contracts[1].bcManaged, true)
T.eq("B5 the normal contract is still normal after a reload", b.futuresMarket.contracts[2].bcManaged, false)

-- The money: a reloaded managed contract must not be paid or fined by MDM.
local paid = 0
g_currentMission.addMoney = function(_, amount) paid = paid + amount end
g_currentMission.addIngameNotification = function() end
g_localPlayer = nil
g_server = nil
local fm = FuturesMarket.new()
fm.contracts = b.futuresMarket.contracts
fm:_fulfillContract(1)
T.eq("B6 fulfilling a reloaded managed contract pays nothing from MDM", paid, 0)
fm.contracts[1].status = "active"
fm:_defaultContract(1)
T.eq("B7 defaulting a reloaded managed contract fines nothing from MDM", paid, 0)
local before = paid
fm:_fulfillContract(2)
T.eq("B8 a normal contract still settles at the locked value (control)", paid - before, 2000)

-- A save written before the fix has no flag: loads as normal, no error.
captured = fakeXML({
    ["marketDynamics#version"] = "2", ["marketDynamics#lastGameTime"] = "5",
    ["marketDynamics.futures.contract(0)#id"] = 4, ["marketDynamics.futures.contract(0)#farmId"] = 1,
    ["marketDynamics.futures.contract(0)#fillTypeIndex"] = 3, ["marketDynamics.futures.contract(0)#quantity"] = 1,
    ["marketDynamics.futures.contract(0)#lockedPrice"] = 1, ["marketDynamics.futures.contract(0)#deliveryTime"] = "9000",
})
local c = coordinator()
MarketSerializer:load(c)
T.eq("B9 an old save without the flag loads as a normal contract", c.futuresMarket.contracts[4].bcManaged, false)

-- Ledger path agrees with the own XML.
local blk = MarketSerializer:toTable(a)
local d = coordinator()
MarketSerializer:applyTable(d, blk)
T.eq("B10 the ledger block keeps the flag (parity)", d.futuresMarket.contracts[1].bcManaged, true)
g_currentMission = nil
