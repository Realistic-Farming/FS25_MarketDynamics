--!load: src/MarketSerializer.lua, src/MarketEngine.lua, src/FuturesMarket.lua, src/gui/SettingsUI.lua, src/gui/MDMEventSettingsDialog.lua, src/gui/MdRfPdaGuest.lua
-- MD-E8: "Rare" event frequency is 0.5 (maintainer decision R-161, 2026-12-15).
--
-- Before: choosing Rare in F5 set 0.15 while the event dialog set 0.4; the F5 panel found
-- the current option by exact equality, which a saved 32-bit float (0.15 reads back as
-- 0.15000000596) never matches, so a reload showed the first option, and "15%" of the
-- futures penalty showed as "8%".
-- Now: F5, the event dialog and the Esc card use 0.5, a saved 0.15 or 0.4 is read as
-- Rare (0.5), and the panel matches options within a tolerance.
--
-- Entry points: the real MDMSettingsPanel click handler and multi-control drawing, the
-- real MarketSerializer save and load against a fake XML store, the real event dialog's
-- onFreqRareClick, and the real Esc guest's onLightTick on its Events page. The labels
-- are read from the text the controls are given. No game rendering is proved.

MDMUtil = { getGameTime = function() return 1000 end, getMonotonicTime = function() return 1000 end }
UPIntegration = { save = function() end, load = function() end,
                  getPenaltyModifier = function() return 1 end }
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
g_fillTypeManager = nil
MoneyType = MoneyType or { OTHER = 1 }
RenderText = { ALIGN_LEFT = 0, ALIGN_CENTER = 1, ALIGN_RIGHT = 2 }

local F32_015 = 0.15000000596046448   -- 0.15 stored as a 32-bit float
local F32_04  = 0.4000000059604645    -- 0.4 stored as a 32-bit float
local F32_05  = 0.5

-- ── the real F5 panel ──────────────────────────────────────
local function newPanel(settings)
  local panel = setmetatable({ settings = settings, drawn = {} }, { __index = MDMSettingsPanel })
  panel.hitTest = function() return false end
  panel.drawRect = function() end
  panel.registerClick = function() end
  panel.drawText = function(_, _, _, _, text) panel.drawn[#panel.drawn + 1] = text end
  return panel
end
local function labelOf(settings, id)
  local panel = newPanel(settings)
  panel:drawMultiControl(0.9, 0.5, id, false)
  return panel.drawn[2]
end

local s = { eventFrequency = 1.0 }
local panel = newPanel(s)
panel:handleClick("multi_prev", { id = "eventFrequency", dir = -1 })
T.near("A1 previous from Normal sets Rare to 0.5", s.eventFrequency, 0.5)
panel:handleClick("multi_next", { id = "eventFrequency", dir = 1 })
T.near("A2 next from Rare is Normal", s.eventFrequency, 1.0)
panel:handleClick("multi_next", { id = "eventFrequency", dir = 1 })
T.near("A3 next from Normal is Frequent (2.0)", s.eventFrequency, 2.0)
panel:handleClick("multi_next", { id = "eventFrequency", dir = 1 })
T.near("A4 next from Frequent wraps to Rare (0.5)", s.eventFrequency, 0.5)

T.eq("A5 0.5 shows Rare", labelOf({ eventFrequency = 0.5 }, "eventFrequency"), "mdm_freq_rare")
T.eq("A6 the 32-bit 0.5 shows Rare", labelOf({ eventFrequency = F32_05 }, "eventFrequency"), "mdm_freq_rare")
T.eq("A7 1.0 shows Normal", labelOf({ eventFrequency = 1.0 }, "eventFrequency"), "mdm_freq_normal")
T.eq("A8 2.0 shows Frequent", labelOf({ eventFrequency = 2.0 }, "eventFrequency"), "mdm_freq_frequent")

T.eq("A9 a value that is no option (0.7 from the settings hub) shows the first option",
  labelOf({ eventFrequency = 0.7 }, "eventFrequency"), "mdm_freq_rare")

-- the second defect: a reloaded 0.15 futures penalty must show "15%"
T.eq("B1 the 32-bit 0.15 penalty shows 15%", labelOf({ futuresPenalty = F32_015 }, "futuresPenalty"), "15%")
T.eq("B2 0.08 shows 8%", labelOf({ futuresPenalty = 0.08 }, "futuresPenalty"), "8%")
T.eq("B3 0.25 shows 25%", labelOf({ futuresPenalty = 0.25 }, "futuresPenalty"), "25%")
local sp = { futuresPenalty = F32_015 }
newPanel(sp):handleClick("multi_next", { id = "futuresPenalty", dir = 1 })
T.near("B4 next from the 32-bit 0.15 penalty is 0.25", sp.futuresPenalty, 0.25)
local sp2 = { futuresPenalty = F32_015 }
newPanel(sp2):handleClick("multi_prev", { id = "futuresPenalty", dir = -1 })
T.near("B5 previous from the 32-bit 0.15 penalty is 0.08", sp2.futuresPenalty, 0.08)

-- ── the real serializer load ───────────────────────────────
local function fakeXML(store)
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
local function coordinator()
  return { marketEngine = MarketEngine.new(), futuresMarket = { contracts = {}, nextId = 1 },
           worldEvents = { registry = {}, active = {} }, settings = { eventFrequency = 1.0 } }
end
g_currentMission = { missionInfo = { savegameDirectory = "save" }, isServer = true, isClient = true }
getUserProfileAppPath = function() return "profile/" end
fileExists = function() return true end
local captured
XMLFile = { create = function() captured = fakeXML({}) return captured end, load = function() return captured end }

local function loadFreq(value)
  captured = fakeXML({ ["marketDynamics#version"] = "2", ["marketDynamics#lastGameTime"] = "5",
                       ["marketDynamics.settings#eventFrequency"] = value })
  local c = coordinator()
  MarketSerializer:load(c)
  return c.settings.eventFrequency
end
T.near("C1 a saved 32-bit 0.15 loads as Rare (0.5)", loadFreq(F32_015), 0.5)
T.near("C2 a saved exact 0.15 loads as Rare (0.5)", loadFreq(0.15), 0.5)
T.near("C3 a saved exact 0.4 loads as Rare (0.5)", loadFreq(0.4), 0.5)
T.near("C3b a saved 32-bit 0.4 loads as Rare (0.5)", loadFreq(F32_04), 0.5)
T.near("C4 a saved 1.0 stays Normal", loadFreq(1.0), 1.0)
T.near("C5 a saved 2.0 stays Frequent", loadFreq(2.0), 2.0)
T.near("C6 a saved 0.5 stays 0.5", loadFreq(0.5), 0.5)
T.near("C6b a custom 0.7 from the settings hub stays 0.7", loadFreq(0.7), 0.7)
T.near("C6c a custom 0.45 from the settings hub stays 0.45", loadFreq(0.45), 0.45, 1e-6)
T.near("C7 a custom 0.2 from the settings hub stays 0.2", loadFreq(0.2), 0.2)

T.near("C10 a saved 0 is ignored and keeps the default", loadFreq(0), 1.0)
T.near("C11 a saved negative value is ignored and keeps the default", loadFreq(-1), 1.0)

-- an old save with no value keeps the default
captured = fakeXML({ ["marketDynamics#version"] = "2", ["marketDynamics#lastGameTime"] = "5" })
local c0 = coordinator()
MarketSerializer:load(c0)
T.near("C8 a save with no value keeps the default 1.0", c0.settings.eventFrequency, 1.0)

-- the Rare pick survives a save and a load, and the panel still shows Rare
local sv = coordinator()
sv.settings.eventFrequency = 0.5
MarketSerializer:save(sv)
local back = coordinator()
MarketSerializer:load(back)
T.eq("C9 Rare survives a save and a load and shows Rare", labelOf(back.settings, "eventFrequency"), "mdm_freq_rare")

-- ── the real event dialog and the real Esc guest ───────────
MDMSettingsSyncEvent = { sendToClients = function() end, sendToServer = function() end }
local function dialogEl()
  return { setImageColor = function(self, _, r, g, b, a) self.colour = { r, g, b, a } end,
           setTextColor = function(self, r) self.r = r end, setDisabled = function() end }
end
g_MarketDynamics = { settings = { eventFrequency = 1.0, eventsEnabled = true } }
local dlg = setmetatable({ freqRareTxt = dialogEl(), freqNormalTxt = dialogEl(), freqHighTxt = dialogEl() },
                         { __index = MDMEventSettingsDialog })
dlg:onFreqRareClick()
T.near("D1 the event dialog's Rare button sets 0.5", g_MarketDynamics.settings.eventFrequency, 0.5)
T.eq("D2 the dialog lights Rare at 0.5", dlg.freqRareTxt.r, 1.0)
T.eq("D3 the dialog does not light Frequent at 0.5", dlg.freqHighTxt.r, 0.5)
g_MarketDynamics.settings.eventFrequency = 0.4
dlg:_refreshGlobal()
T.eq("D4 0.4 is no longer the dialog's Rare", dlg.freqRareTxt.r, 0.5)

g_inGameMenu = { menuRealisticFarming = { mdSubPageIndex = 2 } }
local function escLabel(freq)
  g_MarketDynamics = { settings = { eventFrequency = freq } }
  local line = { setText = function(self, t) self.text = t end }
  local container = { getDescendantById = function(_, id) if id == "mdEsFreq" then return line end return nil end }
  MdRfPdaGuest.onLightTick(container)
  return line.text
end
T.eq("E1 the Esc card reads Rare at 0.5", escLabel(0.5), "Frequency: Rare")
T.eq("E2 the Esc card reads Normal at 1.0", escLabel(1.0), "Frequency: Normal")
T.eq("E3 the Esc card reads Frequent at 2.0", escLabel(2.0), "Frequency: Frequent")
g_inGameMenu = nil
g_currentMission = nil
