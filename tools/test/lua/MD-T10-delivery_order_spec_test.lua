--!load: src/MarketEngine.lua, src/FuturesMarket.lua, src/events/MDMContractNoticeEvent.lua, src/md16/Md16Values.lua, src/md16/Md16Material.lua, src/md16/Md16FuturesPlan.lua
-- MD-T10: a sale fills the farm's OLDEST matching contract first (the tracker's
-- own comment), on both paths. `pairs` gives no order, and the MD-16 plan sorted
-- the ids as TEXT, so contract 10 came before contract 2. Runs the real
-- FuturesMarket:onCropDelivered, the real getMatchingContractIds and the real
-- Md16FuturesPlan.freeze / the wrapper installed over onCropDelivered.

local now = 1000
MDMUtil = { getGameTime = function() return now end, getMonotonicTime = function() return now end }
UPIntegration = { save = function() end, load = function() end, onContractFulfilled = function() end, onContractDefaulted = function() end }
g_localPlayer = nil
-- The settlement runs on a server, which the engine marks with g_server.
g_server = { broadcastEvent = function() end }
MDMContractSyncEvent = { SYNC_UPDATE = 2, SYNC_REMOVE = 3, sendToClients = function() end }
g_currentMission = { addMoney = function() end, missionInfo = {} }
MoneyType = { OTHER = 1 }

local WHEAT = 3
local function contract(id, o)
    o = o or {}
    return { id = id, farmId = o.farmId or 1, fillTypeIndex = o.fillTypeIndex or WHEAT, quantity = o.quantity or 1000, delivered = o.delivered or 0,
             valueReceived = 0, lockedPrice = 1, deliveryStartTime = o.start or 0, deliveryTime = 9e9, status = o.status or "active" }
end
local function tracker(ids, o)
    local fm = FuturesMarket.new()
    for _, id in ipairs(ids) do fm.contracts[id] = contract(id, o) end
    return fm
end
local function delivered(fm, ids)
    local out = {}
    for _, id in ipairs(ids) do out[#out + 1] = fm.contracts[id].delivered end
    return table.concat(out, ",")
end
local function frameFor(litres, ref) return { callRef = ref or "c1", farmId = 1, fillTypeIndex = WHEAT, paidLitres = litres, now = now, baselineRate = 1 } end

-- (A) The tracker path, contracts inserted in both orders.
do
    local fm = tracker({ 2, 10 })
    fm:onCropDelivered(1, WHEAT, 1000, 1)
    T.eq("A1 2 then 10: contract 2 takes the sale", delivered(fm, { 2, 10 }), "1000,0")
    fm = tracker({ 10, 2 })
    fm:onCropDelivered(1, WHEAT, 1000, 1)
    T.eq("A2 10 then 2: still contract 2", delivered(fm, { 2, 10 }), "1000,0")
    fm = tracker({ 10, 2 })
    fm:onCropDelivered(1, WHEAT, 1500, 1)
    T.eq("A3 a sale over one contract spills to the next in id order", delivered(fm, { 2, 10 }), "1000,500")
end

-- (B) Twelve contracts inserted newest first: the order must not follow the table layout.
do
    local ids, order = {}, {}
    for i = 12, 1, -1 do ids[#ids + 1] = i end
    for i = 1, 12 do order[#order + 1] = i end
    local fm = tracker(ids)
    fm:onCropDelivered(1, WHEAT, 2500, 1)
    T.eq("B1 2,500 L over twelve 1,000 L contracts fills 1, 2 and half of 3", delivered(fm, order), "1000,1000,500,0,0,0,0,0,0,0,0,0")
    local fm2 = tracker(order)
    fm2:onCropDelivered(1, WHEAT, 2500, 1)
    T.eq("B2 the same when inserted oldest first", delivered(fm2, order), "1000,1000,500,0,0,0,0,0,0,0,0,0")
end

-- (C) The MD-16 plan freezes the same order, with numeric ids.
local P = Md16FuturesPlan
do
    local fm = tracker({ 10, 2 })
    local plan = P.freeze(fm, frameFor(1000))
    T.ok("C1 a plan freezes", plan ~= nil)
    T.eq("C2 one assignment (contract 2 fills the sale)", #plan.assignments, 1)
    T.eq("C3 it is contract 2, not contract 10", plan.assignments[1].contractId, 2)
    fm = tracker({ 10, 2, 11 })
    plan = P.freeze(fm, frameFor(2500))
    T.eq("C4 2,500 L: 2 then 10 then 11", plan.assignments[1].contractId .. "," .. plan.assignments[2].contractId .. "," .. plan.assignments[3].contractId, "2,10,11")
    T.eq("C5 litres 1000, 1000, 500", plan.assignments[1].litres .. "," .. plan.assignments[2].litres .. "," .. plan.assignments[3].litres, "1000,1000,500")
    T.eq("C6 nothing is spot excess", plan.spotExcessLitres, 0)
end

do
    local fm = tracker({ 1 })
    fm.contracts[2] = contract(2, { start = 5000 })
    local f = frameFor(1500)
    f.now = 5000
    local plan = P.freeze(fm, f)
    T.eq("C7 the plan counts a contract that has started by the sale time it was given", #plan.assignments, 2)
    f = frameFor(1500, "c8")
    plan = P.freeze(fm, f)
    T.eq("C8 and not one that starts later", #plan.assignments, 1)
end

-- (D) Both paths split the same sale the same way.
do
    local fmA = tracker({ 10, 2, 3, 11 })
    fmA:onCropDelivered(1, WHEAT, 2600, 1)
    local fmB = tracker({ 10, 2, 3, 11 })
    local frame = frameFor(2600, "d1")
    local plan = P.freeze(fmB, frame)
    fmB:onCropDelivered(1, WHEAT, 2600, 1, { plan = plan, frame = frame })
    T.eq("D1 the plan path and the tracker path agree contract by contract", delivered(fmB, { 2, 3, 10, 11 }), delivered(fmA, { 2, 3, 10, 11 }))
    T.eq("D2 and it is the oldest-first split", delivered(fmB, { 2, 3, 10, 11 }), "1000,1000,600,0")
end

-- (E) What counts as matching is unchanged.
do
    local fm = tracker({ 1, 2 })
    fm.contracts[3] = contract(3, { farmId = 2 })
    fm.contracts[4] = contract(4, { fillTypeIndex = 99 })
    fm.contracts[5] = contract(5, { status = "fulfilled" })
    fm.contracts[6] = contract(6, { start = 5000 })
    local ids = fm:getMatchingContractIds(1, WHEAT, now)
    T.eq("E1 own farm, own product, active, started: only 1 and 2", table.concat(ids, ","), "1,2")
    T.eq("E2 a contract that starts later matches once it has started", table.concat(fm:getMatchingContractIds(1, WHEAT, 5000), ","), "1,2,6")
    T.eq("E3 another farm's sale sees only its contract", table.concat(fm:getMatchingContractIds(2, WHEAT, now), ","), "3")
    T.eq("E4 nothing matches: an empty list", #fm:getMatchingContractIds(7, WHEAT, now), 0)
    fm:onCropDelivered(1, 99, 500, 1)
    T.eq("E5 a delivery of another product leaves the wheat contracts alone", delivered(fm, { 1, 2 }), "0,0")
end

-- (F) Invariants: one contract, exact fill, no contract, a fulfilment in the loop.
do
    local fm = tracker({ 7 })
    fm:onCropDelivered(1, WHEAT, 400, 1)
    T.eq("F1 a single contract gets exactly the litres it got before", delivered(fm, { 7 }), "400")
    fm = tracker({ 4, 5 })
    fm:onCropDelivered(1, WHEAT, 1000, 1)
    T.eq("F2 contract 4 is fulfilled by an exact fill", fm.contracts[4].status, "fulfilled")
    T.eq("F3 contract 5 is untouched", fm.contracts[5].delivered, 0)
    fm:onCropDelivered(1, WHEAT, 300, 1)
    T.eq("F4 the next sale goes to contract 5", fm.contracts[5].delivered, 300)
    local empty = FuturesMarket.new()
    empty:onCropDelivered(1, WHEAT, 100, 1)
    T.ok("F5 no contracts: nothing happens", next(empty.contracts) == nil)
    local fm2 = tracker({ 4, 5 })
    local okF, plan = pcall(P.freeze, setmetatable({ contracts = fm2.contracts }, {}), frameFor(10))
    T.ok("F6 a bare table without the tracker's method raises nothing", okF)
    T.eq("F7 and is refused, not guessed", plan, nil)
end
