--!load: src/MarketEngine.lua, src/FuturesMarket.lua, src/MDMHUD.lua, src/events/MDMContractSyncEvent.lua, src/events/MDMContractNoticeEvent.lua
-- MD-T7: a contract's settlement notice ("Contract fulfilled" / "Contract defaulted" with the
-- amount) reached only the server machine's own player: nobody on a dedicated server, only the
-- host on a listen server, never a client. Runs the real FuturesMarket settlement
-- (recordDelivery -> _fulfillContract, checkExpiry -> _defaultContract) on a recording server,
-- and the real MDMContractNoticeEvent through its stream (write on the server, read on a client).
-- Logic evidence only: no engine, no network.

local function group(name, fn)
    local ok, err = pcall(fn)
    if not ok then T.ok(name .. " [group crashed]", false, tostring(err)) end
end

local now = 1000
MDMUtil = { getGameTime = function() return now end, getMonotonicTime = function() return now end }
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
UPIntegration = { onContractCreated = function() end, onContractFulfilled = function() end, onContractDefaulted = function() end,
                  getPenaltyModifier = function() return 1 end, save = function() end, load = function() end }
MoneyType = { OTHER = 0 }
FSBaseMission = FSBaseMission or {}
FSBaseMission.INGAME_NOTIFICATION_OK, FSBaseMission.INGAME_NOTIFICATION_CRITICAL = 1, 2
MDMContractSyncEvent = { SYNC_UPDATE = 2, sendToClients = function() end }
g_MarketDynamics = { settings = { futuresPenalty = 0.2 } }

local TEXTS = {
    en = {
        mdm_notice_fulfilled_plus  = "Contract fulfilled: %s - settled at locked price (+%s)",
        mdm_notice_fulfilled_minus = "Contract fulfilled: %s - settled at locked price (-%s, market was higher)",
        mdm_notice_defaulted_plus  = "Contract defaulted: %s - %s L / %s L delivered, settled +%s after penalty",
        mdm_notice_defaulted_minus = "Contract defaulted: %s - %s L / %s L delivered, charged %s after penalty",
    },
    de = {
        mdm_notice_fulfilled_plus  = "Vertrag erfuellt: %s (+%s)",
        mdm_notice_fulfilled_minus = "Vertrag erfuellt: %s (-%s)",
        mdm_notice_defaulted_plus  = "Vertrag verfallen: %s, %s von %s L, +%s",
        mdm_notice_defaulted_minus = "Vertrag verfallen: %s, %s von %s L, %s berechnet",
    },
}
local function machine(lang, titles)
    -- A machine's own surface: its language texts, its money format, its fill type titles.
    return {
        i18n = { getText = function(_, k) return TEXTS[lang][k] or k end,
                 formatMoney = function(_, n) return string.format("%d EUR", n) end },
        fillTypes = { getFillTypeByIndex = function(_, i) return titles[i] and { index = i, title = titles[i] } or nil end },
    }
end
local EN_M = machine("en", { [12] = "Sugar Beet" })
local DE_M = machine("de", { [12] = "Zuckerr\195\188be" })

local NOTES, BROADCASTS, MONEY = {}, {}, {}
local function install(m, localFarm, server)
    g_i18n, g_fillTypeManager = m.i18n, m.fillTypes
    g_localPlayer = localFarm and { farmId = localFarm } or nil
    g_server = server and { broadcastEvent = function(_, ev, ...) BROADCASTS[#BROADCASTS + 1] = { ev = ev, extra = select("#", ...) } end } or nil
    g_currentMission = { isServer = true, isClient = localFarm ~= nil,
        addMoney = function(_, amount) MONEY[#MONEY + 1] = amount end,
        addIngameNotification = function(_, kind, msg) NOTES[#NOTES + 1] = { kind = kind, msg = msg } end }
end
local function reset() NOTES, BROADCASTS, MONEY = {}, {}, {} end
local function newContract(farmId, qty, price)
    local fm = FuturesMarket.new()
    local id = fm:createContract({ farmId = farmId, fillTypeIndex = 12, fillTypeName = "SUGARBEET", quantity = qty, lockedPrice = price, deliveryTimeMs = 5000 })
    return fm, id
end
local function expire(fm)
    now = 6000
    fm:checkExpiry()
    now = 1000
end

-- (A) A dedicated server: no local player, so the server shows nothing and broadcasts one notice.
group("A", function()
    install(EN_M, nil, true); reset()
    local fm, id = newContract(2, 1000, 0.5)
    fm:recordDelivery(id, 400, 0.5)               -- delivered 400 at the locked price
    reset()
    expire(fm)                                    -- 600 L short: penalty 600 x 0.5 x 0.2 = 60
    T.eq("A1 the server shows nothing on a dedicated server", #NOTES, 0)
    T.eq("A2 one notice is broadcast", #BROADCASTS, 1)
    T.eq("A3 with no local-run flag, so the server does not also run it", BROADCASTS[1].extra, 0)
    local d = BROADCASTS[1].ev.data
    T.eq("A4 for the contract's farm", d.farmId, 2)
    T.eq("A5 kind defaulted", d.kind, MDMContractNoticeEvent.KIND_DEFAULTED)
    T.eq("A6 the fill type index", d.fillTypeIndex, 12)
    T.eq("A7 the net amount the settlement booked", d.net, MONEY[1])
    T.eq("A8 which is the charge (-60 after the 0 delivered settlement)", MONEY[1], -60)
    T.eq("A9 delivered and quantity", d.delivered .. "/" .. d.quantity, "400/1000")
end)

-- (B) A fulfilled contract on a dedicated server, both signs.
group("B", function()
    install(EN_M, nil, true); reset()
    local fm, id = newContract(2, 1000, 0.5)      -- locked value 500
    fm:recordDelivery(id, 1000, 0.3)              -- market paid 300: +200 settles
    T.eq("B1 one broadcast for the fulfilment", #BROADCASTS, 1)
    T.eq("B2 kind fulfilled", BROADCASTS[1].ev.data.kind, MDMContractNoticeEvent.KIND_FULFILLED)
    T.eq("B3 net +200", BROADCASTS[1].ev.data.net, 200)
    reset()
    fm, id = newContract(2, 1000, 0.5)
    fm:recordDelivery(id, 1000, 0.8)              -- market paid 800: 300 is clawed back
    T.eq("B4 net -300 when the market was higher", BROADCASTS[1].ev.data.net, -300)
end)

-- (C) Single player and the listen host: shown once, never twice.
group("C", function()
    install(EN_M, 1, true); reset()
    local fm, id = newContract(1, 1000, 0.5)
    fm:recordDelivery(id, 1000, 0.3)
    T.eq("C1 the owner on the server sees exactly one message", #NOTES, 1)
    T.eq("C2 text from the key, the product's title, the formatted amount", NOTES[1].msg, "Contract fulfilled: Sugar Beet - settled at locked price (+200 EUR)")
    T.eq("C3 type OK", NOTES[1].kind, FSBaseMission.INGAME_NOTIFICATION_OK)
    T.eq("C4 and the notice is still broadcast to the clients", #BROADCASTS, 1)
    reset()
    fm, id = newContract(1, 1000, 0.5)
    fm:recordDelivery(id, 400, 0.5)
    reset()
    expire(fm)
    T.eq("C5 a default shows one message", #NOTES, 1)
    T.eq("C6 text", NOTES[1].msg, "Contract defaulted: Sugar Beet - 400 L / 1000 L delivered, charged 60 EUR after penalty")
    T.eq("C7 type critical", NOTES[1].kind, FSBaseMission.INGAME_NOTIFICATION_CRITICAL)
    -- A host whose own farm is not the contract's farm sees nothing, as before.
    install(EN_M, 1, true); reset()
    fm, id = newContract(2, 1000, 0.5)
    fm:recordDelivery(id, 1000, 0.3)
    T.eq("C8 another farm's host sees nothing", #NOTES, 0)
    T.eq("C9 but the notice is broadcast", #BROADCASTS, 1)
    -- A default with a positive net (delivered at a locked price above the market, small penalty).
    install(EN_M, 1, true); reset()
    fm, id = newContract(1, 1000, 1.0)
    fm:recordDelivery(id, 900, 0.5)               -- valueReceived 450; delivered settlement 900 - 450 = 450; penalty 100 x 1 x 0.2 = 20
    reset()
    expire(fm)
    T.eq("C10 a default that still pays shows the plus text", NOTES[1].msg, "Contract defaulted: Sugar Beet - 900 L / 1000 L delivered, settled +430 EUR after penalty")
end)

-- (D) A client: write the event on the server, read it on the client.
local function throughTheWire(data)
    local s = _sfMockStream()
    MDMContractNoticeEvent.new(data):writeStream(s, nil)
    local got = MDMContractNoticeEvent.emptyNew()
    got:readStream(s, { getIsServer = function() return true end })
    return got, s
end
group("D", function()
    local data = { farmId = 2, kind = MDMContractNoticeEvent.KIND_DEFAULTED, fillTypeIndex = 12, fillTypeName = "SUGARBEET", delivered = 400, quantity = 1000, net = -60 }
    install(EN_M, 2, false); reset()
    local got, s = throughTheWire(data)
    T.eq("D1 the stream drains exactly: no type errors", s.typeErrors, 0)
    T.eq("D2 and no underflow", s.underflows, 0)
    T.eq("D3 the client of farm 2 shows one notice", #NOTES, 1)
    T.eq("D4 its text", NOTES[1].msg, "Contract defaulted: Sugar Beet - 400 L / 1000 L delivered, charged 60 EUR after penalty")
    T.eq("D5 the data survives the wire", got.data.net .. "," .. got.data.fillTypeIndex .. "," .. got.data.farmId, "-60,12,2")

    install(EN_M, 3, false); reset()
    throughTheWire(data)
    T.eq("D6 a client of farm 3 shows nothing", #NOTES, 0)
    install(EN_M, nil, false); reset()
    throughTheWire(data)
    T.eq("D7 a client with no local player shows nothing", #NOTES, 0)

    install(DE_M, 2, false); reset()
    throughTheWire(data)
    T.eq("D8 a German client builds the text from its own keys and its own title", NOTES[1].msg, "Vertrag verfallen: Zuckerr\195\188be, 400 von 1000 L, 60 EUR berechnet")

    install(EN_M, 2, false); reset()
    local ev = MDMContractNoticeEvent.new(data)
    ev:run({ getIsServer = function() return false end })
    T.eq("D9 an event that does not come from the server is ignored", #NOTES, 0)

    -- A product the client no longer has: falls back to the name that travelled.
    install(machine("en", {}), 2, false); reset()
    throughTheWire(data)
    T.eq("D10 an unknown index falls back to the stored name", NOTES[1].msg, "Contract defaulted: SUGARBEET - 400 L / 1000 L delivered, charged 60 EUR after penalty")
    -- An unresolved contract (nil index) travels as 0 and comes back nil.
    data.fillTypeIndex = nil
    local got2 = throughTheWire(data)
    T.eq("D11 a nil index comes back nil", got2.data.fillTypeIndex, nil)
    data.fillTypeIndex = 12
    -- A fulfilled notice with a negative net.
    data.kind, data.net = MDMContractNoticeEvent.KIND_FULFILLED, -300
    install(EN_M, 2, false); reset()
    throughTheWire(data)
    T.eq("D12 fulfilled, market higher", NOTES[1].msg, "Contract fulfilled: Sugar Beet - settled at locked price (-300 EUR, market was higher)")
    -- A huge or fractional amount stays a valid whole number on the wire.
    data.net = 12345.6
    local got3 = throughTheWire(data)
    T.eq("D13 a fractional net is rounded to whole money units", got3.data.net, 12346)
    -- The server and a client pick the same sign text for a net that rounds to zero.
    data.kind, data.net = MDMContractNoticeEvent.KIND_FULFILLED, -0.3
    install(EN_M, 2, false); reset()
    MDMContractNoticeEvent.show(data)
    local hostText = NOTES[1].msg
    reset()
    throughTheWire(data)
    T.eq("D15 a net of -0.3 reads the same on the server and on a client", NOTES[1].msg, hostText)
    data.net = 9e12
    T.eq("D14 an absurd net is clamped, not wrapped", throughTheWire(data).data.net, 2147483647)
end)

-- (E) Cases that must not announce.
group("E", function()
    install(EN_M, nil, true); reset()
    local fm, id = newContract(2, 1000, 0.5)
    fm.contracts[id].bcManaged = true
    fm:recordDelivery(id, 1000, 0.3)
    T.eq("E1 a BetterContracts-managed fulfilment sends no notice (the mission system shows its own)", #BROADCASTS, 0)
    fm, id = newContract(2, 1000, 0.5)
    fm.contracts[id].bcManaged = true
    expire(fm)
    T.eq("E2 nor does a BetterContracts-managed default", #BROADCASTS, 0)
    -- A pure client never settles. The engine marks a client by g_server == nil.
    install(EN_M, 2, true); reset()
    fm, id = newContract(2, 1000, 0.5)
    g_currentMission.isServer, g_currentMission.isClient = false, true
    g_server = nil
    expire(fm)
    T.eq("E3 a pure client does not settle, so nothing is announced", #BROADCASTS, 0)
    T.eq("E4 and the contract stays active", fm.contracts[id].status, "active")
    -- The announce itself, without a server object: the local notice shows, nothing is sent.
    -- (A settlement never runs there, so this calls announce directly.)
    install(EN_M, 1, false); reset()
    MDMContractNoticeEvent.announce({ farmId = 1, kind = MDMContractNoticeEvent.KIND_FULFILLED,
        fillTypeIndex = 12, fillTypeName = "SUGARBEET", delivered = 1000, quantity = 1000, net = 200 })
    T.eq("E5 without a server object the local player still sees the notice once", #NOTES, 1)
    T.eq("E6 and nothing is broadcast", #BROADCASTS, 0)
end)
