--!load: src/MarketSerializer.lua, src/MarketEngine.lua, src/FuturesMarket.lua, src/MDMHUD.lua, src/events/MDMContractSyncEvent.lua, src/events/MDMContractRequestEvent.lua, src/gui/MarketScreen.lua
-- MD-N2: a contract stores the engine's INTERNAL fill type name (what a save
-- resolves through getFillTypeIndexByName), never the display title the player
-- saw. Both contract screens used to send the title ("Sugar Beet"), the save
-- wrote it, and the load called it unknown, so the contract came back with no
-- product and no sale counted (issue #176 is a candidate report of this).
-- Runs the real MDMMarketScreen:_onContractConfirmed -> FuturesMarket:createContract
-- -> MarketSerializer toTable/applyTable and save/load, against a fake registry
-- whose titles are not the internal names. Logic evidence only: no native XML.

MDMUtil = { getGameTime = function() return 1000 end, getMonotonicTime = function() return 1000 end }
UPIntegration = { save = function() end, load = function() end, onContractCreated = function() end }
local logged = {}
MDMLog = { info = function(m) logged[#logged + 1] = "I:" .. tostring(m) end, warn = function(m) logged[#logged + 1] = "W:" .. tostring(m) end,
           debug = function() end, error = function(m) logged[#logged + 1] = "E:" .. tostring(m) end }
local function anyLog(sub) for _, l in ipairs(logged) do if l:find(sub, 1, true) then return true end end return false end

-- A registry: rows { index, name (internal), title (this game language) }.
local function registry(rows)
    local byName, byIndex = {}, {}
    for _, r in ipairs(rows) do byName[string.upper(r.name)] = r.index; byIndex[r.index] = r end
    return {
        getFillTypes = function() return rows end,
        getFillTypeByIndex = function(_, i) return byIndex[i] end,
        getFillTypeNameByIndex = function(_, i) return byIndex[i] and byIndex[i].name or nil end,
        getFillTypeIndexByName = function(_, n) if n == nil then return nil end return byName[string.upper(n)] end,
    }
end
local EN = {
    { index = 2,  name = "BARLEY",    title = "Barley" },
    { index = 3,  name = "WHEAT",     title = "Wheat" },
    { index = 12, name = "SUGARBEET", title = "Sugar Beet" },
    { index = 13, name = "ALFALFA",   title = "Alfalfa" },
    { index = 14, name = "DRYGRASS",  title = "Alfalfa" },   -- a second product with the same title
    { index = 15, name = "SILAGE",    title = "Mixed Hay" },
    { index = 16, name = "WINTERHAY", title = "Mixed Hay" },
}
local DE = {
    { index = 2,  name = "BARLEY",    title = "Gerste" },
    { index = 3,  name = "WHEAT",     title = "Weizen" },
    { index = 12, name = "SUGARBEET", title = "Zuckerr\195\188be" },
}

local function newCoordinator()
    local fm = FuturesMarket.new()
    -- The server check (MDMContractRequestEvent.cleanCreateParams) needs a market engine with a quote.
    g_MarketDynamics = { futuresMarket = fm, marketEngine = { getPrice = function() return 0.5 end } }
    return { marketEngine = MarketEngine.new(), futuresMarket = fm, worldEvents = { registry = {}, active = {} }, settings = {} }
end
local sentNames = {}
local realSend = MDMContractRequestEvent.sendToServer
MDMContractRequestEvent.sendToServer = function(action, params)
    sentNames[#sentNames + 1] = params.fillTypeName
    return realSend(action, params)
end
local function createThroughScreen(crop, qty)
    g_server = { broadcastEvent = function() end }
    g_localPlayer = { farmId = 1 }
    local c = newCoordinator()
    MDMMarketScreen:_onContractConfirmed(crop, qty or 1000, 30.0, false, 1)  -- 30.0: fengari integers are 32 bit, the game's are doubles
    local id
    for k in pairs(c.futuresMarket.contracts) do id = k end
    return c, id
end

-- (A) A sugar beet contract made through the real screen path keeps the internal name.
do
    g_fillTypeManager = registry(EN)
    local c, id = createThroughScreen({ idx = 12, title = "Sugar Beet", current = 0.5 }, 5000)
    local k = c.futuresMarket.contracts[id]
    T.eq("A0 the screen itself sends the internal name", sentNames[#sentNames], "SUGARBEET")
    T.eq("A1 the contract stores the internal name, not the title", k.fillTypeName, "SUGARBEET")
    T.eq("A2 with its index", k.fillTypeIndex, 12)

    -- Round trip through the ledger block (the StateLedger path).
    local block = MarketSerializer:toTable(c)
    T.eq("A3 the ledger block carries the internal name", block.contracts[1].fillTypeName, "SUGARBEET")
    local d = newCoordinator()
    T.eq("A4 applied", MarketSerializer:applyTable(d, block), true)
    local back = d.futuresMarket.contracts[id]
    T.eq("A5 the reloaded contract keeps its product", back.fillTypeIndex, 12)
    back.status = "active"; back.delivered = 0; back.deliveryStartTime = 0; back.deliveryTime = 5e9
    d.futuresMarket:onCropDelivered(1, 12, 1000, 0.4)
    T.eq("A6 a 1,000 L sugar beet sale counts on the reloaded contract", back.delivered, 1000)
end

-- (B) An English product whose title equals its internal name after upper-casing is unchanged.
do
    g_fillTypeManager = registry(EN)
    local c, id = createThroughScreen({ idx = 3, title = "Wheat", current = 0.3 })
    T.eq("B1 WHEAT stays WHEAT", c.futuresMarket.contracts[id].fillTypeName, "WHEAT")
end

-- (C) Repair of an OLD save that stored the title (ledger path).
do
    local function oldBlock(name, index)
        return { version = 3, lastGameTime = 5, prices = {}, eventCooldowns = {},
            contracts = { { id = 4, farmId = 1, fillTypeIndex = index, fillTypeName = name, quantity = 1000, lockedPrice = 1, deliveryTime = 9000 } } }
    end
    g_fillTypeManager = registry(EN); logged = {}
    local d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Sugar Beet", 12))
    T.eq("C1 an old title resolves to its product", d.futuresMarket.contracts[4].fillTypeIndex, 12)
    T.eq("C2 the repaired contract gets the internal name", d.futuresMarket.contracts[4].fillTypeName, "SUGARBEET")
    T.ok("C3 the repair is logged", anyLog("saved the display text 'Sugar Beet'"))

    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Sugar Beet", 99))
    T.eq("C4 the title wins over a stale saved index", d.futuresMarket.contracts[4].fillTypeIndex, 12)

    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Alfalfa (alfalfa hay)", 13))
    T.eq("C5 a hint suffix is stripped to the internal name", d.futuresMarket.contracts[4].fillTypeIndex, 13)
    T.eq("C6 and names that product", d.futuresMarket.contracts[4].fillTypeName, "ALFALFA")

    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Mixed Hay (silage)", 16))
    T.eq("C7a a title shared by two products picks the one at the saved index", d.futuresMarket.contracts[4].fillTypeIndex, 16)
    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Mixed Hay", 99))
    T.eq("C7b a shared title with no product at the saved index is not guessed from the title, and an unregistered saved index is not used", d.futuresMarket.contracts[4].fillTypeIndex, nil)

    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("  sugar BEET ", 99))
    T.eq("C14 the title match ignores case and edge spaces", d.futuresMarket.contracts[4].fillTypeIndex, 12)

    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Sugar Beet (sweet)", 99))
    T.eq("C15 a hint suffix is removed before the title match, even with a stale index", d.futuresMarket.contracts[4].fillTypeIndex, 12)
    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("wheat", 3))
    T.eq("C16 a lower-case internal name is stored in the registry's spelling", d.futuresMarket.contracts[4].fillTypeName, "WHEAT")

    -- A save made in German, loaded in an English game: the title matches nothing.
    d = newCoordinator()
    logged = {}
    MarketSerializer:applyTable(d, oldBlock("Zuckerr\195\188be", 12))
    T.eq("C8 another language's title falls back to the saved index", d.futuresMarket.contracts[4].fillTypeIndex, 12)
    T.eq("C9 and the internal name of that index", d.futuresMarket.contracts[4].fillTypeName, "SUGARBEET")
    T.ok("C10 with a warning", anyLog("restored by its saved index"))

    -- A removed mod's product (internal-name shaped) stays unresolved (D7).
    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("GOLD", 12))
    T.eq("C11 an unregistered internal name is never given the saved index", d.futuresMarket.contracts[4].fillTypeIndex, nil)
    T.eq("C12 and keeps its name", d.futuresMarket.contracts[4].fillTypeName, "GOLD")

    -- German game, German title.
    g_fillTypeManager = registry(DE)
    d = newCoordinator()
    MarketSerializer:applyTable(d, oldBlock("Zuckerr\195\188be", 7))
    T.eq("C13 a German title resolves in a German game", d.futuresMarket.contracts[4].fillTypeIndex, 12)
end

-- (D) A German game: create, serialise, reload in German.
do
    g_fillTypeManager = registry(DE)
    local c, id = createThroughScreen({ idx = 12, title = "Zuckerr\195\188be", current = 0.5 })
    T.eq("D1 a German title is stored as the internal name", c.futuresMarket.contracts[id].fillTypeName, "SUGARBEET")
    local d = newCoordinator()
    MarketSerializer:applyTable(d, MarketSerializer:toTable(c))
    T.eq("D2 reload keeps the product", d.futuresMarket.contracts[id].fillTypeIndex, 12)
    T.eq("D3 the display text is the title in this game's language", FuturesMarket.displayName(d.futuresMarket.contracts[id]), "Zuckerr\195\188be")
    -- Another machine, another language, same stored contract.
    g_fillTypeManager = registry(EN)
    T.eq("D4 an English client shows its own title", FuturesMarket.displayName(d.futuresMarket.contracts[id]), "Sugar Beet")
end

-- (E) createContract itself (admin, BetterContracts and other callers pass any name).
do
    g_fillTypeManager = registry(EN); g_server = nil
    local fm = FuturesMarket.new()
    local id = fm:createContract({ farmId = 1, fillTypeIndex = 12, fillTypeName = "Sugar Beet", quantity = 1, lockedPrice = 1, deliveryTimeMs = 9000 })
    T.eq("E1 a caller's title is replaced", fm.contracts[id].fillTypeName, "SUGARBEET")
    id = fm:createContract({ farmId = 1, fillTypeIndex = 77, fillTypeName = "Mystery", quantity = 1, lockedPrice = 1, deliveryTimeMs = 9000 })
    T.eq("E2 an index the registry does not know keeps the given name", fm.contracts[id].fillTypeName, "Mystery")
    T.eq("E3 displayName falls back to the stored name when the index is unknown", FuturesMarket.displayName(fm.contracts[id]), "Mystery")
    T.eq("E4 displayName of nothing", FuturesMarket.displayName(nil), "?")
    T.eq("E5 displayName with no index and no name", FuturesMarket.displayName({}), "?")
end

-- (F) The XML path (save and load) with the same repair.
do
    g_fillTypeManager = registry(EN)
    T.eq("F1 resolveSavedContractFillType on a title", select(1, MarketSerializer.resolveSavedContractFillType("Sugar Beet", 12)), 12)
    T.eq("F2 how: title", select(2, MarketSerializer.resolveSavedContractFillType("Sugar Beet", 5)), "title")
    T.eq("F3 how: name", select(2, MarketSerializer.resolveSavedContractFillType("SUGARBEET", 5)), "name")
    T.eq("F4 how: legacy", select(2, MarketSerializer.resolveSavedContractFillType(nil, 5)), "legacy")
    T.eq("F5 how: unknown for a name-shaped text", select(2, MarketSerializer.resolveSavedContractFillType("GOLD", 5)), "unknown")
    T.eq("F6 how: index for a title-shaped text with no match", select(2, MarketSerializer.resolveSavedContractFillType("Tomato Juice", 12)), "index")
    T.eq("F8 how: index for a one-word text with lower-case letters", select(2, MarketSerializer.resolveSavedContractFillType("Tomato", 12)), "index")
    T.eq("F7 no saved index and no match stays unknown", select(2, MarketSerializer.resolveSavedContractFillType("Tomato Juice", nil)), "unknown")
end

-- (G) The own XML: a screen-made contract survives save and load; an old file with a title is repaired.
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
do
    logged = {}
    g_fillTypeManager = registry(EN)
    g_currentMission = { missionInfo = { savegameDirectory = "save" } }
    getUserProfileAppPath = function() return "profile/" end
    fileExists = function() return true end
    local captured
    XMLFile = { create = function() captured = fakeXML() return captured end, load = function() return captured end }
    local c, id = createThroughScreen({ idx = 12, title = "Sugar Beet", current = 0.5 }, 5000)
    MarketSerializer:save(c)
    T.eq("G1 the XML carries the internal name", captured.store["marketDynamics.futures.contract(0)#fillTypeName"], "SUGARBEET")
    local d = newCoordinator()
    MarketSerializer:load(d)
    local back = d.futuresMarket.contracts[id]
    T.eq("G2 the XML contract keeps its product", back.fillTypeIndex, 12)
    back.deliveryStartTime = 0
    d.futuresMarket:onCropDelivered(1, 12, 1000, 0.4)
    T.eq("G3 a sale counts on the reloaded XML contract", back.delivered, 1000)

    -- An old file whose contract names the title.
    logged = {}
    captured = fakeXML({
        ["marketDynamics#version"] = "2", ["marketDynamics#lastGameTime"] = "5",
        ["marketDynamics.futures.contract(0)#id"] = 4, ["marketDynamics.futures.contract(0)#farmId"] = 1,
        ["marketDynamics.futures.contract(0)#fillTypeIndex"] = 12, ["marketDynamics.futures.contract(0)#fillTypeName"] = "Sugar Beet",
        ["marketDynamics.futures.contract(0)#quantity"] = 1, ["marketDynamics.futures.contract(0)#lockedPrice"] = 1,
        ["marketDynamics.futures.contract(0)#deliveryTime"] = "9000",
    })
    local e = newCoordinator()
    MarketSerializer:load(e)
    T.eq("G4 an old XML title resolves", e.futuresMarket.contracts[4].fillTypeIndex, 12)
    T.eq("G5 and is stored as the internal name", e.futuresMarket.contracts[4].fillTypeName, "SUGARBEET")
    T.ok("G6 the repair is logged", anyLog("saved the display text 'Sugar Beet'"))
    g_currentMission = nil
end
