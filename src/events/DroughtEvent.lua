-- DroughtEvent.lua
-- A regional drought in a major producing area cuts supply — grain prices rise.
--
-- Intensity 0-1 maps to a +10%..+35% price boost on affected crops:
--   factor = 1.10 + intensity * 0.25   (1.10x at min, 1.35x at max)
--
-- Affected crops: wheat, barley, canola, maize, sunflower
-- Duration: 6-14 game months | Cooldown: 12 game months | about 0.08 a year
--
-- Author: tison (dev-1)

local EVENT_ID = "drought"

local AFFECTED_CROPS = { "wheat", "barley", "canola", "maize", "dryCorn", "sunflower" }

local function onFire(intensity)
    if not g_MarketDynamics then return end
    if not g_fillTypeManager then MDMLog.warn("g_fillTypeManager nil") return end

    local factor = 1.10 + intensity * 0.25  -- 1.10x to 1.35x

    for _, cropName in ipairs(AFFECTED_CROPS) do
        local fillType = g_fillTypeManager:getFillTypeByName(cropName:upper())
        if fillType then
            g_MarketDynamics.marketEngine:addModifier({
                id            = EVENT_ID .. "_" .. cropName,
                fillTypeIndex = fillType.index,
                factor        = factor,
            })
        end
    end

    MDMEventConfig.applyExtra(EVENT_ID, factor)
    MDMLog.info("DroughtEvent fired — factor " .. string.format("%.2f", factor))
end

local function onExpire(intensity)
    if not g_MarketDynamics then return end
    if not g_fillTypeManager then MDMLog.warn("g_fillTypeManager nil") return end

    for _, cropName in ipairs(AFFECTED_CROPS) do
        local fillType = g_fillTypeManager:getFillTypeByName(cropName:upper())
        if fillType then
            g_MarketDynamics.marketEngine:removeModifierById(fillType.index, EVENT_ID .. "_" .. cropName)
        end
    end
    MDMEventConfig.removeExtra(EVENT_ID)
end

-- Deferred registration: MDM_pendingRegistrations is a standalone global that exists
-- before MarketDynamics is sourced. The coordinator drains it in _registerDefaultEvents().
local onLoad = onFire
local function getExtraData() return "" end

MDM_pendingRegistrations = MDM_pendingRegistrations or {}
table.insert(MDM_pendingRegistrations, {
    onLoad         = onLoad,
    getExtraData   = getExtraData,
    id             = EVENT_ID,
    nameKey        = "mdm_event_drought",
    name           = "Regional Drought",
    ratePerYear    = 0.08,    -- expected starts per game year
    minIntensity   = 0.2,
    maxIntensity   = 1.0,
    cooldownMonths = 12,
    minDurationMonths = 6,   -- game months, any days-per-month setting
    maxDurationMonths = 14,
    onFire         = onFire,
    onExpire       = onExpire,
})
