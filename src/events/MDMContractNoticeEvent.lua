-- MDMContractNoticeEvent.lua
-- Server-to-client notice that a futures contract settled ("Contract fulfilled" /
-- "Contract defaulted" with the amount). Settlement runs on the server only, and the
-- server's own g_localPlayer is nil on a dedicated server and the host on a listen
-- server, so the old notice reached nobody or only the host. The server now shows the
-- notice for its own local player (single player, listen host) and broadcasts this
-- event; each client shows it only when its own player belongs to the contract's farm.
-- The text is built on the receiving machine from the fill type INDEX (its own title in
-- its own language) and l10n keys, so it follows each player's language.

MDMContractNoticeEvent = MDMContractNoticeEvent or {}
local MDMContractNoticeEvent_mt = Class(MDMContractNoticeEvent, Event)
InitEventClass(MDMContractNoticeEvent, "MDMContractNoticeEvent")

MDMContractNoticeEvent.KIND_FULFILLED = 1
MDMContractNoticeEvent.KIND_DEFAULTED = 2

local INT32_MAX = 2147483647

local function wholeUnits(value)
    local n = tonumber(value) or 0
    if n ~= n then return 0 end
    n = math.floor(math.abs(n) + 0.5) * (n < 0 and -1 or 1)
    if n > INT32_MAX then n = INT32_MAX elseif n < -INT32_MAX then n = -INT32_MAX end
    return n
end

function MDMContractNoticeEvent.emptyNew()
    return Event.new(MDMContractNoticeEvent_mt)
end

--- data = { farmId, kind, fillTypeIndex (or nil), fillTypeName, delivered, quantity, net }
--- net is the money the settlement paid (positive) or charged (negative), as the server booked it.
function MDMContractNoticeEvent.new(data)
    local self = MDMContractNoticeEvent.emptyNew()
    self.data = data
    return self
end

--- The notice text and notification type for one settlement, in this machine's language.
function MDMContractNoticeEvent.buildText(data)
    -- The whole-unit amount, as it travels: the host and a client must pick the same
    -- sign text for the same settlement (a net of -0.3 is 0 for both).
    local net = wholeUnits(data.net)
    local product = FuturesMarket.displayName({ fillTypeIndex = data.fillTypeIndex, fillTypeName = data.fillTypeName })
    local amount = MDMHUD.money(math.abs(net))
    local function text(key) return g_i18n:getText(key) end
    if data.kind == MDMContractNoticeEvent.KIND_FULFILLED then
        local key = net >= 0 and "mdm_notice_fulfilled_plus" or "mdm_notice_fulfilled_minus"
        return string.format(text(key), product, amount), FSBaseMission.INGAME_NOTIFICATION_OK
    end
    local key = net >= 0 and "mdm_notice_defaulted_plus" or "mdm_notice_defaulted_minus"
    return string.format(text(key), product,
        string.format("%d", wholeUnits(data.delivered)), string.format("%d", wholeUnits(data.quantity)), amount),
        FSBaseMission.INGAME_NOTIFICATION_CRITICAL
end

--- Show the notice on this machine when its local player belongs to the contract's farm.
--- @return boolean shown
function MDMContractNoticeEvent.show(data)
    if data == nil or g_localPlayer == nil or g_localPlayer.farmId ~= data.farmId then return false end
    if g_currentMission == nil or g_i18n == nil then return false end
    local msg, kind = MDMContractNoticeEvent.buildText(data)
    g_currentMission:addIngameNotification(kind, msg)
    return true
end

--- Server: show for the local player (single player, listen host) once and tell the clients.
function MDMContractNoticeEvent.announce(data)
    MDMContractNoticeEvent.show(data)
    if g_server ~= nil then
        -- No local-run flag: the server has just shown it above and must not show it twice.
        g_server:broadcastEvent(MDMContractNoticeEvent.new(data))
    end
end

function MDMContractNoticeEvent:writeStream(streamId, connection)
    local d = self.data
    streamWriteInt32(streamId, d.farmId)
    streamWriteUInt8(streamId, d.kind)
    streamWriteInt32(streamId, d.fillTypeIndex or 0)
    streamWriteString(streamId, d.fillTypeName or "")
    streamWriteInt32(streamId, wholeUnits(d.delivered))
    streamWriteInt32(streamId, wholeUnits(d.quantity))
    streamWriteInt32(streamId, wholeUnits(d.net))
end

function MDMContractNoticeEvent:readStream(streamId, connection)
    local farmId = streamReadInt32(streamId)
    local kind = streamReadUInt8(streamId)
    local index = streamReadInt32(streamId)
    self.data = {
        farmId = farmId,
        kind = kind,
        fillTypeIndex = (index ~= 0) and index or nil,
        fillTypeName = streamReadString(streamId),
        delivered = streamReadInt32(streamId),
        quantity = streamReadInt32(streamId),
        net = streamReadInt32(streamId),
    }
    self:run(connection)
end

function MDMContractNoticeEvent:run(connection)
    if not connection:getIsServer() then return end
    MDMContractNoticeEvent.show(self.data)
end
