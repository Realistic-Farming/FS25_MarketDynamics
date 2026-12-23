-- MD-T1 / MD-T2: the server decides who may act on a contract and what a new
-- contract says. Nothing in a CREATE request from a client is trusted except the
-- farm, the product, the amount and the deadline, and those only inside limits.
--
-- Production entry points, both transports:
--   * the own event: MDMContractRequestEvent:writeStream on the client, then
--     :readStream on the server (which calls :run with the connection);
--   * NetworkSync: MDMContractRequestEvent.sendToServer on a client, which goes
--     through the bridge's trySendAction and the REAL registered onAction handler.
--   * the host: sendToServer with g_server set (no user, same parameter cleaning).
-- The real MarketEngine quotes the price; the real FuturesMarket stores the contract.
--
--!load: src/MarketEngine.lua, src/FuturesMarket.lua, src/events/MDMContractRequestEvent.lua, src/MDMNetworkSyncBridge.lua

-- ── Int8 stream stubs the prelude does not have ───────────
function streamWriteInt8(s, v) s.q[#s.q + 1] = { t = "i8", v = v } end
function streamReadInt8(s)
    local e = s.q[s.r]; s.r = s.r + 1; return e and e.v
end

-- The runner's Lua (fengari) has 32-bit integers; the game's Lua 5.1 has doubles.
-- Read Int32 values as floats so seconds * 1000 does not wrap.
local readInt32 = streamReadInt32
function streamReadInt32(s) local v = readInt32(s); return v and (v + 0.0) end

-- ── the world ─────────────────────────────────────────────
local DAY = 86400000.0   -- float: the test runner's Lua has 32-bit integers
local NOW = 40 * DAY + 3600000.0
local WHEAT = 11
local QUOTE = 0.31
-- The legacy day count reads 6 days behind the monotonic clock here (a re-mapped save), so a check on
-- the wrong clock fails.
MDMUtil = { getGameTime = function() return NOW - 6 * DAY end, getMonotonicTime = function() return NOW end }
UPIntegration = { onContractCreated = function() end }
MDMContractSyncEvent = { SYNC_UPDATE = 1, sendToClients = function() end }
local warns = {}
MDMLog = { info = function() end, debug = function() end, error = function(m) warns[#warns + 1] = "E:" .. m end,
           warn = function(m) warns[#warns + 1] = m end }

local function farm(id, managers)
    return { farmId = id, isUserFarmManager = function(_s, uid) return managers[uid] == true end }
end
local farms = { [2] = farm(2, { [1] = true }), [3] = farm(3, { [3] = true }), [1] = farm(1, {}) }
local userFarm = { [1] = 2, [2] = 2, [3] = 3, [4] = 3, [9] = 1 }   -- userId -> farmId
-- 1 manager of farm 2, 2 plain member of farm 2, 3 manager of farm 3, 4 plain member of farm 3, 9 server admin
local users = {}
for uid in pairs(userFarm) do users[uid] = { getIsMasterUser = function() return uid == 9 end } end
g_farmManager = {
    getFarmByUserId = function(_s, uid) return userFarm[uid] and farms[userFarm[uid]] or nil end,
    getFarmById = function(_s, id) return farms[id] end,
}
g_fillTypeManager = { getFillTypeNameByIndex = function(_s, idx) return ({ [WHEAT] = "WHEAT", [WHEAT + 0.5] = "WHEAT" })[idx] end }
g_currentMission = {
    timeScale = 1,
    getIsServer = function() return false end,    -- a client machine sends; the "server" runs the handler below
    userManager = {
        getUserIdByConnection = function(_s, conn) return conn.uid end,
        getUserByUserId = function(_s, uid) return users[uid] end,
    },
}
local engine = setmetatable({ prices = { [WHEAT] = { base = QUOTE, current = QUOTE, history = {} } } },
    { __index = MarketEngine })
local futures = setmetatable({ contracts = {}, nextId = 1 }, { __index = FuturesMarket })
g_MarketDynamics = { marketEngine = engine, futuresMarket = futures }

-- NetworkSync stub: requestAction runs the registered handler for the sending user.
local handler
local sender = nil
local ns = {
    registerAction = function(_s, _id, def) handler = def.onAction end,
    registerModule = function() end,
    -- numbers travel as floats here (the runner's Lua has 32-bit integers, the game's has doubles)
    requestAction = function(_s, _id, args)
        local a = {}
        for i, v in ipairs(args) do a[i] = type(v) == "number" and (v + 0.0) or v end
        handler(sender, a)
    end,
}
g_currentMission.networkSync = ns

local function reset()
    futures.contracts = {}; futures.nextId = 1; warns = {}
end
local function count() local n = 0; for _ in pairs(futures.contracts) do n = n + 1 end; return n end
local function only() local _, c = next(futures.contracts); return c end

local E = MDMContractRequestEvent
local function good(over)
    local p = { farmId = 2, fillTypeIndex = WHEAT, fillTypeName = "Wheat", quantity = 5000, lockedPrice = QUOTE,
                deliveryTimeMs = NOW + 60 * DAY, isRealDays = false, createdTimeScale = 1 }
    for k, v in pairs(over or {}) do p[k] = v end
    return p
end

-- transports: each sends (action, params) as userId and the server handles it
local transports = {}
transports.event = function(userId, action, params)
    local st = _sfMockStream()
    E.new(action, params):writeStream(st, nil)
    local ev = E.emptyNew()
    ev:readStream(st, { uid = userId, getIsServer = function() return false end })
end
transports.networksync = function(userId, action, params)
    g_server = nil
    MDMNetworkSyncBridge.register(g_MarketDynamics)
    sender = userId
    E.sendToServer(action, params)
end
transports.host = function(_userId, action, params)
    MDMNetworkSyncBridge.active = false
    g_server = {}
    E.sendToServer(action, params)
    g_server = nil
end

for _, tname in ipairs({ "event", "networksync" }) do
    local send = transports[tname]
    local function t(name) return tname .. ": " .. name end

    -- the farm manager and the admin keep working; a plain member does not create
    reset(); send(1, E.ACTION_CREATE, good())
    T.eq(t("the manager of farm 2 creates for his own farm"), count(), 1)
    reset(); send(2, E.ACTION_CREATE, good())
    T.eq(t("a plain member cannot create for his own farm"), count(), 0)
    reset(); send(1, E.ACTION_CREATE, good())
    T.eq(t("the contract is the server's quote"), only() and only().lockedPrice, QUOTE)
    reset(); send(9, E.ACTION_CREATE, good({ farmId = 3 }))
    T.eq(t("an admin can create for any farm"), count(), 1)

    -- (1) the manager of farm 2 creates for farm 3
    reset(); send(1, E.ACTION_CREATE, good({ farmId = 3 }))
    T.eq(t("1 manager of farm 2 cannot create for farm 3"), count(), 0)
    reset(); send(2, E.ACTION_CREATE, good({ farmId = 3 }))
    T.eq(t("1b member of farm 2 cannot create for farm 3"), count(), 0)

    -- (2) the client's price is ignored
    reset(); send(1, E.ACTION_CREATE, good({ lockedPrice = QUOTE * 10 }))
    T.near(t("2 a 10x price is replaced by the quote"), only() and only().lockedPrice or -1, QUOTE, 1e-9)

    -- (3) quantity
    for _, q in ipairs({ -5, 0, 0 / 0, 2e8, math.huge }) do
        reset(); send(1, E.ACTION_CREATE, good({ quantity = q }))
        T.eq(t("3 quantity " .. tostring(q) .. " makes no contract"), count(), 0)
    end
    reset(); send(1, E.ACTION_CREATE, good({ quantity = 100000000 }))
    T.eq(t("3b the Market screen's own maximum still works"), count(), 1)

    -- (4) deadline
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW - DAY }))
    T.eq(t("4 a deadline in the past makes no contract"), count(), 0)
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 24855 * DAY }))
    T.eq(t("4b a deadline past the wire limit makes no contract"), count(), 0)
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 3652 * DAY }))
    T.eq(t("4c a deadline past 3650 days (and one day of slack) makes no contract"), count(), 0)
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 3650 * DAY + 2 * 3600000 }))
    T.eq(t("4c2 a client clock a little ahead of the server still reaches 3650 days"), count(), 1)
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 3650 * DAY }))
    T.eq(t("4d 3650 days is allowed"), count(), 1)
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 3650 * DAY * 4, isRealDays = true }))
    T.eq(t("4e real days at time scale 1 stay inside 3650"), count(), 0)
    g_currentMission.timeScale = 4
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 400 * DAY, isRealDays = true, createdTimeScale = 4 }))
    T.eq(t("4f real days scale with the server time scale"), count(), 1)
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 5000 * DAY, isRealDays = true, createdTimeScale = 4 }))
    T.eq(t("4g 3650 real days at time scale 4 reach 5000 game days"), count(), 1)
    g_currentMission.timeScale = 60
    reset(); send(1, E.ACTION_CREATE, good({ deliveryTimeMs = NOW + 30000 * DAY, isRealDays = true, createdTimeScale = 60 }))
    T.eq(t("4h inside the real-days bound but past the Int32 wire limit: no contract"), count(), 0)
    g_currentMission.timeScale = 1

    -- product
    reset(); send(1, E.ACTION_CREATE, good({ fillTypeIndex = 999 }))
    T.eq(t("5 an unknown product makes no contract"), count(), 0)

    engine.prices[500] = { base = QUOTE, current = QUOTE, history = {} }   -- priced, but the engine has no name for it
    reset(); send(1, E.ACTION_CREATE, good({ fillTypeIndex = 500 }))
    T.eq(t("5b a product with a quote but no engine name makes no contract"), count(), 0)
    engine.prices[500] = nil
    reset(); send(9, E.ACTION_CREATE, good({ farmId = 77 }))
    T.eq(t("5c an admin cannot create for a farm that does not exist"), count(), 0)

    -- farm id, product and price shape
    farms[0], farms[-1], farms[2.5] = farms[1], farms[1], farms[1]       -- so only the number check can refuse them
    for _, f in ipairs({ 0, -1, 2.5, 0 / 0 }) do
        reset(); send(9, E.ACTION_CREATE, good({ farmId = f }))
        T.eq(t("5d farmId " .. tostring(f) .. " makes no contract"), count(), 0)
    end
    engine.prices[WHEAT + 0.5] = { base = QUOTE, current = QUOTE, history = {} }
    reset(); send(1, E.ACTION_CREATE, good({ fillTypeIndex = WHEAT + 0.5 }))
    T.eq(t("5e a fractional product index makes no contract"), count(), 0)
    engine.prices[WHEAT].current = 0
    reset(); send(1, E.ACTION_CREATE, good())
    T.eq(t("5f a zero quote makes no contract"), count(), 0)
    engine.prices[WHEAT].current = nil
    reset(); send(1, E.ACTION_CREATE, good())
    T.eq(t("5g no quote makes no contract"), count(), 0)
    engine.prices[WHEAT].current = QUOTE
    g_currentMission.timeScale = 5
    reset(); send(1, E.ACTION_CREATE, good({ createdTimeScale = 1e30 }))
    T.eq(t("5h the stored time scale is the server's"), only() and only().createdTimeScale, 5)
    g_currentMission.timeScale = 1

    -- (6) the name is text other players read: bounded, never nil
    reset(); send(1, E.ACTION_CREATE, good({ fillTypeName = string.rep("x", 500) }))
    -- The request's name is cut to 64 by cleanCreateParams; the contract then keeps the engine's
    -- internal name (FuturesMarket:createContract, MD-N2), so the stored name is "WHEAT".
    T.eq(t("6 a 500 character name is cut to 64 (cleanCreateParams)"), #E.cleanCreateParams(good({ fillTypeName = string.rep("x", 500) })).fillTypeName, 64)
    T.eq(t("6a the contract stores the internal name, not the 500 characters"), only() and only().fillTypeName, "WHEAT")
    reset(); send(1, E.ACTION_CREATE, good({ fillTypeName = "" }))
    T.eq(t("6b an empty name becomes the engine's name"), only() and only().fillTypeName, "WHEAT")
    reset(); send(1, E.ACTION_CREATE, good({ fillTypeName = "Weizen" }))
    T.eq(t("6c a title in the request is replaced by the internal name at creation (MD-N2)"), only() and only().fillTypeName, "WHEAT")

    -- (5) forfeit
    reset(); send(1, E.ACTION_CREATE, good())
    local id = only().id
    futures.contracts[id].farmId = 3          -- a contract of farm 3
    send(1, E.ACTION_PLAYER_FORFEIT, { contractId = id })
    T.eq(t("7 the manager of farm 2 cannot forfeit a contract of farm 3"), futures.contracts[id].status, "active")
    send(4, E.ACTION_PLAYER_FORFEIT, { contractId = id })
    T.eq(t("7a a plain member of the owner farm cannot forfeit"), futures.contracts[id].status, "active")
    send(3, E.ACTION_PLAYER_FORFEIT, { contractId = id })
    T.eq(t("7b the manager of the owner farm can forfeit"), futures.contracts[id].status, "defaulted")
    reset(); send(1, E.ACTION_CREATE, good()); id = only().id
    send(9, E.ACTION_PLAYER_FORFEIT, { contractId = id })
    T.eq(t("7c an admin can forfeit"), futures.contracts[id].status, "defaulted")

    -- admin actions stay admin only
    reset(); send(1, E.ACTION_CREATE, good()); id = only().id
    send(2, E.ACTION_ADMIN_CANCEL, { contractId = id })
    T.ok(t("8 the owner cannot admin-cancel"), futures.contracts[id] ~= nil)
    send(9, E.ACTION_ADMIN_CANCEL, { contractId = id })
    T.ok(t("8b an admin can"), futures.contracts[id] == nil)
end

-- a connection that resolves to no user is not the host
reset(); transports.event(nil, E.ACTION_CREATE, good())
T.eq("event: a connection with no user creates nothing", count(), 0)
reset(); transports.event(9, E.ACTION_CREATE, good()); local oid = only().id
transports.event(nil, E.ACTION_ADMIN_CANCEL, { contractId = oid })
T.ok("event: a connection with no user cannot admin-cancel", futures.contracts[oid] ~= nil)

-- (6) the host path: the screen's price is the quote, the name is internal
reset(); transports.host(nil, E.ACTION_CREATE, good({ lockedPrice = QUOTE * 10, fillTypeName = "Weizen" }))
T.eq("host: one contract", count(), 1)
T.near("host: stored price is the quote (the Market screen's invariant)", only() and only().lockedPrice or -1, QUOTE, 1e-9)
T.eq("host: the stored name is the internal name (MD-N2)", only() and only().fillTypeName, "WHEAT")
reset(); transports.host(nil, E.ACTION_CREATE, good({ quantity = -1 }))
T.eq("host: a bad quantity is refused too", count(), 0)

-- no market engine: no contract
do
    local saved = g_MarketDynamics.marketEngine
    g_MarketDynamics.marketEngine = nil
    reset(); local okHost = pcall(transports.host, nil, E.ACTION_CREATE, good())
    T.ok("host: no market engine does not raise", okHost)
    T.eq("host: no market engine makes no contract", count(), 0)
    g_MarketDynamics.marketEngine = saved
end
-- forfeit without a contract id changes nothing and raises nothing
reset(); transports.event(2, E.ACTION_PLAYER_FORFEIT, {})
T.eq("event: a forfeit with no contract id is inert", count(), 0)

-- an admin by field only (a user object without the method) and by method only
T.eq("admin: the method alone", E.isAdminUser({ getIsMasterUser = function() return true end }), true)
T.eq("admin: the isAdmin field with a method that says no", E.isAdminUser({ isAdmin = true, getIsMasterUser = function() return false end }), true)
T.eq("admin: neither", E.isAdminUser({ getIsMasterUser = function() return false end }), false)

-- the user check is one function
T.eq("authorize: host (no user) is allowed", (E.authorize(nil, E.ACTION_CREATE, good({ farmId = 3 }))), true)
T.eq("authorize: nobody on a farm is refused", (E.authorize(77, E.ACTION_CREATE, good())), false)
T.eq("authorize: a user object without the method falls back to the field",
    E.isAdminUser({ isMasterUser = true }), true)
