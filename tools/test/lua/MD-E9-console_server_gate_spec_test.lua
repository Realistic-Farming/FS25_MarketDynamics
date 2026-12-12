--!load: src/AdminCommands.lua
-- mdmEvent and mdmExpire change world events, which only the server owns (clients get state by
-- sync). Before: both ran on every machine; on a client they changed that client's own table,
-- showed the event and sent nothing. Runs the real AdminCommands handlers (registered through the
-- real MDMAdminCommands_register) against a fake coordinator. Logic evidence only: no console, no engine.

local out = {}
local realPrint = print
local function capture(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end out[#out + 1] = table.concat(t, " ") end
local function said(sub) for _, l in ipairs(out) do if l:find(sub, 1, true) then return true end end return false end
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
MDMUtil = { getGameTime = function() return 1000 end }
addConsoleCommand = function() end
removeConsoleCommand = function() end

local fired, expired, synced = {}, {}, 0
local function setup(isServer)
    out, fired, expired, synced = {}, {}, {}, 0
    g_server = isServer and {} or nil
    g_currentMission = { getIsServer = function() return isServer end, isClient = true }  -- .isServer left unset on purpose: unreliable on a headless server
    g_MarketDynamics = {
        isActive = true,
        marketEngine = { prices = {} },
        worldEvents = {
            registry = {}, active = {}, getActiveEvents = function() return {} end,
            forceFireEvent = function(_, id, i) fired[#fired + 1] = id return true end,
            forceExpireEvent = function(_, id) expired[#expired + 1] = id return true end,
        },
        allowsExperimentalSystems = function() return false end,
    }
    MDMMarketSyncEvent = { sendToClients = function() synced = synced + 1 end }
    MDMAdminCommands_register()
end
local function cmd(name, arg)
    print = capture
    local ok, err = pcall(g_MarketDynamics[name], g_MarketDynamics, arg)
    print = realPrint
    if not ok then error(err) end
end

-- A. a machine that is not the server (multiplayer client)
setup(false)
cmd("cmdMdmEvent", "drought")
T.eq("A1 a client's mdmEvent fires nothing", #fired, 0)
T.eq("A2 and sends nothing", synced, 0)
T.ok("A3 and says why", said("only the server"))
out = {}
cmd("cmdMdmExpire", "drought")
T.eq("A4 a client's mdmExpire expires nothing", #expired, 0)
T.ok("A5 and says why", said("only the server"))
out = {}
cmd("cmdMdmStatus"); cmd("cmdMdmEvents"); cmd("cmdMdmRelease")
T.ok("A6 read-only commands still answer on a client", said("MDM Status") and said("Registered Events"))

-- B. the server (single player, host, dedicated): unchanged
setup(true)
cmd("cmdMdmEvent", "drought")
T.eq("B1 the server fires once", #fired, 1)
T.eq("B2 the right event", fired[1], "drought")
T.eq("B3 and syncs once", synced, 1)
cmd("cmdMdmExpire", "drought")
T.eq("B4 the server expires once", #expired, 1)

-- C. edge cases
setup(true)
cmd("cmdMdmEvent", "")
T.eq("C1 no argument still prints usage and fires nothing", #fired, 0)
T.ok("C2 usage shown", said("Usage"))
g_currentMission = nil
out = {}
cmd("cmdMdmEvent", "drought")
T.eq("C3 no mission: nothing fired, no error", #fired, 0)
g_currentMission = { getIsServer = function() return false end }
cmd("cmdMdmEvent", "")
T.ok("C4 a client without argument is refused, not shown usage", said("only the server") and not said("Usage"))
g_currentMission = nil; g_MarketDynamics = nil
