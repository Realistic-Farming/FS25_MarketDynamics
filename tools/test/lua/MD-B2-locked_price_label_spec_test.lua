--!load: src/MarketSerializer.lua, src/MarketEngine.lua, src/FuturesMarket.lua, src/MDMHUD.lua, src/gui/MDMContractDialog.lua, src/gui/MDMContractAdminDialog.lua
-- UI audit B2: Contract Details showed "Locked price:  Locked price: 412 / 1,000L". The dialog's
-- layout (xml/gui/MDMContractAdminDialog.xml) has a label cell that reads mdm_admin_price
-- ("Locked price:") and a value cell (admPriceValue). The value cell was filled with
-- mdm_locked_price_fmt, a text that carries its own "Locked price:" label (it belongs to the
-- new-contract summary, which has no label cell). The row read the label twice.
--
-- ENTRY-POINT BAR: the admin dialog's own fill function (_populate) and the new-contract
-- dialog's own _updateSummary, with text elements that record what they are given and the
-- English file's real texts (the runner has no file io).

local EN = {
    mdm_admin_price       = "Locked price:",
    mdm_locked_price_fmt  = "Locked price: %s / 1,000L",
    mdm_current_price_fmt = "Current price:  %s / 1,000L",
    mdm_screen_per_1000l  = "/ 1,000L",
    mdm_delivered_value   = "Delivered value:  %s  (%d%%)",
    mdm_total_value       = "Total value:  ",
    mdm_summary_total     = "Total:  ",
}
g_i18n = {
    getText = function(_, key) return EN[key] or key end,
    formatMoney = function(_, n) return string.format("%d EUR", math.floor(n + 0.5)) end,
    getCurrencySymbol = function() return "EUR" end,
}
MDMUtil = MDMUtil or {}
MDMUtil.getGameTime = function() return 1000 end
MDMUtil.getModText = function(key) return EN[key] end
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }

local function el() return { setText = function(self, s) self.text = s end, setTextColor = function() end } end
local function admin(price)
    return setmetatable({ contract = { id = 1, status = "active", fillTypeName = "WHEAT", quantity = 2000, delivered = 500, lockedPrice = price,
                                       deliveryTime = 10 * 24 * 60 * 60000 },
                          isAdmin = false, admCropValue = el(), admQtyValue = el(), admPriceValue = el(), admDelivValue = el(),
                          admDeadlineValue = el(), admStatusValue = el(), admSumTotal = el(), admSumProgress = el() },
                        { __index = MDMContractAdminDialog })
end
local function count(s, sub)
    local n, i = 0, 1
    while true do
        local a, b = s:find(sub, i, true)
        if not a then return n end
        n, i = n + 1, b + 1
    end
end

local a = admin(0.412)
local ok, err = pcall(a._populate, a)
T.eq("B2-1 [entry point] the admin dialog fills its rows", tostring(ok) .. "/" .. tostring(err), "true/nil")
T.eq("B2-2 NAMED: the value cell is the amount and the unit, no label (412 per 1,000L)", tostring(a.admPriceValue.text), "412 EUR / 1,000L")
T.eq("B2-3 label cell plus value cell show 'Locked price' once", count(EN.mdm_admin_price .. " " .. tostring(a.admPriceValue.text), "Locked price"), 1)
T.ok("B2-4 the value cell does not start with the label text", tostring(a.admPriceValue.text):sub(1, #"Locked price") ~= "Locked price")
T.ok("B2-5 the value cell keeps the unit", tostring(a.admPriceValue.text):find("/ 1,000L", 1, true) ~= nil)

-- Edge: no price on the contract (nil) reads 0, not a crash; the key text missing falls back to the unit.
local z = admin(nil)
pcall(z._populate, z)
T.eq("B2-6 a contract with no locked price reads 0 per 1,000L", tostring(z.admPriceValue.text), "0 EUR / 1,000L")
MDMUtil.getModText = function() return nil end
local f = admin(0.5)
pcall(f._populate, f)
T.eq("B2-7 with the unit text missing the cell still carries a unit", tostring(f.admPriceValue.text), "500 EUR / 1,000L")
MDMUtil.getModText = function(key) return EN[key] end

-- The unit is the translated one (German writes "/ 1.000 l"), not a fixed English text and not the per-head unit.
EN.mdm_screen_per_1000l, EN.mdm_screen_per_head = "/ 1.000 l", "/ Kopf"
local g = admin(0.412)
pcall(g._populate, g)
T.eq("B2-10 the value cell carries the language's own per-1,000 L unit", tostring(g.admPriceValue.text), "412 EUR / 1.000 l")
EN.mdm_screen_per_1000l, EN.mdm_screen_per_head = "/ 1,000L", nil

-- Invariant: the new-contract summary line keeps its own label (it has no label cell).
local d = setmetatable({ commodities = { { title = "Wheat", current = 0.25, base = 0.25 } }, selectedCropIdx = 1, selectedQty = 2000,
                         selectedDelivDays = 30, cropNameEl = el(), cropPriceEl = el(), cropChangeEl = el(), sumCrop = el(), sumQty = el(),
                         sumLocked = el(), sumTotal = el(), sumDeadline = el(), sumPenalty = el(), signalText = el() }, { __index = MDMContractDialog })
local dok = pcall(d._updateSummary, d)
T.ok("B2-8 the new-contract summary runs", dok)
T.eq("B2-9 INVARIANT: the new-contract summary line still carries its label", tostring(d.sumLocked.text), "Locked price: 250 EUR / 1,000L")
