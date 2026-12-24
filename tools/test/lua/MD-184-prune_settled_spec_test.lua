-- MD-184: a farm keeps its newest 20 settled contracts; older settled ones are
-- pruned at each settlement on the server (maintainer decision R-164).
--
-- Production entry: the real FuturesMarket:_fulfillContract and :_defaultContract
-- (reached from recordDelivery and checkExpiry), on a stubbed server.
--
--!load: src/FuturesMarket.lua, src/BCIntegration.lua

local removed = {}
local updates = 0
MDMUtil = { getGameTime = function() return 1000.0 end, getMonotonicTime = function() return 1000.0 end }
UPIntegration = {
    onContractCreated = function() end, onContractFulfilled = function() end,
    onContractDefaulted = function() end, getPenaltyModifier = function() return 1 end,
}
MDMContractSyncEvent = {
    SYNC_FULL = 1, SYNC_UPDATE = 2, SYNC_REMOVE = 3,
    sendToClients = function(kind, p)
        if kind == MDMContractSyncEvent.SYNC_REMOVE then removed[#removed + 1] = p.id else updates = updates + 1 end
    end,
}
MDMLog = { info = function() end, debug = function() end, error = function() end, warn = function() end }
g_i18n = { formatMoney = function() return "$" end }
g_currentMission = { isServer = true, isClient = true, addMoney = function() end,
                     addIngameNotification = function() end }
g_localPlayer = nil
g_server = {}
MoneyType = { OTHER = 1 }
g_modManager = { getModByName = function() return nil end }
-- Settlement notices have their own bar (MD-T7); this bar only reads pruning.
MDMContractNoticeEvent = { KIND_FULFILLED = 1, KIND_DEFAULTED = 2, announce = function() end }

local function newMarket() return FuturesMarket.new() end
local function make(m, farmId, bc)
    local id = m:createContract({ farmId = farmId, fillTypeIndex = 1, fillTypeName = "WHEAT",
        quantity = 100, lockedPrice = 1, deliveryTimeMs = 5000.0 })
    if bc then m.contracts[id].bcManaged = true end
    return id
end
local function settle(m, id) m:_fulfillContract(id) end
local function count(m, farm, status)
    local n = 0
    for _, c in pairs(m.contracts) do
        if c.farmId == farm and (status == nil or (status == "active") == (c.status == "active")) then n = n + 1 end
    end
    return n
end

-- 1. 25 fulfilled for farm 1, 3 for farm 2: farm 1 keeps its 20 newest, farm 2 keeps 3
do
    local m = newMarket(); removed = {}
    local f1, f2 = {}, {}
    for i = 1, 25 do f1[i] = make(m, 1); settle(m, f1[i]) end
    for i = 1, 3 do f2[i] = make(m, 2); settle(m, f2[i]) end
    T.eq("farm 1 keeps 20 settled", count(m, 1), 20)
    T.eq("farm 2 keeps all 3 (counted per farm)", count(m, 2), 3)
    T.ok("the newest of farm 1 is kept", m.contracts[f1[25]] ~= nil)
    T.ok("the 20th newest of farm 1 is kept", m.contracts[f1[6]] ~= nil)
    T.ok("the 21st newest of farm 1 is gone", m.contracts[f1[5]] == nil)
    T.ok("the oldest of farm 1 is gone", m.contracts[f1[1]] == nil)
    T.eq("one SYNC_REMOVE per pruned id", #removed, 5)
end

-- 2. exactly 20 settled: nothing is pruned
do
    local m = newMarket(); removed = {}
    for i = 1, 20 do settle(m, make(m, 1)) end
    T.eq("20 settled stay 20", count(m, 1), 20)
    T.eq("no SYNC_REMOVE at 20", #removed, 0)
end

-- 3. active contracts are never pruned, and do not count against the 20
do
    local m = newMarket()
    local act = {}
    for i = 1, 5 do act[i] = make(m, 1) end          -- oldest ids, stay active
    for i = 1, 25 do settle(m, make(m, 1)) end
    T.eq("5 active contracts survive", count(m, 1, "active"), 5)
    T.eq("20 settled kept next to them", count(m, 1, "settled"), 20)
    T.ok("the oldest active contract is still there", m.contracts[act[1]] ~= nil)
end

-- 4. defaulted contracts count as settled
do
    local m = newMarket()
    for i = 1, 22 do local id = make(m, 1); m:_defaultContract(id) end
    T.eq("defaulted contracts are pruned too", count(m, 1), 20)
end

-- 5. BC-managed contracts (early return path) are pruned too
do
    local m = newMarket()
    for i = 1, 22 do settle(m, make(m, 1, true)) end
    T.eq("BC-managed settlements prune", count(m, 1), 20)
    local m2 = newMarket()
    for i = 1, 22 do m2:_defaultContract(make(m2, 1, true)) end
    T.eq("BC-managed defaults prune", count(m2, 1), 20)
end

-- 6. an old save: 50 settled load without pruning, the first settlement prunes that farm
do
    local m = newMarket()
    for i = 1, 50 do local id = make(m, 1); m.contracts[id].status = "fulfilled" end
    for i = 1, 4 do local id = make(m, 2); m.contracts[id].status = "fulfilled" end
    local fresh = make(m, 1)
    T.eq("nothing pruned before a settlement", count(m, 1), 51)
    settle(m, fresh)
    T.eq("first settlement prunes farm 1 to 20", count(m, 1), 20)
    T.eq("other farm untouched", count(m, 2), 4)
    T.ok("the contract just settled is the newest and kept", m.contracts[fresh] ~= nil)
end

-- 7. the largest id survives and nextId never goes back
do
    local m = newMarket()
    local last
    for i = 1, 30 do last = make(m, 1); settle(m, last) end
    T.ok("the largest id is kept", m.contracts[last] ~= nil)
    local maxId = 0
    for id in pairs(m.contracts) do if id > maxId then maxId = id end end
    T.eq("largest saved id is the last created", maxId, last)
    T.eq("next id continues", make(m, 1), last + 1)
end

-- 8. settling an old-id contract while 20 newer settled exist: it is pruned after its own broadcast
do
    local m = newMarket(); removed = {}
    local old = make(m, 1)
    for i = 1, 20 do settle(m, make(m, 1)) end
    settle(m, old)
    T.eq("farm still at 20", count(m, 1), 20)
    T.ok("the old-id contract is the one pruned", m.contracts[old] == nil)
    T.eq("its removal was sent", removed[#removed], old)
end

-- 9. admin delete still works
do
    local m = newMarket()
    local id = make(m, 1); settle(m, id)
    m:adminDelete(id)
    T.ok("admin delete removes a settled contract", m.contracts[id] == nil)
end

-- 10. checkExpiry walk: many contracts expire in one pass while pruning (no skipped or crashed rows)
do
    local m = newMarket()
    for i = 1, 30 do make(m, 1) end
    MDMUtil.getGameTime = function() return 9000.0 end
    MDMUtil.getMonotonicTime = function() return 9000.0 end
    local ok, err = pcall(function() m:checkExpiry() end)
    T.ok("checkExpiry survives pruning during its walk: " .. tostring(err), ok)
    T.eq("all 30 expired, 20 kept", count(m, 1), 20)
    T.eq("none active", count(m, 1, "active"), 0)
end

-- 11. contracts settled by Better Contracts go through BCIntegration, not _fulfillContract
do
    local m = newMarket()
    BCIntegration.init(nil, m)
    for i = 1, 23 do BCIntegration.onBCContractFulfilled(make(m, 1, true)) end
    T.eq("BC fulfilled handler prunes", count(m, 1), 20)
    local m2 = newMarket()
    BCIntegration.init(nil, m2)
    for i = 1, 23 do BCIntegration.onBCContractDefaulted(make(m2, 1, true)) end
    T.eq("BC defaulted handler prunes", count(m2, 1), 20)
end
