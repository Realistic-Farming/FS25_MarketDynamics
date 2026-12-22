-- RWEIntegration.lua
-- Bridges FS25_SeasonalCropStress data into MarketDynamics price modifiers.
--
-- CropStress detection: g_currentMission.cropStressManager (set by CS's Mission00.load hook).
-- Pattern mirrors BCIntegration/UPIntegration: detected once in onMissionLoaded, then polled.
--
-- EC-6 (brief v1.7 section 3.2): this file no longer reads FS25_RandomWorldEvents.
-- RandomWorldEvents prices its own events through the registered consumer modifier
-- (MarketDynamics:registerPriceModifier), and MarketDynamics advertises that with
-- rweConsumerContractVersion = 1. A second reader here would apply two price paths
-- to one event. The file name and the MDMRWEIntegration alias are kept for the
-- construction in MarketDynamics.lua.

MDMExternalIntegration = MDMExternalIntegration or {}
MDMExternalIntegration.__index = MDMExternalIntegration

local CS_MODIFIER_ID         = "cs_stress_pressure"
-- A field is "critical" when Seasonal Crop Stress takes this share of its yield or more
-- (1 - getYieldKeepFactor: drought, heat and frost). Derived, not measured: the old line,
-- fieldStress 0.70, times that mod's factory Max Yield Loss 0.30
-- (CropStressSettings DEFAULTS.maxYieldLoss, CropStressModifier.MAX_YIELD_LOSS).
local CS_CRITICAL_LOSS       = 0.70 * 0.30
local CS_LOSS_TOLERANCE      = 1e-9                  -- 1 - (1 - 0.21) is a hair under 0.21
local CS_CRITICAL_THRESHOLD  = 0.70                  -- fieldStress line, only for a build with no getYieldKeepFactor
local CS_MILD_FRACTION       = 0.25                  -- >25% critical fields → mild price pressure
local CS_STRONG_FRACTION     = 0.55                  -- >55% critical fields → strong pressure

function MDMExternalIntegration.new(engine)
    local self = setmetatable({}, MDMExternalIntegration)
    self.engine = engine
    -- CropStress state
    self.cropStressManager = nil
    self.lastCsCheckMonotonicDay = nil    -- calendar path: monotonic day cursor
    self.lastCsModifierFactor = nil
    self.heldFactor = nil                 -- forage lift held in autumn and winter (saved)
    return self
end

-- Called once from MarketDynamics:onMissionLoaded(): detect SeasonalCropStress.
function MDMExternalIntegration:detect()
    local cs = g_currentMission and g_currentMission.cropStressManager
    if cs then
        self.cropStressManager = cs
        MDMLog.info("MDMExternalIntegration: FS25_SeasonalCropStress detected — widespread crop stress will lift forage prices")
    end
end

-- Called every frame from MarketDynamics:update(dt). economicModel is the
-- session's latched model ("incumbent" | "calendar"). Only the calendar path
-- works per frame; the incumbent checks once per in-game day through
-- onIncumbentDay, and a pure client (nil) does nothing here.
function MDMExternalIntegration:update(dt, economicModel)
    if economicModel == "calendar" then
        self:_updateCropStressCalendar()
    end
end

-- ── CropStress ───────────────────────────────────────────────────────────────

-- Incumbent path: check CropStress supply pressure once per in-game day.
-- Called by MarketDynamics:_onIncumbentDayChanged from the engine's DAY_CHANGED
-- message. MAINTENANCE row 303: this used to add up the frame's dt to
-- 86,400,000 ms, but dt is real time and the sum was never saved, so the check
-- waited for 24 real hours of play and effectively never ran.
function MDMExternalIntegration:onIncumbentDay()
    if not self.cropStressManager then return end
    self:_evaluateCropStress()
end

-- Calendar path: check CropStress supply pressure once per newly crossed
-- farming day (canonical monotonic day, RSF-F203). A time jump crosses days
-- without replaying intermediate checks; the current day's state is evaluated
-- once.
function MDMExternalIntegration:_updateCropStressCalendar()
    if not self.cropStressManager then return end

    local monoDay = MDMUtil.getMonotonicDay()
    if monoDay == self.lastCsCheckMonotonicDay then return end
    self.lastCsCheckMonotonicDay = monoDay

    self:_evaluateCropStress()
end

-- Forage fill types that crop stress lifts (issue #190, R-162). Names are resolved at
-- every evaluation, not when the file loads, so a fill type that appears later is
-- found; a name with no base price in the engine is skipped.
MDMExternalIntegration.CS_FORAGE_NAMES = { "SILAGE", "GRASS_WINDROW", "DRYGRASS_WINDROW", "STRAW", "FORAGE", "CHAFF" }

-- Fill type indices of the forage list that the engine prices right now.
function MDMExternalIntegration:_forageIndices()
    local out = {}
    local ftm = g_fillTypeManager
    if ftm == nil or ftm.getFillTypeIndexByName == nil then return out end
    for _, name in ipairs(MDMExternalIntegration.CS_FORAGE_NAMES) do
        local idx = ftm:getFillTypeIndexByName(name)
        if idx ~= nil and self.engine.prices[idx] ~= nil then out[#out + 1] = idx end
    end
    return out
end

-- Whether one field counts as critical. getYieldKeepFactor answers nil while Seasonal
-- Crop Stress is switched off: no loss then, not the stress it last stored.
local function isCriticalField(cs, fieldStress, fieldId)
    if type(cs.getYieldKeepFactor) ~= "function" then
        return (tonumber(fieldStress[fieldId]) or 0) >= CS_CRITICAL_THRESHOLD
    end
    local keep = tonumber(cs:getYieldKeepFactor(fieldId))
    return keep ~= nil and 1 - keep >= CS_CRITICAL_LOSS - CS_LOSS_TOLERANCE
end

-- Share of critical stress over the player-owned fields that carry a crop, weighted by
-- area. Seasonal Crop Stress restores a 0 row for NPC fields and for bare land; those
-- no longer dilute the share, so the same stress prices the same before and after a
-- reload. Returns critical area, total area, field count (nil, 0, 0 when unreadable).
function MDMExternalIntegration:_criticalShare()
    local cs = self.cropStressManager
    local modifier = cs and cs.stressModifier
    if not modifier or not modifier.fieldStress then return nil, 0, 0 end
    local fields = cs.fieldById
    if type(fields) ~= "table" then return nil, 0, 0 end
    local lastCrop = modifier.lastFruitTypeIndex or {}
    local owned = cs.isFarmlandPlayerOwned
    if owned == nil then
        owned = function(id)
            local map = g_farmlandManager and g_farmlandManager.farmlandMapping
            local farmId = map and map[id]
            return farmId ~= nil and farmId > 0
        end
    end
    local total, critical, count = 0, 0, 0
    for fieldId, field in pairs(fields) do
        local area = type(field) == "table" and tonumber(field.areaHa) or nil
        if area ~= nil and area > 0 and area < math.huge
           and lastCrop[fieldId] ~= nil
           and owned(fieldId) == true then
            total = total + area
            count = count + 1
            if isCriticalField(cs, modifier.fieldStress, fieldId) then critical = critical + area end
        end
    end
    return critical, total, count
end

-- True from the first reading in autumn until the first spring reading (autumn and
-- winter): the hold below runs only there. Before autumn (spring, summer) the lift
-- follows the live stress. Unknown season (no environment, no Season table) is not a
-- hold season, so the lift then ends when the stress ends, as before.
local function inHoldSeason()
    local env = g_currentMission and g_currentMission.environment
    if env == nil or Season == nil or env.currentSeason == nil then return false end
    return env.currentSeason == Season.AUTUMN or env.currentSeason == Season.WINTER
end

-- Put the stress modifier on exactly the forage fill types the engine prices, at
-- `factor` (nil = none). Safe to call again with the same factor: it adds what is
-- missing (a fill type that appeared later) and changes nothing else.
function MDMExternalIntegration:_applyStressModifier(factor)
    local engine = self.engine
    local wanted = {}
    if factor then
        for _, idx in ipairs(self:_forageIndices()) do wanted[idx] = true end
    end
    for fillTypeIndex, entry in pairs(engine.prices) do
        local have, ok = false, true
        for _, m in ipairs(entry.modifiers) do
            if m.id == CS_MODIFIER_ID then
                have = true
                if m.factor ~= factor then ok = false end
            end
        end
        if have and (not wanted[fillTypeIndex] or not ok) then
            engine:removeModifierById(fillTypeIndex, CS_MODIFIER_ID)
            have = false
        end
        if wanted[fillTypeIndex] and not have then
            engine:addModifier({ id = CS_MODIFIER_ID, fillTypeIndex = fillTypeIndex, factor = factor })
        end
    end
    self.lastCsModifierFactor = factor
end

-- Restore the held factor from a save (MarketSerializer) and apply it at once, so a
-- reload in the middle of the hold does not wait for the next day check.
function MDMExternalIntegration:restoreHeld(factor)
    factor = tonumber(factor)
    if factor == nil or factor <= 1 or factor ~= factor or factor == math.huge then return end
    -- Only a session that can keep it: the server (a client keeps the quote it is sent),
    -- with Seasonal Crop Stress present (nothing else would ever lift it), in autumn
    -- or winter (spring and summer have no hold). Otherwise the saved value is dropped, and the next
    -- save no longer writes it.
    if g_server == nil or self.cropStressManager == nil or not inHoldSeason() then return end
    self.heldFactor = factor
    self:_applyStressModifier(factor)
end

-- Shared evaluation: share of critical area over owned cropped fields and apply/lift
-- the forage modifier. From the first reading in autumn the highest factor seen is held
-- until the first spring reading, so the lift lasts through the winter after the harvest
-- has cleared the stress. Before autumn the lift follows the live stress.
function MDMExternalIntegration:_evaluateCropStress()
    local critical, total, count = self:_criticalShare()
    critical = critical or 0   -- unreadable tables: no live reading; the spring reset and the hold still run

    local liveFactor = nil
    if total > 0 then
        local critFrac = critical / total
        if critFrac >= CS_STRONG_FRACTION then
            liveFactor = 1.12  -- severe supply pressure
        elseif critFrac >= CS_MILD_FRACTION then
            liveFactor = 1.06  -- mild supply pressure
        end
    end

    local newFactor = liveFactor
    if not inHoldSeason() then
        self.heldFactor = nil
    else
        if liveFactor ~= nil and (self.heldFactor == nil or liveFactor >= self.heldFactor) then
            self.heldFactor = liveFactor
        end
        newFactor = self.heldFactor
    end

    local before = self.lastCsModifierFactor
    self:_applyStressModifier(newFactor)
    if newFactor ~= before then
        if newFactor then
            MDMLog.info(string.format(
                "MDMExternalIntegration: CropStress forage pressure -> factor %.2f (live %s, %.1f of %.1f ha critical on %d fields)",
                newFactor, tostring(liveFactor), critical, total, count))
        else
            MDMLog.info("MDMExternalIntegration: CropStress forage pressure lifted")
        end
    end
end

-- ── Shared ───────────────────────────────────────────────────────────────────

function MDMExternalIntegration:cleanup()
    -- Remove CS modifier
    if self.lastCsModifierFactor then
        for fillTypeIndex in pairs(self.engine.prices) do
            self.engine:removeModifierById(fillTypeIndex, CS_MODIFIER_ID)
        end
    end
    self.cropStressManager = nil
    self.lastCsModifierFactor = nil
    self.heldFactor = nil
end

-- Backward-compatible alias (was MDMRWEIntegration before crop stress was added)
MDMRWEIntegration = MDMExternalIntegration
