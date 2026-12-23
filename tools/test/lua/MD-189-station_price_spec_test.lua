-- MD #189 (R-163): each selling station keeps its own price, MarketDynamics multiplies it by R.
--
-- One bar through the real wiring: MarketDynamics' REAL PriceHook class wraps the station's
-- getEffectiveFillTypePrice and sellFillType, the REAL MarketEngine composes the quote and R, and the
-- REAL FuturesMarket records the delivery. Stations are SellingStation benches (the native sale body
-- copied in fixtures/selling_station_native.lua); every sale starts at addFillLevelFromTool, the call
-- UnloadTrigger makes.
--
--!load: tools/test/lua/fixtures/selling_station_native.lua, src/MarketEngine.lua, src/FuturesMarket.lua, src/PriceHook.lua, src/md16/Md16Values.lua, src/md16/Md16Material.lua, src/md16/Md16SaleComponents.lua, src/md16/Md16FuturesPlan.lua, src/md16/Md16Resolvers.lua, src/md16/Md16SalePhase.lua

local WHEAT, BARLEY, SEEDS, POTATO, OATS = 1, 2, 3, 4, 5
local NAMES = { [WHEAT] = "WHEAT", [BARLEY] = "BARLEY", [SEEDS] = "SEEDS", [POTATO] = "POTATO", [OATS] = "OATS" }
local INDEX = {} for i, n in pairs(NAMES) do INDEX[n] = i end

g_server = {}
local balance = 0
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
UPIntegration = { onContractFulfilled = function() end }
MDMContractSyncEvent = { SYNC_UPDATE = 1, sendToClients = function() end }
MoneyType = { OTHER = 0 }
g_localPlayer = nil
-- The filled pallet is hidden in the shop (showInStore false) as the real pioneerPallet.xml is; a wrapper item that shows has no fill units.
-- Buying station provides SEEDS; the store lists a PALLETS item that starts filled with POTATO and one that starts empty (OATS).
local loadingStations = { [{ providedFillTypes = { [SEEDS] = true } }] = true }
g_currentMission = { isServer = true, isClient = false,
    addMoney = function(_self, money) balance = balance + money end,
    storageSystem = { getLoadingStations = function() return loadingStations end } }
g_fillTypeManager = { getFillTypeNameByIndex = function(_self, idx) return NAMES[idx] end,
                      getFillTypeIndexByName = function(_self, n) return INDEX[n] end }
local xmls = { ["pallet/potato.xml"] = { startType = "POTATO", level = 1000 }, ["pallet/oats.xml"] = { startType = "OATS", level = 0 }, ["bag/oats.xml"] = { startType = "BARLEY", level = 800 } }
g_storeManager = { getItems = function() return {
    { xmlFilename = "pallet/potato.xml", categoryNames = { "PALLETS" }, showInStore = false },
    { xmlFilename = "pallet/oats.xml", categoryNames = { "PALLETS" }, showInStore = true },
    { xmlFilename = "bag/oats.xml", categoryNames = { "BIGBAGS" }, showInStore = true },
    { xmlFilename = "tractor.xml", categoryNames = { "TRACTORSS" }, showInStore = true } } end }
local keyOf = {}
function loadXMLFile(_name, path) if xmls[path] then keyOf[path] = path; return path end return 0 end
local function xmlOf(h) return xmls[h] end
function getXMLString(h, key)
    local x = xmlOf(h); if not x then return nil end
    if key:find("fillUnit%(0%)#startFillType") then return x.startType end
    if key:find("fillUnit%(0%)#fillTypes") then return x.startType end
    return nil
end
function getXMLFloat(h, key) local x = xmlOf(h); if x and key:find("fillUnit%(0%)#startFillLevel") then return x.level end return nil end
function delete() end

local function entry(base, current) return { base = base, volatilityFactor = 1, modifiers = {}, current = current, history = {} } end
local engine = setmetatable({ prices = {
    [WHEAT] = entry(2, 2.5), [BARLEY] = entry(2, 2), [SEEDS] = entry(1, 1.5), [POTATO] = entry(1, 1.5), [OATS] = entry(1, 1.5),
} }, { __index = MarketEngine })
local futures = setmetatable({ contracts = {} }, { __index = FuturesMarket })
g_MarketDynamics = { isActive = true, settings = { pricesEnabled = true }, priceModifiers = {}, marketEngine = engine, futuresMarket = futures }

local function station(prices, isServer)
    local st = SellingStation.newBench("s", prices)
    st.isServer = isServer ~= false
    return st
end

-- A. two stations, one market factor
local a, b = station({ [WHEAT] = 0.40 }), station({ [WHEAT] = 0.44 })
T.near('A1 R is current over base', engine:getMarketFactor(WHEAT), 1.25, 1e-12)
T.near('A2 the 0.40 station pays 0.40 x R', a:getEffectiveFillTypePrice(WHEAT), 0.50, 1e-9)
T.near('A3 the 0.44 station pays 0.44 x R', b:getEffectiveFillTypePrice(WHEAT), 0.55, 1e-9)
T.near('A4 the reference price stays the map price times R', engine:getPrice(WHEAT), 2.5, 1e-12)
T.near('A5 R is 1 at a neutral market', station({ [BARLEY] = 0.7 }):getEffectiveFillTypePrice(BARLEY), 0.7, 1e-9)

-- B. cases that return the station price unchanged
T.near('B1 an untracked fill type keeps the station price', station({ [99] = 0.3 }):getEffectiveFillTypePrice(99), 0.3, 1e-12)
g_MarketDynamics.settings.pricesEnabled = false
T.near('B2 Dynamic Prices off keeps the station price', a:getEffectiveFillTypePrice(WHEAT), 0.40, 1e-12)
g_MarketDynamics.settings.pricesEnabled = true
g_MarketDynamics.isActive = false
T.near('B3 MarketDynamics not active keeps the station price', a:getEffectiveFillTypePrice(WHEAT), 0.40, 1e-12)
g_MarketDynamics.isActive = true
engine.prices[WHEAT].base = 0
T.eq('B4 a base of zero gives no factor', engine:getMarketFactor(WHEAT), nil)
T.near('B4a and the station price stands', a:getEffectiveFillTypePrice(WHEAT), 0.40, 1e-12)
engine.prices[WHEAT].base = -1
T.near('B4b a negative base too', a:getEffectiveFillTypePrice(WHEAT), 0.40, 1e-12)
engine.prices[WHEAT].base = 2
T.eq('B5 an unknown fill type has no factor', engine:getMarketFactor(1234), nil)
T.near('B6 a station that returns no price stays at zero', station({}):getEffectiveFillTypePrice(WHEAT), 0, 1e-12)

-- C. the engine's second argument reaches the station
a:getEffectiveFillTypePrice(WHEAT, 7)
T.eq('C1 toolType is forwarded to the station method', a.lastToolType, 7)

-- D. a client returns the streamed price unchanged
local client = station({ [WHEAT] = 0.40 }, false)
T.near('D1 a client does not multiply by R again', client:getEffectiveFillTypePrice(WHEAT), 0.40, 1e-12)

-- E. purchasable fill types never price above their station price while R is above 1
T.near('E1 a buying-station fill type at R 1.5 pays the station price', station({ [SEEDS] = 0.8 }):getEffectiveFillTypePrice(SEEDS), 0.8, 1e-12)
T.near('E2 a fill type a shop pallet starts filled with is capped too', station({ [POTATO] = 0.4 }):getEffectiveFillTypePrice(POTATO), 0.4, 1e-12)
T.near('E3 a pallet that starts empty does not make the fill type purchasable', station({ [OATS] = 0.4 }):getEffectiveFillTypePrice(OATS), 0.6, 1e-9)
T.near('E4 a fill type nobody sells keeps R', station({ [WHEAT] = 0.4 }):getEffectiveFillTypePrice(WHEAT), 0.5, 1e-9)
engine.prices[BARLEY].current = 3
T.near('E4a a big bag template default is not a shop offer: BARLEY keeps R', station({ [BARLEY] = 0.4 }):getEffectiveFillTypePrice(BARLEY), 0.6, 1e-9)
engine.prices[BARLEY].current = 2
engine.prices[SEEDS].current = 0.8
T.near('E5 below the base a purchasable fill type follows R down', station({ [SEEDS] = 0.8 }):getEffectiveFillTypePrice(SEEDS), 0.64, 1e-9)
engine.prices[SEEDS].current = 1.5
loadingStations[{ providedFillTypes = { [OATS] = true } }] = true
T.near('E6 a buying station placed later makes its fill type purchasable', station({ [OATS] = 0.4 }):getEffectiveFillTypePrice(OATS), 0.4, 1e-12)

-- F. MD-16 premium stays a ratio on top of the station price times R
do
    local st = station({ [WHEAT] = 0.40 })
    Md16SalePhase._stack[#Md16SalePhase._stack + 1] = { open = true, consumed = false, station = st, fillTypeIndex = WHEAT, rate = 2.75, baselineRate = 2.5 }
    T.near('F1 ratio 1.10 at R 1.25 on a 0.40 station pays 0.55', st:getEffectiveFillTypePrice(WHEAT), 0.55, 1e-9)
    T.near('F2 the rate is answered once, then the ordinary price', st:getEffectiveFillTypePrice(WHEAT), 0.50, 1e-9)
    Md16SalePhase._stack[#Md16SalePhase._stack] = nil
end

-- F3. the cap takes only R: a premium on a purchasable fill type stays
do
    local st = station({ [SEEDS] = 0.8 })
    Md16SalePhase._stack[#Md16SalePhase._stack + 1] = { open = true, consumed = false, station = st, fillTypeIndex = SEEDS, rate = 1.65, baselineRate = 1.5 }
    T.near('F3 a purchasable fill type at R 1.5 keeps its 1.10 premium on the station price', st:getEffectiveFillTypePrice(SEEDS), 0.88, 1e-9)
    Md16SalePhase._stack[#Md16SalePhase._stack] = nil
end

-- G. a futures delivery records the market's reference price on both stations
do
    local function deliver(price)
        futures.contracts = { [1] = { status = "active", quantity = 5000, delivered = 0, valueReceived = 0, lockedPrice = 3,
                                      farmId = 1, fillTypeIndex = WHEAT, fillTypeName = "WHEAT", deliveryStartTime = 0 } }
        balance = 0
        local st = station({ [WHEAT] = price })
        st:addFillLevelFromTool(1, 1000, WHEAT, nil, nil, nil)
        return futures.contracts[1], balance
    end
    local c40, paid40 = deliver(0.40)
    local c48, paid48 = deliver(0.48)
    T.near('G1 the 0.40 station pays 0.40 x R per litre', paid40, 500, 1e-6)
    T.near('G2 the 0.48 station pays 0.48 x R per litre', paid48, 600, 1e-6)
    T.near('G3 the contract records the reference price at the 0.40 station', c40.valueReceived, 1000 * 2.5, 1e-6)
    T.near('G4 and the same at the 0.48 station', c48.valueReceived, 1000 * 2.5, 1e-6)
end
-- H. with Dynamic Prices off the station paid its own price, and the contract records that
do
    g_MarketDynamics.settings.pricesEnabled = false
    futures.contracts = { [1] = { status = "active", quantity = 5000, delivered = 0, valueReceived = 0, lockedPrice = 3,
                                  farmId = 1, fillTypeIndex = WHEAT, fillTypeName = "WHEAT", deliveryStartTime = 0 } }
    station({ [WHEAT] = 0.40 }):addFillLevelFromTool(1, 1000, WHEAT, nil, nil, nil)
    g_MarketDynamics.settings.pricesEnabled = true
    T.near('H1 Dynamic Prices off: the contract records the station price actually paid', futures.contracts[1].valueReceived, 400, 1e-6)
end

-- I. a mission change does not reuse the old purchasable set; a NaN price gives no factor
do
    local oldSystem = g_currentMission.storageSystem
    g_currentMission.storageSystem = { getLoadingStations = function() return loadingStations end }
    local was = loadingStations
    loadingStations = { [{ providedFillTypes = { [WHEAT] = true } }] = true, [{ providedFillTypes = {} }] = true }  -- same station count as before
    g_currentMission.storageSystem.getLoadingStations = function() return loadingStations end
    engine.prices[WHEAT].current = 3
    T.near('I1 a new mission rebuilds the set: wheat sold there is capped', station({ [WHEAT] = 0.4 }):getEffectiveFillTypePrice(WHEAT), 0.4, 1e-12)
    engine.prices[WHEAT].current = 2.5
    g_currentMission.storageSystem = oldSystem
    loadingStations = was
    engine.prices[WHEAT].current = 0 / 0
    T.eq('I2 a NaN market price gives no factor', engine:getMarketFactor(WHEAT), nil)
    T.near('I2a and the station price stands', station({ [WHEAT] = 0.4 }):getEffectiveFillTypePrice(WHEAT), 0.4, 1e-12)
    engine.prices[WHEAT].current = 2.5
end

-- J. a read made before the shop is loaded does not freeze an incomplete set
do
    local realItems = g_storeManager.getItems
    loadingStations = { [{ providedFillTypes = { [SEEDS] = true } }] = true, [{ providedFillTypes = { [OATS] = true } }] = true, [{ providedFillTypes = {} }] = true }
    g_currentMission.storageSystem = { getLoadingStations = function() return loadingStations end }
    g_storeManager.getItems = function() return {} end
    T.near('J1 shop not loaded: the pallet fill type is not known yet', station({ [POTATO] = 0.4 }):getEffectiveFillTypePrice(POTATO), 0.6, 1e-9)
    g_storeManager.getItems = realItems
    T.near('J2 once the shop is loaded the pallet fill type is capped, with no change in station count', station({ [POTATO] = 0.4 }):getEffectiveFillTypePrice(POTATO), 0.4, 1e-12)
end
