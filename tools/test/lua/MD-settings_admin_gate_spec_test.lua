--!load: src/events/MDMSettingsSyncEvent.lua
-- Only a server admin may change the server-wide settings. The server used to accept a sync
-- from any farm manager, and every farm owner is the manager of his own farm. Every call goes
-- through the real MDMSettingsSyncEvent writeStream, readStream and run, with a stubbed
-- user manager and connection. Logic evidence only: no native multiplayer, no real user manager.

MDMLog = MDMLog or { info=function() end, warn=function() end, debug=function() end, error=function() end }

local function localSettings()
    return {
        pricesEnabled = true, debugMode = false, eventsEnabled = true, eventFrequency = 1.0,
        futuresPenalty = 0.15, showEventNotifications = true, eventNotificationBanner = false,
        showContractHUD = true, useRealDays = false, experimentalSystems = false,
        disabledEvents = {}, eventCustomFillTypes = {},
    }
end

local function attempt(penalty)
    local s = localSettings()
    s.futuresPenalty = penalty
    s.eventsEnabled = false
    s.pricesEnabled = false
    return s
end

-- A server with a connection. `user` is what the user manager returns for it.
-- opts.isServer: the connection is the host's own. opts.managerOfFarm2: the user manages farm 2.
local function setup(user, opts)
    opts = opts or {}
    local rec = { broadcasts = 0, sent = {} }
    g_server = { broadcastEvent = function() rec.broadcasts = rec.broadcasts + 1 end }
    local conn = {
        getIsServer = function() return opts.isServer == true end,
        sendEvent = function(_, ev) rec.sent[#rec.sent + 1] = ev end,
    }
    g_currentMission = { userManager = {
        getUserIdByConnection = function() if opts.throws then error("no user manager") end return user and 7 or nil end,
        getUserByConnection = function() if opts.throws then error("no user manager") end return user end,
        getMasterUserId = function() return 99 end,
    } }
    g_farmManager = { getFarmByUserId = function() return { isUserFarmManager = function() return opts.managerOfFarm2 == true end } end }
    rec.live = localSettings()
    g_MarketDynamics = { settings = rec.live, marketEngine = { volatilityScale = 1.0 } }
    return rec, conn
end

local function send(settings, conn)
    local stream = _sfMockStream()
    MDMSettingsSyncEvent.new(settings, 2.0):writeStream(stream, nil)
    local ev = MDMSettingsSyncEvent.emptyNew()
    ev:readStream(stream, conn)
end

local function master() return { getIsMasterUser = function() return true end } end
local function plain() return { getIsMasterUser = function() return false end } end

-- A: a farm manager who is not an admin is refused
do
    local rec, conn = setup(plain(), { managerOfFarm2 = true })
    send(attempt(0), conn)
    T.near("A1 futuresPenalty stays 0.15", rec.live.futuresPenalty, 0.15, 1e-9)
    T.eq("A2 eventsEnabled stays true", rec.live.eventsEnabled, true)
    T.eq("A3 pricesEnabled stays true", rec.live.pricesEnabled, true)
    T.near("A4 volatilityScale unchanged", g_MarketDynamics.marketEngine.volatilityScale, 1.0, 1e-9)
    T.eq("A5 nothing broadcast to the other clients", rec.broadcasts, 0)
    T.eq("A6 the sender gets the server's settings back", #rec.sent, 1)
    T.near("A7 what is sent back is the server's penalty", rec.sent[1] and rec.sent[1].settings.futuresPenalty or -1, 0.15, 1e-9)
end

-- B: a master user is accepted, every server-wide field changes
do
    local rec, conn = setup(master())
    send(attempt(0.4), conn)
    T.near("B1 futuresPenalty accepted", rec.live.futuresPenalty, 0.4, 1e-9)
    T.eq("B2 eventsEnabled accepted", rec.live.eventsEnabled, false)
    T.eq("B3 pricesEnabled accepted", rec.live.pricesEnabled, false)
    T.near("B4 volatilityScale accepted", g_MarketDynamics.marketEngine.volatilityScale, 2.0, 1e-9)
    T.eq("B5 one broadcast", rec.broadcasts, 1)
    T.eq("B6 nothing sent back", #rec.sent, 0)
end

-- C: a farm manager who is also the master user is accepted (the manager flag does not matter)
do
    local rec, conn = setup(master(), { managerOfFarm2 = true })
    send(attempt(0.3), conn)
    T.near("C1 accepted", rec.live.futuresPenalty, 0.3, 1e-9)
end

-- D: the host's own connection is accepted, with or without a user
do
    local rec, conn = setup(nil, { isServer = true })
    send(attempt(0.2), conn)
    T.near("D1 host connection accepted", rec.live.futuresPenalty, 0.2, 1e-9)
    T.eq("D2 host connection broadcast", rec.broadcasts, 1)
end

-- E: a sender that cannot be identified is refused, and an error in the user manager is contained
do
    local rec, conn = setup(nil)
    send(attempt(0.5), conn)
    T.near("E1 no user for the connection: refused", rec.live.futuresPenalty, 0.15, 1e-9)
    T.eq("E2 no user: refused sender is answered", #rec.sent, 1)

    local rec2, conn2 = setup(master(), { throws = true })
    local warned = {}
    local oldWarn = MDMLog.warn
    MDMLog.warn = function(m) warned[#warned + 1] = m end
    local ok = pcall(send, attempt(0.5), conn2)
    MDMLog.warn = oldWarn
    local sawFailure = false
    for _, m in ipairs(warned) do if tostring(m):find("admin check failed", 1, true) then sawFailure = true end end
    T.ok("E3b the failure of the admin check is logged", sawFailure)
    T.ok("E3 a failing user manager does not raise", ok)
    T.near("E4 a failing user manager refuses", rec2.live.futuresPenalty, 0.15, 1e-9)

    local rec3, conn3 = setup({ getIsMasterUser = function() return nil end })
    send(attempt(0.5), conn3)
    T.near("E5 an answer that is not true refuses", rec3.live.futuresPenalty, 0.15, 1e-9)

    local rec4, conn4 = setup({ isMasterUser = true })   -- a user object with the flag but no getter
    send(attempt(0.5), conn4)
    T.near("E6 a user object that cannot answer is refused", rec4.live.futuresPenalty, 0.15, 1e-9)
end

-- F: a refused sender cannot change the personal keys of the server either, and a later admin
--    change still works (the refusal leaves no state)
do
    local rec, conn = setup(plain(), { managerOfFarm2 = true })
    local s = attempt(0.5); s.showContractHUD = false; s.experimentalSystems = true
    send(s, conn)
    T.eq("F1 experimentalSystems stays false", rec.live.experimentalSystems, false)
    T.eq("F2 showContractHUD stays true", rec.live.showContractHUD, true)
    g_currentMission.userManager.getUserByConnection = function() return master() end
    send(attempt(0.5), conn)
    T.near("F3 the same connection is accepted once it is an admin", rec.live.futuresPenalty, 0.5, 1e-9)
end

-- G: the admin test itself
do
    T.eq("G1 no connection is not an admin", MDMSettingsSyncEvent.isAdminConnection(nil), false)
    g_currentMission = nil
    T.eq("G2 no mission is not an admin, and no error", MDMSettingsSyncEvent.isAdminConnection({ getIsServer = function() return false end }), false)
    T.eq("G3 no mission: no sender id", MDMSettingsSyncEvent.getSenderUserId({}), nil)
end

g_server = nil
g_currentMission = nil
g_farmManager = nil
