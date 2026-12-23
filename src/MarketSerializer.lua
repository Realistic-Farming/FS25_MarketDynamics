-- MarketSerializer.lua
-- Persists and restores all market-related state to/from a dedicated XML file in the savegame.
-- Handles: fill type prices, world event cooldowns, active events, futures contracts,
-- and general mod settings.
--
-- Author: tison (dev-1)

MarketSerializer = MarketSerializer or {}

local SAVE_PATH_TEMPLATE = "%sFS25_MarketDynamics.xml"

-- Save shape follows the session's latched economic model (RSF-F203 :137):
-- the selected calendar path writes the version-3 calendar/event snapshot;
-- the incumbent writes its normal legacy (version-2) state and never a stale
-- v3 cursor/deadline bundle. A missing latch (nil model) is the incumbent.
local function writesCalendarState(coordinator)
    return coordinator ~= nil and coordinator.economicModel == "calendar"
end

-- ── Name-keyed fill type identity (D7, 2026-09-15) ──────────────────────
-- A raw fill type index is only stable while the selected mod set is stable:
-- adding or removing a mod that registers fill types shifts every later index,
-- so a price row or contract keyed by index alone lands on the wrong product.
-- Saves therefore carry the fill type NAME beside the index and restore by the
-- name (FillTypeManager:getFillTypeIndexByName, fillTypes/FillTypeManager.lua:305;
-- getFillTypeNameByIndex :292). A legacy save without names keeps the index
-- behaviour and says so in the log.
local function nameOfIndex(index)
    if g_fillTypeManager ~= nil and g_fillTypeManager.getFillTypeNameByIndex ~= nil then
        return g_fillTypeManager:getFillTypeNameByIndex(index)
    end
    return nil
end

local function indexOfName(name)
    if type(name) ~= "string" or name == "" then return nil end
    if g_fillTypeManager ~= nil and g_fillTypeManager.getFillTypeIndexByName ~= nil then
        return g_fillTypeManager:getFillTypeIndexByName(name)
    end
    return nil
end

--- Resolve a saved fill type to the current registry.
--- Returns index (nil when the row must be skipped) and how:
---   "name"    resolved by the saved name; the index may have moved
---   "legacy"  no saved name (a pre-D7 save): the saved index is used
---   "unknown" the saved name is not registered in this session
local function resolveSavedFillType(savedName, savedIndex)
    if type(savedName) == "string" and savedName ~= "" then
        local index = indexOfName(savedName)
        if index ~= nil then return index, "name" end
        return nil, "unknown"
    end
    return savedIndex, "legacy"
end
MarketSerializer.resolveSavedFillType = resolveSavedFillType

-- A contract saved by an older build carries the DISPLAY TITLE the player saw
-- ("Sugar Beet", "Zuckerrübe", "Alfalfa (alfalfa hay)"), not the internal name,
-- so resolveSavedFillType calls it unknown. This repairs those rows only:
--   1. the saved text as an internal name (what a correct save carries)
--   2. the saved text as a title in the CURRENT language, with or without a
--      trailing " (hint)"; a title shared by two products is only accepted when
--      one of them sits at the saved index
--   3. a saved text that is not shaped like an internal name (it has a space,
--      a lower-case letter or a non-ASCII byte, so it is a title from another
--      language) falls back to the saved index, with a warning
-- An internal-name-shaped text that is not registered (a removed mod's product)
-- stays "unknown", exactly as before (D7). Returns index, how, internalName;
-- how is "name", "title", "index", "legacy" or "unknown".
local function isInternalNameShape(text)
    return type(text) == "string" and text:match("^[A-Z0-9_]+$") ~= nil
end

local function normTitle(text)
    return (string.lower((tostring(text):gsub("^%s+", ""):gsub("%s+$", ""))))
end

local function resolveByTitle(savedText, savedIndex)
    if g_fillTypeManager == nil or g_fillTypeManager.getFillTypes == nil then return nil end
    local wanted = { normTitle(savedText) }
    local bare = savedText:gsub("%s*%b()%s*$", "")
    if bare ~= savedText and bare ~= "" then wanted[#wanted + 1] = normTitle(bare) end
    for _, want in ipairs(wanted) do
        local hits = {}
        for _, ft in ipairs(g_fillTypeManager:getFillTypes()) do
            if ft ~= nil and ft.index ~= nil and type(ft.title) == "string" and normTitle(ft.title) == want then
                hits[#hits + 1] = ft.index
            end
        end
        if #hits == 1 then return hits[1] end
        if #hits > 1 then
            for _, i in ipairs(hits) do if i == savedIndex then return i end end
        end
    end
    return nil
end

local function resolveSavedContractFillType(savedName, savedIndex)
    local index, how = resolveSavedFillType(savedName, savedIndex)
    if how ~= "unknown" then return index, how, nameOfIndex(index) or savedName end
    local byTitle = resolveByTitle(savedName, savedIndex)
    if byTitle ~= nil then return byTitle, "title", nameOfIndex(byTitle) end
    if savedIndex ~= nil and not isInternalNameShape(savedName) and nameOfIndex(savedIndex) ~= nil then
        return savedIndex, "index", nameOfIndex(savedIndex)
    end
    return nil, "unknown", savedName
end
MarketSerializer.resolveSavedContractFillType = resolveSavedContractFillType
MarketSerializer.nameOfIndex = nameOfIndex

-- Contract times are on the monotonic clock (MD-N1). A save without the marker
-- "contractClock = mono" carries them on the legacy public-display day count,
-- which the engine re-maps when days per month change. One conversion at load,
-- by the clock offset right now (the same offset projectIncumbentRestore uses for
-- events), keeps the time each contract had left; the next save writes the marker,
-- so a converted save is never converted twice. A deadline that falls at or before
-- zero stays above zero, so it still reads as a real deadline and expires at once.
local CONTRACT_CLOCK_MARK = "mono"

-- The offset the save was written under (its two saved clocks) when it has both, else the offset
-- right now: a save is loaded in the state it was written in, so the two agree, and the saved
-- pair stays right even if the count was re-mapped in between.
local function contractClockOffset(markIsMono, savedLegacy, savedMono)
    if markIsMono then return nil end
    if type(savedLegacy) == "number" and type(savedMono) == "number" then return savedLegacy - savedMono end
    return MDMUtil.getGameTime() - MDMUtil.getMonotonicTime()
end

local function toContractClock(t, offset, isDeadline)
    if offset == nil or t == nil then return t end
    local v = t - offset
    if isDeadline then return math.max(1, v) end
    return math.max(0, v)
end

local function logLegacy(where, priceRows, contracts)
    if priceRows > 0 or contracts > 0 then
        MDMLog.warn(string.format("MarketSerializer (%s): legacy save without fill type names; %d price row(s) and %d contract(s) restored by raw index. The next save writes names.", where, priceRows, contracts))
    end
end

-- Save all market state.
function MarketSerializer:save(coordinator)
    if not g_currentMission or not g_currentMission.missionInfo then
        MDMLog.info("MarketSerializer: g_currentMission or missionInfo not available — cannot save")
        return
    end

    local savegameDir = g_currentMission.missionInfo.savegameDirectory
    if not savegameDir then
        -- Workaround for dedi or cases where missionInfo doesn't have the path
        savegameDir = ("%ssavegame%d"):format(getUserProfileAppPath(), g_currentMission.missionInfo.savegameIndex)
        local legacyPath = SAVE_PATH_TEMPLATE:format(savegameDir .. "/")
        if not fileExists(legacyPath) then
            -- Check for 'tempsavegame' (standard in some FS25 setups)
            savegameDir = ("%stempsavegame"):format(getUserProfileAppPath())
            if not fileExists(SAVE_PATH_TEMPLATE:format(savegameDir .. "/")) then
                MDMLog.info("MarketSerializer: savegame path not resolved — cannot save")
                return
            end
        end
    end

    local path    = SAVE_PATH_TEMPLATE:format(savegameDir .. "/")
    local xmlFile = XMLFile.create("MDMSave", path, "marketDynamics")

    if not xmlFile then
        MDMLog.error("MarketSerializer: failed to create save file at " .. path)
        return
    end

    local calendar = writesCalendarState(coordinator)

    -- Schema version stamp: 3 for the selected calendar path, 2 (legacy) for
    -- the incumbent.
    xmlFile:setString("marketDynamics#version", calendar and "3" or "2")

    -- Store absolute game time at save (v2.1+) to prevent immediate expiration on reload.
    -- Stored as string to prevent 32-bit float parsing truncation bugs in C++ engine.
    xmlFile:setString("marketDynamics#lastGameTime", tostring(MDMUtil.getGameTime()))
    -- Canonical monotonic time at save (v3, RSF-F203). Same string convention.
    if calendar then
        xmlFile:setString("marketDynamics#lastMonotonicTime", tostring(MDMUtil.getMonotonicTime()))
    end
    -- Contract times are on the monotonic clock (MD-N1); a save without this is converted at load.
    -- The save time on that clock is its own field: the update guard waits on it, on both versions.
    xmlFile:setString("marketDynamics#contractClock", CONTRACT_CLOCK_MARK)
    xmlFile:setString("marketDynamics#contractClockTime", tostring(MDMUtil.getMonotonicTime()))

    -- ── Futures contracts ────────────────────────────────────────────────
    local contracts = coordinator.futuresMarket and coordinator.futuresMarket.contracts or {}
    local i = 0
    for _, contract in pairs(contracts) do
        local base = "marketDynamics.futures.contract(" .. i .. ")"
        xmlFile:setInt   (base .. "#id",                contract.id)
        xmlFile:setInt   (base .. "#farmId",            contract.farmId)
        xmlFile:setInt   (base .. "#fillTypeIndex",     contract.fillTypeIndex)
        xmlFile:setString(base .. "#fillTypeName",      contract.fillTypeName)
        xmlFile:setFloat (base .. "#quantity",          contract.quantity)
        xmlFile:setFloat (base .. "#lockedPrice",       contract.lockedPrice)
        xmlFile:setString(base .. "#deliveryTime",      tostring(contract.deliveryTime or 0))
        xmlFile:setString(base .. "#deliveryStartTime", tostring(contract.deliveryStartTime or 0))
        xmlFile:setFloat (base .. "#delivered",         contract.delivered or 0)
        xmlFile:setFloat (base .. "#valueReceived",     contract.valueReceived or 0)
        xmlFile:setString(base .. "#status",            contract.status or "active")
        xmlFile:setBool  (base .. "#bcManaged",         contract.bcManaged == true)
        xmlFile:setBool  (base .. "#isRealDays",        contract.isRealDays or false)
        xmlFile:setFloat (base .. "#createdTimeScale",  contract.createdTimeScale or 1)
        if contract.upDealId then
            xmlFile:setString(base .. "#upDealId", tostring(contract.upDealId))
        end
        i = i + 1
    end

    -- ── Market Engine (Prices & History) ────────────────────────────────
    if coordinator.marketEngine then
        local k = 0
        for index, entry in pairs(coordinator.marketEngine.prices) do
            local base = "marketDynamics.prices.price(" .. k .. ")"
            xmlFile:setInt  (base .. "#index",  index)
            local ftName = nameOfIndex(index)
            if ftName ~= nil then xmlFile:setString(base .. "#fillTypeName", ftName) end
            xmlFile:setFloat(base .. "#current", entry.current)
            xmlFile:setFloat(base .. "#volatilityFactor", entry.volatilityFactor or 1)
            -- v3: private monotonic history-day cursor (endpoint-day admission).
            if calendar and entry.lastHistoryDay then
                xmlFile:setInt(base .. "#lastHistoryDay", entry.lastHistoryDay)
            end
            
            -- Save history
            if entry.history and #entry.history > 0 then
                for m, h in ipairs(entry.history) do
                    local hBase = base .. ".history(" .. (m - 1) .. ")"
                    xmlFile:setFloat(hBase .. "#price", h.price)
                    xmlFile:setFloat(hBase .. "#time",  h.time)
                end
            end
            k = k + 1
        end
    end

    -- ── World Events (Cooldowns & Active) ────────────────────────────────
    if coordinator.worldEvents then
        -- Cooldowns
        local j = 0
        for id, event in pairs(coordinator.worldEvents.registry) do
            local base = "marketDynamics.events.event(" .. j .. ")"
            xmlFile:setString(base .. "#id",          id)
            xmlFile:setString(base .. "#lastFiredAt", tostring(event.lastFiredAt))
            -- v3: canonical monotonic firing time. Never-fired stays a missing
            -- record (no zero sentinel).
            if calendar and event.lastFiredMonotonicMs then
                xmlFile:setString(base .. "#lastFiredMonotonicMs", tostring(event.lastFiredMonotonicMs))
            end
            j = j + 1
        end

        -- Active events
        local a = 0
        for id, active in pairs(coordinator.worldEvents.active) do
            local base = "marketDynamics.activeEvents.event(" .. a .. ")"
            xmlFile:setString(base .. "#id",        id)
            xmlFile:setString(base .. "#endsAt",    tostring(active.endsAt))
            -- v3: canonical monotonic deadline.
            if calendar and active.endsAtMonotonicMs then
                xmlFile:setString(base .. "#endsAtMonotonicMs", tostring(active.endsAtMonotonicMs))
            end
            xmlFile:setFloat (base .. "#intensity", active.intensity)
            -- Persist per-event extra state (e.g. which crops were affected)
            local desc = coordinator.worldEvents.registry[id]
            if desc and desc.getExtraData then
                local extra = desc.getExtraData()
                if extra and extra ~= "" then
                    xmlFile:setString(base .. "#extraData", extra)
                end
            end
            a = a + 1
        end
    end

    -- ── General settings ─────────────────────────────────────────────────
    local s = coordinator.settings
    if s then
        xmlFile:setBool ("marketDynamics.settings#pricesEnabled",  s.pricesEnabled  ~= false)
        xmlFile:setBool ("marketDynamics.settings#debugMode",      s.debugMode      == true)
        xmlFile:setBool ("marketDynamics.settings#eventsEnabled",  s.eventsEnabled  ~= false)
        xmlFile:setFloat("marketDynamics.settings#eventFrequency", s.eventFrequency or 1.0)
        xmlFile:setFloat("marketDynamics.settings#futuresPenalty", s.futuresPenalty or 0.15)
        xmlFile:setBool ("marketDynamics.settings#showEventNotifications", s.showEventNotifications ~= false)
        xmlFile:setBool ("marketDynamics.settings#eventNotificationBanner", s.eventNotificationBanner == true)
        xmlFile:setBool ("marketDynamics.settings#showContractHUD",       s.showContractHUD       ~= false)
        xmlFile:setBool ("marketDynamics.settings#useRealDays",           s.useRealDays           == true)
        xmlFile:setBool ("marketDynamics.settings#experimentalSystems",   s.experimentalSystems   == true)

        -- Disabled events: { [eventId] = true }
        local de = s.disabledEvents or {}
        local di = 0
        for id, _ in pairs(de) do
            local base = "marketDynamics.disabledEvents.event(" .. di .. ")"
            xmlFile:setString(base .. "#id", id)
            di = di + 1
        end

        -- Custom fill types per event: { [eventId] = { name, ... } }
        local cft = s.eventCustomFillTypes or {}
        local ci = 0
        for eventId, list in pairs(cft) do
            if #list > 0 then
                local base = "marketDynamics.eventCustomFillTypes.event(" .. ci .. ")"
                xmlFile:setString(base .. "#id", eventId)
                for fi, name in ipairs(list) do
                    xmlFile:setString(base .. ".fillType(" .. (fi - 1) .. ")#name", name)
                end
                ci = ci + 1
            end
        end
    end

    if coordinator.marketEngine then
        xmlFile:setFloat("marketDynamics.settings#volatilityScale",
            coordinator.marketEngine.volatilityScale or 1.0)
    end

    -- Forage lift of crop stress, held in autumn and winter (issue #190). String, like the
    -- times above: the engine's float truncation must not turn 1.06 into 1.0600000023.
    local held = coordinator.rweIntegration and coordinator.rweIntegration.heldFactor
    if held then
        xmlFile:setString("marketDynamics.cropStress#heldFactor", tostring(held))
    end

    -- ── Integration state ────────────────────────────────────────────────
    UPIntegration.save(xmlFile, "marketDynamics.upIntegration")

    xmlFile:save()
    xmlFile:delete()
    MDMLog.info("MarketSerializer: saved to " .. path)
end

-- Load and restore market state.
function MarketSerializer:load(coordinator)
    if not g_currentMission or not g_currentMission.missionInfo then
        MDMLog.info("MarketSerializer: g_currentMission or missionInfo not available — starting fresh")
        return
    end

    local savegameDir = g_currentMission.missionInfo.savegameDirectory
    local xmlFile = nil
    
    if savegameDir then
        local path = SAVE_PATH_TEMPLATE:format(savegameDir .. "/")
        if fileExists(path) then
            xmlFile = XMLFile.load("MDMLoad", path)
        end
    end

    -- Fallback for dedi / manual profile path resolution
    if not xmlFile then
        local profilePath = getUserProfileAppPath()
        local index = g_currentMission.missionInfo.savegameIndex
        
        -- Check both standard savegame and tempsavegame
        local searchPaths = {
            ("%ssavegame%d/FS25_MarketDynamics.xml"):format(profilePath, index),
            ("%stempsavegame/FS25_MarketDynamics.xml"):format(profilePath)
        }
        
        for _, legacyPath in ipairs(searchPaths) do
            if fileExists(legacyPath) then
                xmlFile = XMLFile.load("MDMLoad", legacyPath)
                if xmlFile then
                    MDMLog.info("MarketSerializer: migrating from legacy path " .. legacyPath)
                end
            end
        end
    end

    if not xmlFile then
        MDMLog.info("MarketSerializer: no save file found — starting fresh")
        return
    end

    local version = tonumber(xmlFile:getString("marketDynamics#version") or "1")

    -- Restore last saved game time
    if coordinator then
        local gtStr = xmlFile:getString("marketDynamics#lastGameTime")
        coordinator.lastSavedGameTime = gtStr and tonumber(gtStr) or (xmlFile:getFloat("marketDynamics#lastGameTime") or 0)
        -- v3: canonical monotonic time at save.
        local mtStr = xmlFile:getString("marketDynamics#lastMonotonicTime")
        coordinator.lastSavedMonotonicTime = mtStr and tonumber(mtStr) or nil
    end
    local clockOffset = contractClockOffset(xmlFile:getString("marketDynamics#contractClock") == CONTRACT_CLOCK_MARK,
        coordinator and coordinator.lastSavedGameTime, coordinator and coordinator.lastSavedMonotonicTime)
    if coordinator then
        local ccStr = xmlFile:getString("marketDynamics#contractClockTime")
        if ccStr and tonumber(ccStr) then
            coordinator.lastSavedContractTime = tonumber(ccStr)
        elseif coordinator.lastSavedMonotonicTime ~= nil then
            -- A v3 save without the marker still carries its time on this clock.
            coordinator.lastSavedContractTime = coordinator.lastSavedMonotonicTime
        elseif clockOffset ~= nil and coordinator.lastSavedGameTime ~= nil and coordinator.lastSavedGameTime > 0 then
            -- An older save has no save time on this clock: take it from the legacy one.
            coordinator.lastSavedContractTime = toContractClock(coordinator.lastSavedGameTime, clockOffset, true)
        end
    end

    local legacyPriceRows, legacyContracts = 0, 0

    -- ── Restore futures contracts ─────────────────────────────────────────
    local i = 0
    while true do
        local base = "marketDynamics.futures.contract(" .. i .. ")"
        if not xmlFile:hasProperty(base) then break end

        local id = xmlFile:getInt(base .. "#id")

        -- Load as string to bypass C++ float truncation, fallback to getFloat
        local deliveryTimeStr = xmlFile:getString(base .. "#deliveryTime")
        local deliveryTime = deliveryTimeStr and tonumber(deliveryTimeStr) or xmlFile:getFloat(base .. "#deliveryTime")

        local deliveryStartTimeStr = xmlFile:getString(base .. "#deliveryStartTime")
        local deliveryStartTime = deliveryStartTimeStr and tonumber(deliveryStartTimeStr) or (xmlFile:getFloat(base .. "#deliveryStartTime") or 0)

        if id and deliveryTime and deliveryTime > 0 then
            local upDealId = xmlFile:getString(base .. "#upDealId")
            if not upDealId then
                local oldId = xmlFile:getInt(base .. "#upDealId")
                if oldId then upDealId = tostring(oldId) end
            end

            local savedIndex = xmlFile:getInt(base .. "#fillTypeIndex")
            local savedName  = xmlFile:getString(base .. "#fillTypeName")
            local ftIndex, how, ftName = resolveSavedContractFillType(savedName, savedIndex)
            if how == "title" or how == "index" then
                MDMLog.warn(string.format("MarketSerializer: contract %d saved the display text '%s' as its fill type name (an older build); restored by %s as '%s' (index %s). The next save writes the internal name.", id, tostring(savedName), how == "title" and "title" or "its saved index", tostring(ftName), tostring(ftIndex)))
            elseif how == "unknown" then
                -- The contract is the player's money, so it is kept, but with an
                -- UNRESOLVED index: FuturesMarket matches deliveries by index alone
                -- (FuturesMarket.lua:173), and the saved index may now belong to
                -- another product. Unresolved, no delivery can match it and it runs
                -- to expiry under its normal non-delivery rules.
                MDMLog.warn(string.format("MarketSerializer: contract %d names fill type '%s' which is not registered in this session; kept unresolved (no delivery can match it) until that product is back", id, tostring(savedName)))
                ftIndex = nil
            elseif how == "legacy" then
                legacyContracts = legacyContracts + 1
            elseif ftIndex ~= savedIndex then
                MDMLog.info(string.format("MarketSerializer: contract %d fill type '%s' moved from index %s to %s", id, savedName, tostring(savedIndex), tostring(ftIndex)))
            end
            local contract = {
                id                = id,
                farmId            = xmlFile:getInt   (base .. "#farmId"),
                fillTypeIndex     = ftIndex,
                fillTypeName      = ftName or savedName or nameOfIndex(ftIndex),
                quantity          = xmlFile:getFloat (base .. "#quantity"),
                lockedPrice       = xmlFile:getFloat (base .. "#lockedPrice"),
                deliveryTime      = toContractClock(deliveryTime, clockOffset, true),
                deliveryStartTime = toContractClock(deliveryStartTime, clockOffset, false),
                bcManaged         = xmlFile:getBool  (base .. "#bcManaged") or false,
                delivered         = xmlFile:getFloat (base .. "#delivered") or 0,
                valueReceived     = xmlFile:getFloat (base .. "#valueReceived") or 0,
                status            = xmlFile:getString(base .. "#status") or "active",
                upDealId          = upDealId,
                isRealDays        = xmlFile:getBool  (base .. "#isRealDays") or false,
                createdTimeScale  = xmlFile:getFloat (base .. "#createdTimeScale") or 1,
            }
            if coordinator.futuresMarket then
                coordinator.futuresMarket.contracts[id] = contract
                if id >= coordinator.futuresMarket.nextId then
                    coordinator.futuresMarket.nextId = id + 1
                end
            end
        else
            MDMLog.warn("MarketSerializer: contract entry " .. i .. " has invalid id/deliveryTime — skipping")
        end
        i = i + 1
    end

    -- ── Restore prices ───────────────────────────────────────────────────
    if coordinator.marketEngine then
        local k = 0
        while true do
            local base = "marketDynamics.prices.price(" .. k .. ")"
            if not xmlFile:hasProperty(base) then break end

            local savedIndex = xmlFile:getInt(base .. "#index")
            local savedName  = xmlFile:getString(base .. "#fillTypeName")
            local index, how = resolveSavedFillType(savedName, savedIndex)
            if how == "unknown" then
                MDMLog.warn(string.format("MarketSerializer: price row for fill type '%s' (saved index %s) is not registered in this session; row skipped", tostring(savedName), tostring(savedIndex)))
            elseif how == "legacy" then
                legacyPriceRows = legacyPriceRows + 1
            elseif index ~= savedIndex then
                MDMLog.info(string.format("MarketSerializer: price row '%s' moved from index %s to %s", savedName, tostring(savedIndex), tostring(index)))
            end
            if index then
                local entry = coordinator.marketEngine.prices[index]
                if entry then
                    entry.current    = xmlFile:getFloat(base .. "#current") or entry.current
                    entry.volatilityFactor = xmlFile:getFloat(base .. "#volatilityFactor") or entry.volatilityFactor
                    -- v3: private monotonic history-day cursor.
                    local lhd = xmlFile:getInt(base .. "#lastHistoryDay")
                    if lhd then entry.lastHistoryDay = lhd end
                    
                    -- Restore history
                    entry.history = {}
                    local m = 0
                    while true do
                        local hBase = base .. ".history(" .. m .. ")"
                        if not xmlFile:hasProperty(hBase) then break end

                        local p = xmlFile:getFloat(hBase .. "#price")
                        local t = xmlFile:getFloat(hBase .. "#time")
                        if p and t then
                            table.insert(entry.history, { price = p, time = t })
                        end
                        m = m + 1
                    end
                    
                    -- Recalculate 'current' (base price was snapshotted in init())
                    coordinator.marketEngine:_recalculate(index)
                end
            end
            k = k + 1
        end
    end
    logLegacy("xml", legacyPriceRows, legacyContracts)

    -- ── Restore event cooldowns ───────────────────────────────────────────
    local legacyNow = MDMUtil.getGameTime()
    local monoNow   = MDMUtil.getMonotonicTime()
    local j = 0
    while true do
        local base  = "marketDynamics.events.event(" .. j .. ")"
        if not xmlFile:hasProperty(base) then break end

        local evId  = xmlFile:getString(base .. "#id")
        local lfStr = xmlFile:getString(base .. "#lastFiredAt")
        local lastFired = lfStr and tonumber(lfStr) or (xmlFile:getFloat(base .. "#lastFiredAt") or -math.huge)
        
        if evId and coordinator.worldEvents and coordinator.worldEvents.registry[evId] then
            local event = coordinator.worldEvents.registry[evId]
            event.lastFiredAt = lastFired
            -- v3 canonical firing time; v2 migration derives it from the public
            -- field at the current clock offset. Never-fired (-math.huge) stays
            -- a missing record.
            local lfmStr = xmlFile:getString(base .. "#lastFiredMonotonicMs")
            if lfmStr then
                event.lastFiredMonotonicMs = tonumber(lfmStr)
            elseif lastFired and lastFired > -math.huge / 2 then
                event.lastFiredMonotonicMs = monoNow + (lastFired - legacyNow)
            end
        end
        j = j + 1
    end

    -- ── Restore active events (v2+) ──────────────────────────────────────
    if coordinator.worldEvents and version >= 2 then
        local a = 0
        while true do
            local base = "marketDynamics.activeEvents.event(" .. a .. ")"
            if not xmlFile:hasProperty(base) then break end

            local evId = xmlFile:getString(base .. "#id")
            if evId then
                local endsAtStr = xmlFile:getString(base .. "#endsAt")
                local endsAt    = endsAtStr and tonumber(endsAtStr) or (xmlFile:getFloat(base .. "#endsAt") or 0)
                local intensity = xmlFile:getFloat (base .. "#intensity")
                local extraData = xmlFile:getString(base .. "#extraData") or ""
                -- v3 canonical deadline; v2 migration derives it from the public
                -- field at the current clock offset (preserves remaining time).
                local endsAtMonoStr = xmlFile:getString(base .. "#endsAtMonotonicMs")
                local endsAtMonotonicMs = endsAtMonoStr and tonumber(endsAtMonoStr)
                    or (monoNow + (endsAt - legacyNow))
                coordinator.worldEvents:loadActiveEvent(evId, endsAt, intensity, extraData, endsAtMonotonicMs)
            end
            a = a + 1
        end
    end

    -- ── Restore general settings ──────────────────────────────────────────
    if coordinator.settings then
        local s = coordinator.settings

        local pricesEnabled = xmlFile:getBool("marketDynamics.settings#pricesEnabled")
        if pricesEnabled ~= nil then s.pricesEnabled = pricesEnabled end

        local debugMode = xmlFile:getBool("marketDynamics.settings#debugMode")
        if debugMode ~= nil then
            s.debugMode = debugMode
            MDMLog.debugEnabled = debugMode
        end

        local eventsEnabled = xmlFile:getBool("marketDynamics.settings#eventsEnabled")
        if eventsEnabled ~= nil then s.eventsEnabled = eventsEnabled end

        local eventFrequency = xmlFile:getFloat("marketDynamics.settings#eventFrequency")
        if eventFrequency and eventFrequency > 0 then s.eventFrequency = eventFrequency end

        local futuresPenalty = xmlFile:getFloat("marketDynamics.settings#futuresPenalty")
        if futuresPenalty and futuresPenalty > 0 then s.futuresPenalty = futuresPenalty end

        local showEventNotifications = xmlFile:getBool("marketDynamics.settings#showEventNotifications")
        if showEventNotifications ~= nil then s.showEventNotifications = showEventNotifications end

        local eventNotificationBanner = xmlFile:getBool("marketDynamics.settings#eventNotificationBanner")
        if eventNotificationBanner ~= nil then s.eventNotificationBanner = eventNotificationBanner end

        local showContractHUD = xmlFile:getBool("marketDynamics.settings#showContractHUD")
        if showContractHUD ~= nil then s.showContractHUD = showContractHUD end

        local useRealDays = xmlFile:getBool("marketDynamics.settings#useRealDays")
        if useRealDays ~= nil then s.useRealDays = useRealDays end

        local experimentalSystems = xmlFile:getBool("marketDynamics.settings#experimentalSystems")
        if experimentalSystems ~= nil then s.experimentalSystems = experimentalSystems end

        -- Disabled events
        s.disabledEvents = {}
        local di = 0
        while true do
            local base = "marketDynamics.disabledEvents.event(" .. di .. ")"
            if not xmlFile:hasProperty(base) then break end
            local evId = xmlFile:getString("marketDynamics.disabledEvents.event(" .. di .. ")#id")
            if evId then
                s.disabledEvents[evId] = true
            end
            di = di + 1
        end

        -- Custom fill types per event
        s.eventCustomFillTypes = {}
        local ci = 0
        while true do
            local base    = "marketDynamics.eventCustomFillTypes.event(" .. ci .. ")"
            if not xmlFile:hasProperty(base) then break end
            local eventId = xmlFile:getString(base .. "#id")
            if eventId then
                s.eventCustomFillTypes[eventId] = {}
                local fi = 0
                while true do
                    local name = xmlFile:getString(base .. ".fillType(" .. fi .. ")#name")
                    if not name then break end
                    table.insert(s.eventCustomFillTypes[eventId], name)
                    fi = fi + 1
                end
            end
            ci = ci + 1
        end
    end

    if coordinator.marketEngine then
        local vScale = xmlFile:getFloat("marketDynamics.settings#volatilityScale")
        if vScale and vScale > 0 then
            coordinator.marketEngine.volatilityScale = vScale
        end
    end

    -- Forage lift of crop stress held in autumn and winter (issue #190).
    if coordinator and coordinator.rweIntegration then
        local heldStr = xmlFile:getString("marketDynamics.cropStress#heldFactor")
        if heldStr then coordinator.rweIntegration:restoreHeld(heldStr) end
    end

    -- ── Integration state ─────────────────────────────────────────────────
    UPIntegration.load(xmlFile, "marketDynamics.upIntegration")

    xmlFile:delete()
    MDMLog.info("MarketSerializer: restored version " .. version)
end

-- =========================================================
-- StateLedger twins (in-memory table form of the STATE portion)
-- =========================================================
-- toTable / applyTable are the plain-Lua-table twins of the state that save()
-- writes and load() reads, for the optional FS25_StateLedger bedrock module
-- MarketDynamics_State. They carry the DURABLE market state only:
--   * futures contracts        (the #51-critical, money-adjacent state)
--   * prices + history          (per fillTypeIndex)
--   * world-event cooldowns      (lastFiredAt per event)
--   * lastGameTime, volatilityScale
--
-- They deliberately do NOT carry:
--   * settings                  (SettingsHub's domain; own XML is the fallback)
--   * active world events        (transient + they apply price modifiers when
--                                 loaded, so re-applying them here on top of the
--                                 own-XML load would double the modifier. load()
--                                 owns active events; the own XML stays in sync
--                                 because both files are written in the same save)
--   * UPIntegration state        (restored by load() from the own XML; contracts
--                                 keep their upDealId so reregisterActiveContracts
--                                 rebuilds the linkage after applyTable)
--
-- IMPORTANT: keep this in sync with save()/load() above. A new persisted contract
-- or price field must be added in all four places or the ledger silently drops it.
--
-- Numbers round-trip exactly through StateLedgerXML (stored as %.17g), so unlike
-- the own-XML path there is no C++ 32-bit-float truncation to dodge with strings.
-- The one exception is lastFiredAt, whose "never fired" default is -math.huge:
-- StateLedgerXML coerces non-finite numbers to 0, which would flip the semantics,
-- so it is carried as a string and parsed back.

function MarketSerializer:toTable(coordinator)
    local calendar = writesCalendarState(coordinator)
    local out = {
        version      = calendar and 3 or 2,
        lastGameTime = MDMUtil.getGameTime(),
        lastMonotonicTime = calendar and MDMUtil.getMonotonicTime() or nil,
        contractClock = CONTRACT_CLOCK_MARK,
        contractClockTime = MDMUtil.getMonotonicTime(),
    }

    -- Futures contracts (array; each carries its own id)
    local contracts = {}
    if coordinator.futuresMarket and coordinator.futuresMarket.contracts then
        for _, c in pairs(coordinator.futuresMarket.contracts) do
            contracts[#contracts + 1] = {
                id                = c.id,
                farmId            = c.farmId,
                fillTypeIndex     = c.fillTypeIndex,
                fillTypeName      = c.fillTypeName,
                quantity          = c.quantity,
                lockedPrice       = c.lockedPrice,
                deliveryTime      = c.deliveryTime or 0,
                deliveryStartTime = c.deliveryStartTime or 0,
                bcManaged         = c.bcManaged == true,
                delivered         = c.delivered or 0,
                valueReceived     = c.valueReceived or 0,
                status            = c.status or "active",
                isRealDays        = c.isRealDays or false,
                createdTimeScale  = c.createdTimeScale or 1,
                upDealId          = c.upDealId and tostring(c.upDealId) or nil,
            }
        end
    end
    out.contracts = contracts

    -- Prices + history (array; each carries its fillTypeIndex)
    local prices = {}
    if coordinator.marketEngine then
        for index, entry in pairs(coordinator.marketEngine.prices) do
            local history = {}
            if entry.history then
                for m, h in ipairs(entry.history) do
                    history[m] = { price = h.price, time = h.time }
                end
            end
            prices[#prices + 1] = {
                index             = index,
                fillTypeName      = nameOfIndex(index),
                current           = entry.current,
                volatilityFactor  = entry.volatilityFactor or 1,
                lastHistoryDay    = calendar and entry.lastHistoryDay or nil,
                history           = history,
            }
        end
        out.volatilityScale = coordinator.marketEngine.volatilityScale or 1.0
    end
    out.prices = prices
    if coordinator.rweIntegration and coordinator.rweIntegration.heldFactor then
        out.cropStressHeld = tostring(coordinator.rweIntegration.heldFactor)
    end

    -- World-event cooldowns (array of { id, lastFiredAt-as-string,
-- lastFiredMonotonicMs-as-string-or-nil }). Never-fired stays a missing record.
    local cooldowns = {}
    if coordinator.worldEvents and coordinator.worldEvents.registry then
        for id, event in pairs(coordinator.worldEvents.registry) do
            cooldowns[#cooldowns + 1] = {
                id                    = id,
                lastFiredAt           = tostring(event.lastFiredAt),
                lastFiredMonotonicMs  = (calendar and event.lastFiredMonotonicMs) and tostring(event.lastFiredMonotonicMs) or nil,
            }
        end
    end
    out.eventCooldowns = cooldowns

    return out
end

function MarketSerializer:applyTable(coordinator, data)
    if type(data) ~= "table" or coordinator == nil then return false end

    -- Contracts: the ledger is the source of truth, so clear the set imported from
    -- the own XML and rebuild it from the ledger block. nextId is a monotonic
    -- high-water mark (never reset) so an id is never reused.
    local legacyPriceRows, legacyContracts = 0, 0
    local clockOffset = contractClockOffset(data.contractClock == CONTRACT_CLOCK_MARK,
        tonumber(data.lastGameTime), tonumber(data.lastMonotonicTime))
    if coordinator.futuresMarket and type(data.contracts) == "table" then
        local fm = coordinator.futuresMarket
        for k in pairs(fm.contracts) do fm.contracts[k] = nil end
        for _, c in ipairs(data.contracts) do
            local id = c.id
            local deliveryTime = tonumber(c.deliveryTime)
            if id and deliveryTime and deliveryTime > 0 then
                local ftIndex, how, ftName = resolveSavedContractFillType(c.fillTypeName, c.fillTypeIndex)
                if how == "title" or how == "index" then
                    MDMLog.warn(string.format("MarketSerializer.applyTable: contract %s saved the display text '%s' as its fill type name (an older build); restored by %s as '%s' (index %s). The next save writes the internal name.", tostring(id), tostring(c.fillTypeName), how == "title" and "title" or "its saved index", tostring(ftName), tostring(ftIndex)))
                elseif how == "unknown" then
                    MDMLog.warn(string.format("MarketSerializer.applyTable: contract %s names fill type '%s' which is not registered in this session; kept unresolved (no delivery can match it) until that product is back", tostring(id), tostring(c.fillTypeName)))
                    ftIndex = nil
                elseif how == "legacy" then
                    legacyContracts = legacyContracts + 1
                elseif ftIndex ~= c.fillTypeIndex then
                    MDMLog.info(string.format("MarketSerializer.applyTable: contract %s fill type '%s' moved from index %s to %s", tostring(id), c.fillTypeName, tostring(c.fillTypeIndex), tostring(ftIndex)))
                end
                fm.contracts[id] = {
                    id                = id,
                    farmId            = c.farmId,
                    fillTypeIndex     = ftIndex,
                    fillTypeName      = ftName or c.fillTypeName or nameOfIndex(ftIndex),
                    quantity          = c.quantity,
                    lockedPrice       = c.lockedPrice,
                    deliveryTime      = toContractClock(deliveryTime, clockOffset, true),
                    deliveryStartTime = toContractClock(tonumber(c.deliveryStartTime) or 0, clockOffset, false),
                    bcManaged         = c.bcManaged == true,  -- preserved from ledger/NetworkSync
                    delivered         = c.delivered or 0,
                    valueReceived     = c.valueReceived or 0,
                    status            = c.status or "active",
                    upDealId          = c.upDealId,
                    isRealDays        = c.isRealDays or false,
                    createdTimeScale  = c.createdTimeScale or 1,
                }
                if id >= fm.nextId then fm.nextId = id + 1 end
            else
                MDMLog.warn("MarketSerializer.applyTable: contract with invalid id/deliveryTime — skipping")
            end
        end
    end

    -- Prices: overwrite by fill type NAME (the index may have moved) and
    -- recalculate; a legacy row without a name is applied by its index.
    if coordinator.marketEngine and type(data.prices) == "table" then
        for _, p in ipairs(data.prices) do
            local index, how = resolveSavedFillType(p.fillTypeName, p.index)
            if how == "unknown" then
                MDMLog.warn(string.format("MarketSerializer.applyTable: price row for fill type '%s' (saved index %s) is not registered in this session; row skipped", tostring(p.fillTypeName), tostring(p.index)))
            elseif how == "legacy" then
                legacyPriceRows = legacyPriceRows + 1
            elseif index ~= p.index then
                MDMLog.info(string.format("MarketSerializer.applyTable: price row '%s' moved from index %s to %s", p.fillTypeName, tostring(p.index), tostring(index)))
            end
            if index then
                local entry = coordinator.marketEngine.prices[index]
                if entry then
                    entry.current    = p.current or entry.current
                    entry.volatilityFactor = p.volatilityFactor or entry.volatilityFactor
                    if p.lastHistoryDay then entry.lastHistoryDay = p.lastHistoryDay end
                    entry.history    = {}
                    if type(p.history) == "table" then
                        for _, h in ipairs(p.history) do
                            if h.price and h.time then
                                table.insert(entry.history, { price = h.price, time = h.time })
                            end
                        end
                    end
                    coordinator.marketEngine:_recalculate(index)
                end
            end
        end
        if data.volatilityScale and data.volatilityScale > 0 then
            coordinator.marketEngine.volatilityScale = data.volatilityScale
        end
    end
    if data.cropStressHeld ~= nil and coordinator.rweIntegration then
        coordinator.rweIntegration:restoreHeld(data.cropStressHeld)
    end
    logLegacy("ledger", legacyPriceRows, legacyContracts)

    -- lastGameTime: prevents contracts from expiring immediately on reload.
    if data.lastGameTime then
        coordinator.lastSavedGameTime = tonumber(data.lastGameTime) or coordinator.lastSavedGameTime
    end
    -- v3 canonical monotonic time at save.
    if data.lastMonotonicTime then
        coordinator.lastSavedMonotonicTime = tonumber(data.lastMonotonicTime) or nil
    end
    if tonumber(data.contractClockTime) then
        coordinator.lastSavedContractTime = tonumber(data.contractClockTime)
    elseif tonumber(data.lastMonotonicTime) then
        coordinator.lastSavedContractTime = tonumber(data.lastMonotonicTime)
    elseif clockOffset ~= nil and tonumber(data.lastGameTime) and tonumber(data.lastGameTime) > 0 then
        coordinator.lastSavedContractTime = toContractClock(tonumber(data.lastGameTime), clockOffset, true)
    end

    -- Event cooldowns: overwrite by id (only for events still in the registry).
    -- v2 data migrates the canonical firing time from the public field at the
    -- current clock offset; never-fired stays a missing record.
    if coordinator.worldEvents and coordinator.worldEvents.registry
        and type(data.eventCooldowns) == "table" then
        local legacyNow = MDMUtil.getGameTime()
        local monoNow   = MDMUtil.getMonotonicTime()
        for _, e in ipairs(data.eventCooldowns) do
            if e.id and coordinator.worldEvents.registry[e.id] then
                local event = coordinator.worldEvents.registry[e.id]
                event.lastFiredAt = tonumber(e.lastFiredAt) or -math.huge
                if e.lastFiredMonotonicMs then
                    event.lastFiredMonotonicMs = tonumber(e.lastFiredMonotonicMs)
                elseif event.lastFiredAt and event.lastFiredAt > -math.huge / 2 then
                    event.lastFiredMonotonicMs = monoNow + (event.lastFiredAt - legacyNow)
                end
            end
        end
    end

    return true
end

-- =========================================================
-- Snapshot selection & restore finalization (v3, RSF-F203)
-- =========================================================
-- selectMarketSnapshot picks the freshest complete market bundle between the
-- optional StateLedger block and the own-XML snapshot:
--   * a valid v3 ledger selects its COMPLETE snapshot (prices + calendar
--     cursor travel together; its included empty active-events set is not
--     patched from the own XML);
--   * an invalid v3 ledger falls back to a valid own v3 snapshot;
--   * a legacy v2 ledger keeps its price state but gets NO guessed calendar
--     cursor (first anchoring happens at the next observation) and replays
--     active events only when the own snapshot's lastGameTime matches;
--   * otherwise the own snapshot (or an empty bundle) is the fallback.
-- Returns the selected snapshot table and a source label.

function MarketSerializer:selectMarketSnapshot(ledger, own)
    if ledger and ledger.version == 3 and ledger.valid then
        return ledger, "ledger3"
    end
    if own and own.version == 3 and own.valid then
        return own, "own3"
    end
    if ledger and ledger.version == 2 then
        return {
            prices       = ledger.prices,
            calendar     = nil,
            activeEvents = (own and own.lastGameTime == ledger.lastGameTime) and own.activeEvents or {},
        }, "legacy"
    end
    return own or { activeEvents = {} }, "fallback"
end

-- Anchor the coordinator's calendar cursors to the current monotonic time so
-- the first quote step after a restore fires at the next farming-hour boundary
-- (always within one hour) instead of replaying unobserved hours from a stale
-- or missing cursor. History rows already restored are preserved; the next
-- endpoint-day snapshot appends on the first newly observed day.
function MarketSerializer:finalizeRestore(coordinator)
    if not coordinator then return end
    local monoNow = MDMUtil.getMonotonicTime()
    coordinator.lastObservedMs = monoNow
    coordinator.processedHour  = math.floor(monoNow / 3600000)
    coordinator.refreshDay     = math.floor(monoNow / 86400000)
    coordinator.lastHistoryDay = math.floor(monoNow / 86400000)
    MDMLog.info("MarketSerializer: restore finalized — next quote step within the current farming hour")
end

-- Incumbent selected after load (RSF-F203 :137), possibly from a v3 save:
-- project the canonical event dates into the legacy public fields at the
-- current clock offset, then drop the live calendar cursors and canonical
-- deadlines so the incumbent timers own subsequent progress and the next save
-- carries no stale v3 bundle. Draws no quote and fires no event.
function MarketSerializer:projectIncumbentRestore(coordinator)
    if not coordinator then return end
    local legacyNow = MDMUtil.getGameTime()
    local monoNow   = MDMUtil.getMonotonicTime()
    local offset    = legacyNow - monoNow

    local we = coordinator.worldEvents
    if we then
        if we.active then
            for _, active in pairs(we.active) do
                if active.endsAtMonotonicMs then
                    active.endsAt = active.endsAtMonotonicMs + offset
                    active.endsAtMonotonicMs = nil
                end
            end
        end
        if we.registry then
            for _, event in pairs(we.registry) do
                if event.lastFiredMonotonicMs then
                    event.lastFiredAt = event.lastFiredMonotonicMs + offset
                    event.lastFiredMonotonicMs = nil
                end
                event.cooldownUntilMonotonicMs = nil
            end
        end
    end

    local engine = coordinator.marketEngine
    if engine then
        if engine.prices then
            for _, entry in pairs(engine.prices) do
                entry.lastHistoryDay = nil
            end
        end
        engine.intradayTimer = 0
    end

    coordinator.lastObservedMs = nil
    coordinator.processedHour  = nil
    coordinator.refreshDay     = nil
    coordinator.lastHistoryDay = nil
    coordinator.lastSavedMonotonicTime = nil
    MDMLog.info("MarketSerializer: incumbent restore, canonical dates projected to legacy fields, calendar cursor dropped")
end
