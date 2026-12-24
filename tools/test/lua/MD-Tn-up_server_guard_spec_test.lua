--!load: src/UPIntegration.lua, src/FuturesMarket.lua
-- The server guards on the UsedPlus calls and on contract settlement read
-- g_currentMission.isClient and .isServer. The engine never sets those two fields on a mission
-- (BaseMission sets .server and .client; it answers through getIsServer() and getIsClient(), which
-- test g_server and g_client), so the old guard never stopped a client. Runs the real
-- UPIntegration hooks and the real FuturesMarket settlement against a mission that is built the
-- way the engine builds it: no isClient or isServer field. Logic evidence only: no UsedPlus, no engine.

MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
MDMUtil = { getGameTime = function() return 1000 end, getMonotonicTime = function() return 1000 end }
MoneyType = { OTHER = 1 }
FSBaseMission = { INGAME_NOTIFICATION_CRITICAL = 1 }
g_localPlayer = nil
-- Settlement notices have their own bar (MD-T7); this bar only reads the guards.
MDMContractNoticeEvent = { KIND_FULFILLED = 1, KIND_DEFAULTED = 2, announce = function() end }
g_i18n = { formatMoney = function(_, n) return tostring(n) end }
g_modManager = { getModByName = function() return { version = "1" } end }

local calls
local function api()
    local function rec(name, ret) return function(...) calls[#calls + 1] = name return ret end end
    return {
        registerExternalDeal = rec("registerExternalDeal", "deal1"), reportExternalPayment = rec("reportExternalPayment"),
        closeExternalDeal = rec("closeExternalDeal"), reportExternalDefault = rec("reportExternalDefault"),
        getCreditScore = rec("getCreditScore", 800), applyMarketModifier = rec("applyMarketModifier"),
        removeMarketModifier = rec("removeMarketModifier"),
    }
end
local paid
local function world(isServer)
    calls, paid = {}, 0
    g_server = isServer and { broadcastEvent = function() end } or nil
    g_client = isServer and nil or {}
    g_currentMission = {  -- as the engine builds it: no isServer, no isClient
        getIsServer = function() return isServer end, getIsClient = function() return not isServer end,
        usedPlusAPI = api(),
        addMoney = function(_, n) paid = paid + n end, addIngameNotification = function() end,
    }
    MDMContractSyncEvent = { SYNC_UPDATE = 1, sendToClients = function() end }
end
local function contract() return { id = 1, farmId = 1, fillTypeIndex = 3, fillTypeName = "WHEAT", quantity = 1000, lockedPrice = 2,
    deliveryTime = 9000, deliveryStartTime = 0, delivered = 0, valueReceived = 0, status = "active" } end

local function hooks()
    local up = UPIntegration
    up.onContractCreated(1, 1, { fillTypeName = "WHEAT", quantity = 1000, lockedPrice = 2 })
    up.onContractFulfilled(1, 1, 50)
    up.onContractDefaulted(1, 1, 5)
    up.getCreditScore(1)
    up.onWorldEventFired("drought", 1.0, 3600000)
    up.onWorldEventExpired("drought")
    local c2 = contract(); c2.id = 2
    up.reregisterActiveContracts({ [2] = c2 })
end

-- A. a multiplayer client (no g_server): no call into UsedPlus.
-- The deal id of contract 1 is seeded on the server first, so the fulfilled and defaulted hooks
-- reach their guard and not the "no deal id" early return.
world(true)
UPIntegration.onContractCreated(1, 1, { fillTypeName = "WHEAT", quantity = 1000, lockedPrice = 2 })
world(false)
hooks()
T.eq("A1 a client calls nothing in UsedPlus", #calls, 0)
T.eq("A2 a client gets the default penalty modifier", UPIntegration.getPenaltyModifier(1), 1.0)
T.eq("A3 a client reads no credit score", UPIntegration.getCreditScore(1), nil)

-- B. a client does not settle a contract
world(false)
local fm = FuturesMarket.new()
fm.contracts[1] = contract()
fm:_fulfillContract(1)
T.eq("B1 a client does not fulfil a contract", fm.contracts[1].status, "active")
fm:_defaultContract(1)
T.eq("B2 a client does not default a contract", fm.contracts[1].status, "active")
T.eq("B3 a client moves no money", paid, 0)
T.eq("B4 and still no UsedPlus call", #calls, 0)

-- C. the server: unchanged (invariant)
world(true)
hooks()
local seen = {}
for _, n in ipairs(calls) do seen[n] = true end
for _, n in ipairs({ "registerExternalDeal", "getCreditScore", "applyMarketModifier", "removeMarketModifier" }) do
    T.ok("C1 the server calls " .. n, seen[n] == true)
end
world(true)
fm = FuturesMarket.new()
fm.contracts[1] = contract()
fm:_fulfillContract(1)
T.eq("C2 the server fulfils", fm.contracts[1].status, "fulfilled")
T.eq("C3 and pays the locked value", paid, 2000)
world(true)
fm = FuturesMarket.new()
fm.contracts[1] = contract()
fm:_defaultContract(1)
T.eq("C4 the server defaults", fm.contracts[1].status, "defaulted")
T.ok("C5 and charges a penalty", paid < 0)

-- C6. a BC-managed settlement still reaches the clients (the client no longer settles it itself)
for _, which in ipairs({ "_fulfillContract", "_defaultContract" }) do
    world(true)
    local syncs = 0
    MDMContractSyncEvent.sendToClients = function() syncs = syncs + 1 end
    fm = FuturesMarket.new()
    fm.contracts[1] = contract(); fm.contracts[1].bcManaged = true
    fm[which](fm, 1)
    T.eq("C6 " .. which .. " of a BC-managed contract sends one sync", syncs, 1)
    T.eq("C7 " .. which .. " of a BC-managed contract pays nothing", paid, 0)
end

-- D. UsedPlus not installed: nothing called, no error
world(true)
g_modManager = { getModByName = function() return nil end }
hooks()
T.eq("D1 no UsedPlus, no call", #calls, 0)
g_server, g_client, g_currentMission, g_modManager = nil, nil, nil, nil
