-- MDMSettingsSyncEvent.lua
-- Network event for syncing Market Dynamics settings between server and clients.

MDMSettingsSyncEvent = MDMSettingsSyncEvent or {}
local MDMSettingsSyncEvent_mt = Class(MDMSettingsSyncEvent, Event)
InitEventClass(MDMSettingsSyncEvent, "MDMSettingsSyncEvent")

-- Keys of g_MarketDynamics.settings that are one value for the whole server. A received
-- sync copies only these. The personal keys (player's own HUD, notification and debug
-- choices) stay as each player set them; the event still carries them on the wire.
MDMSettingsSyncEvent.SERVER_WIDE_KEYS = {
    "pricesEnabled", "useRealDays", "futuresPenalty", "eventsEnabled", "eventFrequency",
    "experimentalSystems", "disabledEvents", "eventCustomFillTypes",
}
MDMSettingsSyncEvent.PERSONAL_KEYS = {
    "showContractHUD", "debugMode", "showEventNotifications", "eventNotificationBanner",
}

-- Copy the server-wide fields of `received` into the live table `target`. The live table
-- is never replaced: the F5 panel and other holders keep a reference to it. A key the
-- received table lacks is left as it is. Table values are copied, so the live table does
-- not share them with the event (the server broadcasts the same event object on).
function MDMSettingsSyncEvent.applyServerWide(target, received)
    if type(target) ~= "table" or type(received) ~= "table" then return end
    for _, key in ipairs(MDMSettingsSyncEvent.SERVER_WIDE_KEYS) do
        local value = received[key]
        if type(value) == "table" then
            local copy = {}
            for k, v in pairs(value) do
                if type(v) == "table" then
                    local inner = {}
                    for i, x in pairs(v) do inner[i] = x end
                    v = inner
                end
                copy[k] = v
            end
            value = copy
        end
        if value ~= nil then target[key] = value end
    end
end

function MDMSettingsSyncEvent.emptyNew()
    return Event.new(MDMSettingsSyncEvent_mt)
end

function MDMSettingsSyncEvent.new(settings, volatilityScale)
    local self = MDMSettingsSyncEvent.emptyNew()
    self.settings = settings
    self.volatilityScale = volatilityScale
    return self
end

function MDMSettingsSyncEvent.sendToClients()
    if g_server ~= nil and g_MarketDynamics and g_MarketDynamics.settings then
        local scale = g_MarketDynamics.marketEngine and g_MarketDynamics.marketEngine.volatilityScale or 1.0
        g_server:broadcastEvent(MDMSettingsSyncEvent.new(g_MarketDynamics.settings, scale))
    end
end

function MDMSettingsSyncEvent.sendToClient(connection)
    if g_server ~= nil and connection ~= nil and g_MarketDynamics and g_MarketDynamics.settings then
        local scale = g_MarketDynamics.marketEngine and g_MarketDynamics.marketEngine.volatilityScale or 1.0
        connection:sendEvent(MDMSettingsSyncEvent.new(g_MarketDynamics.settings, scale))
    end
end

function MDMSettingsSyncEvent.sendToServer()
    if g_server == nil and g_MarketDynamics and g_MarketDynamics.settings then
        local scale = g_MarketDynamics.marketEngine and g_MarketDynamics.marketEngine.volatilityScale or 1.0
        g_client:getServerConnection():sendEvent(MDMSettingsSyncEvent.new(g_MarketDynamics.settings, scale))
    end
end

function MDMSettingsSyncEvent:writeStream(streamId, connection)
    local s = self.settings
    streamWriteBool(streamId, s.pricesEnabled ~= false)
    streamWriteBool(streamId, s.debugMode == true)
    streamWriteBool(streamId, s.eventsEnabled ~= false)
    streamWriteFloat32(streamId, s.eventFrequency or 1.0)
    streamWriteFloat32(streamId, s.futuresPenalty or 0.15)
    streamWriteBool(streamId, s.showEventNotifications ~= false)
    streamWriteBool(streamId, s.eventNotificationBanner == true)
    streamWriteBool(streamId, s.showContractHUD ~= false)
    streamWriteBool(streamId, s.useRealDays == true)
    streamWriteBool(streamId, s.experimentalSystems == true)

    -- Disabled events
    local de = s.disabledEvents or {}
    local deList = {}
    for id, _ in pairs(de) do table.insert(deList, id) end
    streamWriteInt32(streamId, #deList)
    for _, id in ipairs(deList) do
        streamWriteString(streamId, id)
    end

    -- Custom fill types per event
    local cft = s.eventCustomFillTypes or {}
    local eventIds = {}
    for id, list in pairs(cft) do if #list > 0 then table.insert(eventIds, id) end end
    streamWriteInt32(streamId, #eventIds)
    for _, eventId in ipairs(eventIds) do
        streamWriteString(streamId, eventId)
        local list = cft[eventId]
        streamWriteInt32(streamId, #list)
        for _, name in ipairs(list) do
            streamWriteString(streamId, name)
        end
    end

    streamWriteFloat32(streamId, self.volatilityScale or 1.0)
end

function MDMSettingsSyncEvent:readStream(streamId, connection)
    self.settings = {
        pricesEnabled  = streamReadBool(streamId),
        debugMode      = streamReadBool(streamId),
        eventsEnabled  = streamReadBool(streamId),
        eventFrequency = streamReadFloat32(streamId),
        futuresPenalty = streamReadFloat32(streamId),
        showEventNotifications = streamReadBool(streamId),
        eventNotificationBanner = streamReadBool(streamId),
        showContractHUD = streamReadBool(streamId),
        useRealDays = streamReadBool(streamId),
        experimentalSystems = streamReadBool(streamId),
        disabledEvents = {},
        eventCustomFillTypes = {},
    }
    
    local deCount = streamReadInt32(streamId)
    for i = 1, deCount do
        local id = streamReadString(streamId)
        self.settings.disabledEvents[id] = true
    end

    local cftCount = streamReadInt32(streamId)
    for i = 1, cftCount do
        local eventId = streamReadString(streamId)
        self.settings.eventCustomFillTypes[eventId] = {}
        local ftCount = streamReadInt32(streamId)
        for j = 1, ftCount do
            local name = streamReadString(streamId)
            table.insert(self.settings.eventCustomFillTypes[eventId], name)
        end
    end

    self.volatilityScale = streamReadFloat32(streamId)
    self:run(connection)
end

-- The user id of the sender, or nil when it cannot be read.
function MDMSettingsSyncEvent.getSenderUserId(connection)
    local userId
    pcall(function() userId = g_currentMission.userManager:getUserIdByConnection(connection) end)
    return userId
end

-- True for the host's own connection and for a master user (server admin). False when the
-- user manager cannot answer: a sender that cannot be identified is refused.
function MDMSettingsSyncEvent.isAdminConnection(connection)
    if connection == nil then return false end
    local isAdmin = false
    local ok, err = pcall(function()
        if connection:getIsServer() then
            isAdmin = true
        else
            local user = g_currentMission.userManager:getUserByConnection(connection)
            isAdmin = user ~= nil and user:getIsMasterUser() == true
        end
    end)
    if not ok then
        -- Say why: a missing engine method would otherwise refuse every admin in silence.
        MDMLog.warn("MDMSettingsSyncEvent: admin check failed: " .. tostring(err))
    end
    return isAdmin
end

function MDMSettingsSyncEvent:run(connection)
    if not g_MarketDynamics then return end

    if g_server ~= nil and connection ~= nil then
        -- Received on server from a client: update local settings and broadcast to all others
        -- Security: the settings are one table for the whole server, so only a server admin
        -- (the master user, or the host's own connection) may change them. A farm manager is
        -- only the manager of one farm. Same test as FS25_SettingsHub's admin event.
        local userId = MDMSettingsSyncEvent.getSenderUserId(connection)
        local isAuthorized = MDMSettingsSyncEvent.isAdminConnection(connection)
        if isAuthorized then
            MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)
            if g_MarketDynamics.marketEngine then
                g_MarketDynamics.marketEngine.volatilityScale = self.volatilityScale
            end
            MDMLog.info("MDMSettingsSyncEvent: server received settings update from authorized client (user " .. tostring(userId) .. ")")
            -- Broadcast to all other clients
            g_server:broadcastEvent(self, false, connection)
        else
            MDMLog.warn("MDMSettingsSyncEvent: unauthorized settings update attempt from client " .. tostring(userId))
            -- Optional: Send the correct settings back to the unauthorized client to revert their local UI
            MDMSettingsSyncEvent.sendToClient(connection)
        end
    else
        -- Received on client from server
        MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)
        if g_MarketDynamics.marketEngine then
            g_MarketDynamics.marketEngine.volatilityScale = self.volatilityScale
        end
        MDMLog.info("MDMSettingsSyncEvent: client received settings sync from server")
        -- debugMode is personal: the logger keeps this player's own choice.
    end
end
