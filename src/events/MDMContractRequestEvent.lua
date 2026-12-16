-- MDMContractRequestEvent.lua
-- Client-to-Server network event for contract actions (Create, Complete, Cancel, Delete).

MDMContractRequestEvent = MDMContractRequestEvent or {}
local MDMContractRequestEvent_mt = Class(MDMContractRequestEvent, Event)
InitEventClass(MDMContractRequestEvent, "MDMContractRequestEvent")

MDMContractRequestEvent.ACTION_CREATE = 1
MDMContractRequestEvent.ACTION_ADMIN_COMPLETE = 2
MDMContractRequestEvent.ACTION_ADMIN_CANCEL = 3
MDMContractRequestEvent.ACTION_ADMIN_DELETE = 4
MDMContractRequestEvent.ACTION_PLAYER_FORFEIT = 5

function MDMContractRequestEvent.emptyNew()
    return Event.new(MDMContractRequestEvent_mt)
end

function MDMContractRequestEvent.new(action, params)
    local self = MDMContractRequestEvent.emptyNew()
    self.action = action
    self.params = params or {}
    return self
end

function MDMContractRequestEvent.sendToServer(action, params)
    -- Route through NetworkSync's server-authoritative action channel when the bridge is
    -- active; otherwise fall back to the own client-to-server event exactly as before.
    if MDMNetworkSyncBridge ~= nil and MDMNetworkSyncBridge.trySendAction(action, params) then
        return
    end
    if g_server ~= nil then
        MDMContractRequestEvent.execute(action, params)
    else
        g_client:getServerConnection():sendEvent(MDMContractRequestEvent.new(action, params))
    end
end

function MDMContractRequestEvent:writeStream(streamId, connection)
    streamWriteInt8(streamId, self.action)
    if self.action == MDMContractRequestEvent.ACTION_CREATE then
        streamWriteInt32(streamId, self.params.farmId)
        streamWriteInt32(streamId, self.params.fillTypeIndex)
        streamWriteString(streamId, self.params.fillTypeName)
        streamWriteFloat32(streamId, self.params.quantity)
        streamWriteFloat32(streamId, self.params.lockedPrice)
        streamWriteInt32(streamId, math.floor((self.params.deliveryTimeMs or 0) / 1000))
        streamWriteBool(streamId, self.params.isRealDays or false)
        streamWriteFloat32(streamId, self.params.createdTimeScale or 1)
    else
        streamWriteInt32(streamId, self.params.contractId)
    end
end

function MDMContractRequestEvent:readStream(streamId, connection)
    self.action = streamReadInt8(streamId)
    self.params = {}
    if self.action == MDMContractRequestEvent.ACTION_CREATE then
        self.params.farmId           = streamReadInt32(streamId)
        self.params.fillTypeIndex    = streamReadInt32(streamId)
        self.params.fillTypeName     = streamReadString(streamId)
        self.params.quantity         = streamReadFloat32(streamId)
        self.params.lockedPrice      = streamReadFloat32(streamId)
        self.params.deliveryTimeMs   = streamReadInt32(streamId) * 1000
        self.params.isRealDays       = streamReadBool(streamId)
        self.params.createdTimeScale = streamReadFloat32(streamId)
    else
        self.params.contractId = streamReadInt32(streamId)
    end
    self:run(connection)
end

-- ---------------------------------------------------------------------------
-- Server-side trust: who may act, and what a new contract may say.
-- Both transports (this event and MDMNetworkSyncBridge.onAction) call authorize()
-- for the user check; every path to a new contract (event, NetworkSync, host and
-- single player) goes through execute(), which calls cleanCreateParams().
-- ---------------------------------------------------------------------------

MDMContractRequestEvent.MAX_QUANTITY_L   = 100000000   -- the Market screen's own limit (MDMCustomInputDialog)
MDMContractRequestEvent.MAX_DELIVERY_DAYS = 3650       -- the Market screen's own limit (MDMCustomInputDialog)
MDMContractRequestEvent.MAX_WIRE_SECONDS = 2147483647  -- deadlines travel as Int32 seconds
MDMContractRequestEvent.MAX_NAME_LENGTH  = 64          -- a product title is far shorter in every game language

local function isFiniteNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- True for a server admin (master user). getIsMasterUser is what the other suite mods
-- use; the two fields the mod read before stay as a second way in, so nobody who passed
-- before is refused now.
function MDMContractRequestEvent.isAdminUser(user)
    if user == nil then return false end
    if type(user.getIsMasterUser) == "function" and user:getIsMasterUser() == true then
        return true
    end
    return user.isMasterUser == true or user.isAdmin == true
end

-- Who may do this action. userId nil is the local host (implicitly authorized, as before).
-- Returns true or false, plus a reason text for the log when false.
function MDMContractRequestEvent.authorize(userId, action, params)
    if userId == nil then return true end
    params = params or {}

    local farm = g_farmManager ~= nil and g_farmManager:getFarmByUserId(userId) or nil
    local userManager = g_currentMission ~= nil and g_currentMission.userManager or nil
    local user = userManager ~= nil and userManager:getUserByUserId(userId) or nil
    local isAdmin = MDMContractRequestEvent.isAdminUser(user)

    local isManager = farm ~= nil and type(farm.isUserFarmManager) == "function"
        and farm:isUserFarmManager(userId) == true

    if action == MDMContractRequestEvent.ACTION_CREATE then
        -- Creating a contract needs the manager role of the owning farm (or admin):
        -- a plain member can commit the farm to a large contract and forfeit it at
        -- once, and being the manager of one farm gives no right on another.
        if isAdmin then return true end
        if farm == nil or params.farmId ~= farm.farmId or not isManager then
            return false, "CREATE for farmId=" .. tostring(params.farmId)
        end
        return true
    elseif action == MDMContractRequestEvent.ACTION_PLAYER_FORFEIT then
        -- Forfeiting needs the manager role of the contract's farm, or an admin:
        -- the penalty lands on that farm, so a plain member cannot trigger it.
        if isAdmin then return true end
        local fm = g_MarketDynamics and g_MarketDynamics.futuresMarket
        local contract = fm and fm.contracts and fm.contracts[params.contractId]
        if contract ~= nil and farm ~= nil and contract.farmId == farm.farmId and isManager then return true end
        return false, "forfeit of contract " .. tostring(params.contractId)
    end

    -- ADMIN_COMPLETE / ADMIN_CANCEL / ADMIN_DELETE are admin interventions and must NOT
    -- be reachable through farm ownership (an owner would be paid the full locked price
    -- for goods never delivered, or escape the forfeit penalty).
    if isAdmin then return true end
    return false, "admin action " .. tostring(action)
end

-- The server decides the terms of a new contract. Returns a clean params table, or nil
-- and a reason. The locked price is the server's own quote, the product must be a registered
-- fill type, and quantity and deadline stay inside the Market screen's limits.
function MDMContractRequestEvent.cleanCreateParams(params)
    if type(params) ~= "table" then return nil, "no params" end
    local mdm = g_MarketDynamics
    local engine = mdm ~= nil and mdm.marketEngine or nil
    if engine == nil then return nil, "no market engine" end

    local farmId = params.farmId
    if not isFiniteNumber(farmId) or farmId <= 0 or farmId ~= math.floor(farmId) then
        return nil, "bad farmId " .. tostring(farmId)
    end
    if g_farmManager ~= nil and g_farmManager.getFarmById ~= nil and g_farmManager:getFarmById(farmId) == nil then
        return nil, "unknown farmId " .. tostring(farmId)
    end

    local ft = params.fillTypeIndex
    if not isFiniteNumber(ft) or ft ~= math.floor(ft) then return nil, "bad fillTypeIndex " .. tostring(ft) end
    local ftName = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeNameByIndex(ft) or nil
    if type(ftName) ~= "string" or ftName == "" then return nil, "unknown fillTypeIndex " .. tostring(ft) end

    -- The name is text other players read, so it is bounded. The engine's internal name stands in
    -- when the request has none. (Which name a contract keeps is decided where it is created.)
    local name = params.fillTypeName
    if type(name) ~= "string" or name == "" then name = ftName end
    if #name > MDMContractRequestEvent.MAX_NAME_LENGTH then name = name:sub(1, MDMContractRequestEvent.MAX_NAME_LENGTH) end

    local price = engine:getPrice(ft)
    if not isFiniteNumber(price) or price <= 0 then return nil, "no quote for fillTypeIndex " .. tostring(ft) end

    local qty = params.quantity
    if not isFiniteNumber(qty) or qty <= 0 or qty > MDMContractRequestEvent.MAX_QUANTITY_L then
        return nil, "bad quantity " .. tostring(qty)
    end

    local isRealDays = params.isRealDays == true
    local now = MDMUtil.getMonotonicTime()
    local due = params.deliveryTimeMs
    local scale = 1
    if isRealDays then
        local ts = g_currentMission ~= nil and g_currentMission.timeScale or 1
        if isFiniteNumber(ts) and ts > 1 then scale = ts end
    end
    -- One day of slack: the client builds the deadline from its own clock, which can be a few
    -- milliseconds ahead of the server's.
    local maxDue = now + (MDMContractRequestEvent.MAX_DELIVERY_DAYS * scale + 1) * 86400000.0
    if not isFiniteNumber(due) or due <= now or due > maxDue
        or due / 1000 > MDMContractRequestEvent.MAX_WIRE_SECONDS then
        return nil, "bad deadline " .. tostring(due)
    end

    -- The time scale the deadline was checked against, not what the client says it was.
    local createdScale = 1
    if g_currentMission ~= nil and isFiniteNumber(g_currentMission.timeScale) and g_currentMission.timeScale > 0 then
        createdScale = g_currentMission.timeScale
    end

    return {
        farmId           = farmId,
        fillTypeIndex    = ft,
        fillTypeName     = name,
        quantity         = qty,
        lockedPrice      = price,
        deliveryTimeMs   = due,
        isRealDays       = isRealDays,
        createdTimeScale = createdScale,
    }
end

function MDMContractRequestEvent.execute(action, params)
    if not g_MarketDynamics or not g_MarketDynamics.futuresMarket then return end
    local fm = g_MarketDynamics.futuresMarket

    if action == MDMContractRequestEvent.ACTION_CREATE then
        local clean, reason = MDMContractRequestEvent.cleanCreateParams(params)
        if clean == nil then
            MDMLog.warn("MDMContractRequestEvent: refused CREATE: " .. tostring(reason))
            return
        end
        fm:createContract(clean)
    elseif action == MDMContractRequestEvent.ACTION_ADMIN_COMPLETE then
        fm:adminComplete(params.contractId)
    elseif action == MDMContractRequestEvent.ACTION_ADMIN_CANCEL then
        fm:adminCancel(params.contractId)
    elseif action == MDMContractRequestEvent.ACTION_ADMIN_DELETE then
        fm:adminDelete(params.contractId)
    elseif action == MDMContractRequestEvent.ACTION_PLAYER_FORFEIT then
        fm:playerForfeit(params.contractId)
    end
end

function MDMContractRequestEvent:run(connection)
    if connection:getIsServer() then return end

    local ok, err = pcall(function()
        local userId = g_currentMission.userManager:getUserIdByConnection(connection)
        if userId == nil then
            -- A connection with no user is not the host (the host never sends this event over a
            -- connection): refuse, as the code did before the shared check.
            MDMLog.warn("MDMContractRequestEvent: refused action " .. tostring(self.action) .. " from a connection with no user")
            return
        end
        local allowed, why = MDMContractRequestEvent.authorize(userId, self.action, self.params)
        if not allowed then
            MDMLog.warn("MDMContractRequestEvent: unauthorized " .. tostring(why) .. " from userId=" .. tostring(userId))
            return
        end

        MDMContractRequestEvent.execute(self.action, self.params)
    end)

    if not ok then
        MDMLog.error("MDMContractRequestEvent:run error: " .. tostring(err))
    end
end
