--!load: src/events/MDMSettingsSyncEvent.lua, src/gui/SettingsUI.lua
-- a received settings sync must change the one live settings table, not replace it.
-- The F5 panel holds that table (MDMSettingsPanel.new(self.settings)); a replaced table left
-- the panel showing old values and sent its edits to a table nobody reads. Every call goes
-- through the real MDMSettingsSyncEvent writeStream/readStream/run and the real panel.
-- Logic evidence only: no native multiplayer, no GIANTS Event framing.

MDMLog = MDMLog or { info=function() end, warn=function() end, debug=function() end, error=function() end }

local function localSettings()
    return {
        pricesEnabled = true, debugMode = false, eventsEnabled = true, eventFrequency = 1.0,
        futuresPenalty = 0.15, showEventNotifications = true, eventNotificationBanner = false,
        showContractHUD = false, useRealDays = false, experimentalSystems = false,
        disabledEvents = {}, eventCustomFillTypes = {},
    }
end

-- Deliver `remote` (a settings table on the sending side) to the receiver through the wire.
local function deliver(remote, connection)
    local stream = _sfMockStream()
    MDMSettingsSyncEvent.new(remote, 1.5):writeStream(stream, nil)
    local ev = MDMSettingsSyncEvent.emptyNew()
    ev:readStream(stream, connection)
    return stream, ev
end

local function remoteSettings()
    return {
        pricesEnabled = false, debugMode = true, eventsEnabled = false, eventFrequency = 2.0,
        futuresPenalty = 0.4, showEventNotifications = false, eventNotificationBanner = true,
        showContractHUD = true, useRealDays = true, experimentalSystems = true,
        disabledEvents = { Drought = true }, eventCustomFillTypes = { Drought = { "WHEAT" } },
    }
end

-- ── A: client branch (g_server == nil) ─────────────────────
do
    g_server = nil
    local live = localSettings()
    g_MarketDynamics = { settings = live, marketEngine = { volatilityScale = 1.0 } }
    g_MarketDynamics.settingsPanel = MDMSettingsPanel.new(g_MarketDynamics.settings)
    local panel = g_MarketDynamics.settingsPanel

    MDMLog.debugEnabled = false
    local stream = deliver(remoteSettings(), nil)
    T.eq("A1b the logger keeps this player's own debugMode, not the sender's", MDMLog.debugEnabled, false)
    T.eq("A1 wire drained with no type error", stream.typeErrors + stream.underflows, 0)
    T.ok("A2 the live table is still the same table", g_MarketDynamics.settings == live)
    T.ok("A3 panel and coordinator still share one table", panel.settings == g_MarketDynamics.settings)
    T.eq("A4 panel shows the received eventsEnabled", panel:getValue("eventsEnabled"), false)
    T.near("A5 panel shows the received eventFrequency", panel:getValue("eventFrequency"), 2.0, 1e-9)
    T.eq("A6 pricesEnabled received", live.pricesEnabled, false)
    T.eq("A7 useRealDays received", live.useRealDays, true)
    T.near("A8 futuresPenalty received", live.futuresPenalty, 0.4, 1e-9)
    T.eq("A9 experimentalSystems received", live.experimentalSystems, true)
    T.eq("A10 disabledEvents received", live.disabledEvents.Drought, true)
    T.eq("A11 eventCustomFillTypes received", (live.eventCustomFillTypes.Drought or {})[1], "WHEAT")
    T.near("A12 volatilityScale applied", g_MarketDynamics.marketEngine.volatilityScale, 1.5, 1e-9)

    -- the panel's own edit lands in the table the game reads
    panel:requestChange("futuresPenalty", 0.25)
    T.near("A13 panel edit after a sync reaches the coordinator table", g_MarketDynamics.settings.futuresPenalty, 0.25, 1e-9)

    -- personal keys stay as this player set them
    T.eq("A14 showContractHUD kept (local false, remote true)", live.showContractHUD, false)
    T.eq("A15 debugMode kept", live.debugMode, false)
    T.eq("A16 showEventNotifications kept", live.showEventNotifications, true)
    T.eq("A17 eventNotificationBanner kept", live.eventNotificationBanner, false)

    -- identity holds across many syncs
    for i = 1, 5 do
        local r = remoteSettings(); r.eventFrequency = i
        deliver(r, nil)
    end
    T.ok("A18 identity after 5 more syncs", g_MarketDynamics.settings == live and panel.settings == live)
    T.near("A19 last sync wins", panel:getValue("eventFrequency"), 5, 1e-9)
end

-- ── B: server branch (authorized client change) ────────────
do
    local broadcasts = {}
    g_server = { broadcastEvent = function(_, ev, toSelf, skip) broadcasts[#broadcasts + 1] = ev end }
    local sent = {}
    local conn = { sendEvent = function(_, ev) sent[#sent + 1] = ev end }
    g_currentMission = { userManager = { getUserIdByConnection = function() return 7 end,
                                         getMasterUserId = function() return 7 end } }
    g_farmManager = { getFarmByUserId = function() return { isUserFarmManager = function() return true end } end }

    local live = localSettings()
    g_MarketDynamics = { settings = live, marketEngine = { volatilityScale = 1.0 } }
    g_MarketDynamics.settingsPanel = MDMSettingsPanel.new(g_MarketDynamics.settings)
    local panel = g_MarketDynamics.settingsPanel

    deliver(remoteSettings(), conn)
    T.ok("B1 server keeps the same live table", g_MarketDynamics.settings == live and panel.settings == live)
    T.eq("B2 host panel shows the client admin's eventsEnabled", panel:getValue("eventsEnabled"), false)
    T.near("B3 futuresPenalty accepted", live.futuresPenalty, 0.4, 1e-9)
    T.eq("B4 host personal showContractHUD kept", live.showContractHUD, false)
    T.eq("B5 host personal debugMode kept", live.debugMode, false)
    T.eq("B6 one broadcast to the other clients", #broadcasts, 1)
    panel:requestChange("eventFrequency", 3.0)
    T.near("B7 host panel edit reaches the coordinator table", g_MarketDynamics.settings.eventFrequency, 3.0, 1e-9)
    g_server = nil
    g_currentMission = nil
    g_farmManager = nil
end

-- ── C: edge cases ──────────────────────────────────────────
do
    g_server = nil
    -- no coordinator: run returns, no error
    g_MarketDynamics = nil
    local ok = pcall(function() deliver(remoteSettings(), nil) end)
    T.ok("C1 no coordinator is a no-op", ok)
    -- coordinator with no settings table: no error
    g_MarketDynamics = {}
    ok = pcall(function() deliver(remoteSettings(), nil) end)
    T.ok("C2 coordinator without settings is a no-op", ok)
    -- the wire always carries every key; a partial table only happens in a direct call, and
    -- a key it lacks keeps its live value.
    T.ok("C0 applyServerWide exists", MDMSettingsSyncEvent.applyServerWide ~= nil)
    if not MDMSettingsSyncEvent.applyServerWide then return end
    local t = localSettings()
    MDMSettingsSyncEvent.applyServerWide(t, { eventsEnabled = false })
    T.eq("C3 given key copied", t.eventsEnabled, false)
    T.eq("C4 personal key untouched by a partial table", t.showContractHUD, false)
    T.near("C4b server-wide key the table lacks keeps its live value", t.eventFrequency, 1.0, 1e-9)
    T.ok("C4c disabledEvents the table lacks stays a table", type(t.disabledEvents) == "table")
    -- table values are copies: editing the live table must not edit the event's data
    local ev = { disabledEvents = { Drought = true }, eventCustomFillTypes = { Drought = { "WHEAT" } } }
    local t2 = localSettings()
    MDMSettingsSyncEvent.applyServerWide(t2, ev)
    t2.disabledEvents.Flood = true
    t2.eventCustomFillTypes.Drought[2] = "BARLEY"
    T.eq("C4d live edit of disabledEvents does not reach the event", ev.disabledEvents.Flood, nil)
    T.eq("C4e live edit of a fill-type list does not reach the event", #ev.eventCustomFillTypes.Drought, 1)
    MDMSettingsSyncEvent.applyServerWide(nil, {})
    MDMSettingsSyncEvent.applyServerWide(t, nil)
    T.ok("C5 nil arguments tolerated", true)
    -- key lists partition the wire's settings
    local seen = {}
    for _, k in ipairs(MDMSettingsSyncEvent.SERVER_WIDE_KEYS) do seen[k] = (seen[k] or 0) + 1 end
    for _, k in ipairs(MDMSettingsSyncEvent.PERSONAL_KEYS) do seen[k] = (seen[k] or 0) + 1 end
    local all, n = true, 0
    for k, _ in pairs(remoteSettings()) do n = n + 1; if seen[k] ~= 1 then all = false end end
    T.ok("C6 every setting is exactly one of server-wide or personal", all)
    T.eq("C7 key lists cover exactly the settings", #MDMSettingsSyncEvent.SERVER_WIDE_KEYS + #MDMSettingsSyncEvent.PERSONAL_KEYS, n)
end
