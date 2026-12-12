-- MD-T1: a contract stores the engine's internal fill type name (WHEAT), so every contract
-- message and display reads the title in this machine's language by index.
-- Entry: the real FuturesMarket:recordDelivery (fulfilled message) and checkExpiry (defaulted
-- message), through the real MDMUtil.fillTypeTitle in src/Logger.lua.
--
--!load: src/Logger.lua, src/FuturesMarket.lua

Logging = { info = function() end, warning = function() end, error = function() end }
UPIntegration = { onContractFulfilled = function() end, onContractDefaulted = function() end,
                  getPenaltyModifier = function() return 1 end, onContractCreated = function() end }
MDMContractSyncEvent = { SYNC_UPDATE = 1, sendToClients = function() end }
MoneyType = { OTHER = 0 }
FSBaseMission = { INGAME_NOTIFICATION_OK = 1, INGAME_NOTIFICATION_CRITICAL = 2 }
g_localPlayer = { farmId = 2 }
g_i18n = { formatMoney = function(_s, v) return tostring(v) end }
local notes = {}
g_currentMission = { isServer = true, isClient = true, environment = { currentDay = 5, currentMonotonicDay = 5, dayTime = 0 },
    addMoney = function() end, addIngameNotification = function(_s, _k, msg) notes[#notes + 1] = msg end }
g_fillTypeManager = { getFillTypeByIndex = function(_s, idx) return ({ [11] = { title = "Weizen" } })[idx] end }

T.eq("title: by index, in this machine's language", MDMUtil.fillTypeTitle(11, "WHEAT"), "Weizen")
T.eq("title: an unknown index falls back to the stored name", MDMUtil.fillTypeTitle(99, "WHEAT"), "WHEAT")
T.eq("title: no index falls back to the stored name", MDMUtil.fillTypeTitle(nil, "Sugar Beet"), "Sugar Beet")

local fm = FuturesMarket.new()
local function make(id)
    fm.contracts[id] = { id = id, farmId = 2, fillTypeIndex = 11, fillTypeName = "WHEAT", quantity = 1000, lockedPrice = 1,
        deliveryTime = 4 * 86400000.0, deliveryStartTime = 0, delivered = 0, valueReceived = 0, status = "active" }
end
make(1)
fm:recordDelivery(1, 1000, 1)
T.ok("fulfilled message names the product by its title", notes[1] ~= nil and notes[1]:find("Weizen", 1, true) ~= nil and notes[1]:find("WHEAT", 1, true) == nil, notes[1])
make(2)
fm.contracts[2].deliveryTime = 1                   -- long past on the clock
fm:checkExpiry()
T.ok("defaulted message names the product by its title", notes[2] ~= nil and notes[2]:find("Weizen", 1, true) ~= nil, notes[2])
