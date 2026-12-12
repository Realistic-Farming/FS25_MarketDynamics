--!load: src/MarketSerializer.lua, src/MarketEngine.lua, src/FuturesMarket.lua, src/MDMHUD.lua, src/gui/MDMContractDialog.lua, src/gui/MdRfPdaGuest.lua
-- UI audit B6: the new-contract summary said "Default penalty: 15% on unfulfilled qty" whatever the
-- "Default Penalty" setting (futuresPenalty: 8%, 15% or 25%) was. The settlement reads the setting
-- (FuturesMarket, `basePenalty = settings.futuresPenalty`), so with 8% or 25% the hint was false.
-- The hint now reads the same setting.
--
-- ENTRY-POINT BAR: the contract dialog's own _updateSummary, and the Esc PDA guest card's own
-- onNcQty (which repaints the New Contract card, hint included), with text elements that record
-- what they are given and the English file's real texts. The setting is changed on
-- g_MarketDynamics.settings the way the settings screen and the server sync change it.

local EN = {
    mdm_default_penalty      = "Default Penalty",
    mdm_default_penalty_hint = "Default penalty: 15% on unfulfilled qty",
    mdm_locked_price_fmt     = "Locked price: %s / 1,000L",
    mdm_current_price_fmt    = "Current price:  %s / 1,000L",
}
g_i18n = {
    getText = function(_, key) return EN[key] or key end,
    formatMoney = function(_, n) return string.format("%d EUR", math.floor(n + 0.5)) end,
    getCurrencySymbol = function() return "EUR" end,
}
MDMUtil = MDMUtil or {}
MDMUtil.getGameTime = function() return 1000 end
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }

local function el() return { setText = function(self, s) self.text = s end, setTextColor = function() end } end

local function dialogHint(settings)
    if settings == false then g_MarketDynamics = nil else g_MarketDynamics = { settings = settings } end
    local d = setmetatable({ commodities = { { title = "Wheat", current = 0.25, base = 0.25 } }, selectedCropIdx = 1, selectedQty = 2000,
                             selectedDelivDays = 30, cropNameEl = el(), cropPriceEl = el(), cropChangeEl = el(), sumCrop = el(), sumQty = el(),
                             sumLocked = el(), sumTotal = el(), sumDeadline = el(), sumPenalty = el(), signalText = el() }, { __index = MDMContractDialog })
    local ok, err = pcall(d._updateSummary, d)
    if not ok then return "ERR " .. tostring(err) end
    return d.sumPenalty.text
end

local function guestHint(settings)
    g_MarketDynamics = { settings = settings, futuresMarket = {}, marketEngine = { prices = {} } }
    local hint = { setText = function(self, s) self.text = s end }
    local container = { getDescendantById = function(_, id) if id == "mdNcHint" then return hint end return nil end }
    local ok, err = pcall(MdRfPdaGuest.onNcQty, container, { id = "mdNcQty500" })
    if not ok then return "ERR " .. tostring(err) end
    return hint.text
end

for _, row in ipairs({ { 0.08, "8%" }, { 0.15, "15%" }, { 0.25, "25%" } }) do
    local rate, pct = row[1], row[2]
    T.eq("B6 dialog: setting " .. pct .. " reads " .. pct, dialogHint({ futuresPenalty = rate }), "Default Penalty: " .. pct)
    T.eq("B6 guest card: setting " .. pct .. " reads " .. pct, guestHint({ futuresPenalty = rate }), "Default Penalty: " .. pct)
end

-- The change reaches an open dialog: same dialog, setting changed, repaint.
g_MarketDynamics = { settings = { futuresPenalty = 0.15 } }
local d = setmetatable({ commodities = { { title = "Wheat", current = 0.25, base = 0.25 } }, selectedCropIdx = 1, selectedQty = 2000,
                         selectedDelivDays = 30, cropNameEl = el(), cropPriceEl = el(), cropChangeEl = el(), sumCrop = el(), sumQty = el(),
                         sumLocked = el(), sumTotal = el(), sumDeadline = el(), sumPenalty = el(), signalText = el() }, { __index = MDMContractDialog })
d:_updateSummary()
g_MarketDynamics.settings.futuresPenalty = 0.25
d:_updateSummary()
T.eq("B6 a setting change shows on the next repaint", d.sumPenalty.text, "Default Penalty: 25%")

-- Edge cases.
T.eq("B6 float32 round trip (the sync sends 0.08 as a 32-bit float: 0.0799999982) still reads 8%",
    dialogHint({ futuresPenalty = 0.0799999982 }), "Default Penalty: 8%")
T.eq("B6 Settings Hub value 0.125 rounds to 13%, a whole number", dialogHint({ futuresPenalty = 0.125 }), "Default Penalty: 13%")
T.eq("B6 0.151 rounds down to 15%, not up", dialogHint({ futuresPenalty = 0.151 }), "Default Penalty: 15%")
T.eq("B6 guest card: float32 0.08 reads 8%", guestHint({ futuresPenalty = 0.0799999982 }), "Default Penalty: 8%")
T.eq("B6 guest card: 0.125 rounds to 13%", guestHint({ futuresPenalty = 0.125 }), "Default Penalty: 13%")
T.eq("B6 guest card: 0.151 rounds to 15%", guestHint({ futuresPenalty = 0.151 }), "Default Penalty: 15%")
T.eq("B6 a penalty of 0 reads 0% (the Hub allows 0 to 1)", dialogHint({ futuresPenalty = 0 }), "Default Penalty: 0%")
T.eq("B6 a penalty of 1 reads 100%", dialogHint({ futuresPenalty = 1 }), "Default Penalty: 100%")
T.eq("B6 no setting value falls back to the default the settlement uses (15%)", dialogHint({}), "Default Penalty: 15%")
T.eq("B6 no mod instance yet falls back to 15%", dialogHint(false), "Default Penalty: 15%")
T.eq("B6 guest card with no setting value falls back to 15%", guestHint({}), "Default Penalty: 15%")
