--!load: src/MarketSerializer.lua, src/MarketEngine.lua, src/FuturesMarket.lua
-- A career loads and saves only its own market file, <savegameDirectory>/FS25_MarketDynamics.xml.
-- Before: with no own file, load also read savegame<index>/ and tempsavegame/ in the profile folder,
-- and the last hit won, so a new career could import another career's contracts and prices; save
-- could write into the shared folder. Runs the real MarketSerializer save/load against a fake file
-- system keyed by path. Logic evidence only: no native XML, no engine.

MDMUtil = { getGameTime = function() return 1000 end, getMonotonicTime = function() return 1000 end }
UPIntegration = { save = function() end, load = function() end }
MDMLog = { info = function() end, warn = function() end, debug = function() end, error = function() end }
g_fillTypeManager = nil

local function fakeXML(store)
    store = store or {}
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

local files, loads, creates
local function reset() files, loads, creates = {}, {}, {} end
fileExists = function(p) return files[p] ~= nil end
XMLFile = {
    create = function(_, p) creates[#creates + 1] = p local x = fakeXML() files[p] = x return x end,
    load = function(_, p) loads[#loads + 1] = p return files[p] end,
}
getUserProfileAppPath = function() return "profile/" end

local function coordinator(contracts)
    return { marketEngine = MarketEngine.new(), futuresMarket = { contracts = contracts or {}, nextId = 1 },
             worldEvents = { registry = {}, active = {} }, settings = {} }
end
local function contract(id, farm)
    return { id = id, farmId = farm or 1, fillTypeIndex = 3, fillTypeName = "WHEAT", quantity = 1000, lockedPrice = 2,
             deliveryTime = 9000, deliveryStartTime = 0, delivered = 0, valueReceived = 0, status = "active" }
end
local function count(c) local n = 0 for _ in pairs(c.futuresMarket.contracts) do n = n + 1 end return n end

-- A file image holding one active contract, made by the real save.
local function imageWith(id)
    local saved = {}
    g_currentMission = { missionInfo = { savegameDirectory = "other/" }, isServer = true, isClient = true }
    XMLFile.create = function(_, p) local x = fakeXML() saved.x = x return x end
    MarketSerializer:save(coordinator({ [id] = contract(id) }))
    local img = saved.x
    XMLFile.create = function(_, p) creates[#creates + 1] = p local x = fakeXML() files[p] = x return x end
    return img
end
local IMG = imageWith(7)
local function img() return fakeXML(IMG.store) end

local function mission(dir, index)
    g_currentMission = { missionInfo = { savegameDirectory = dir, savegameIndex = index or 3 }, isServer = true, isClient = true }
end

-- A. directory set, no own file, a shared tempsavegame file exists: start fresh, never open it.
reset(); files["profile/tempsavegame/FS25_MarketDynamics.xml"] = img()
mission("profile/savegame3")
local a = coordinator(); MarketSerializer:load(a)
T.eq("A1 a career without its own file does not import tempsavegame", count(a), 0)
T.eq("A2 the shared file was never opened", #loads, 0)

-- B. the slot folder file of the index is no source either.
reset(); files["profile/savegame3/FS25_MarketDynamics.xml"] = img()
mission("profile/savegame9/", 3)
local b = coordinator(); MarketSerializer:load(b)
T.eq("B1 a career does not import another folder of the slot index", count(b), 0)
T.eq("B2 nothing opened", #loads, 0)

-- C. directory nil (a career never saved): fresh, both fallback files present.
reset(); files["profile/savegame3/FS25_MarketDynamics.xml"] = img(); files["profile/tempsavegame/FS25_MarketDynamics.xml"] = img()
mission(nil)
local c = coordinator(); MarketSerializer:load(c)
T.eq("C1 an unsaved career loads fresh", count(c), 0)
T.eq("C2 no file opened", #loads, 0)

-- D. invariant: the career's own file loads, and wins over the shared one.
reset(); files["profile/tempsavegame/FS25_MarketDynamics.xml"] = img()
local own = imageWith(5)
files["dir/FS25_MarketDynamics.xml"] = fakeXML(own.store)
mission("dir")
local d = coordinator(); MarketSerializer:load(d)
T.eq("D1 own file loads", count(d), 1)
T.ok("D2 it is the own contract, not the shared one", d.futuresMarket.contracts[5] ~= nil and d.futuresMarket.contracts[7] == nil)
T.eq("D3 only the own file was opened", #loads, 1)

-- E. save writes only into the career's own folder.
reset(); files["profile/tempsavegame/FS25_MarketDynamics.xml"] = img(); files["profile/savegame3/FS25_MarketDynamics.xml"] = img()
mission(nil)
MarketSerializer:save(coordinator({ [1] = contract(1) }))
T.eq("E1 an unsaved career writes nothing into a shared folder", #creates, 0)
creates = {}
mission("dir")
MarketSerializer:save(coordinator({ [1] = contract(1) }))
T.eq("E2 a career with a directory writes one file", #creates, 1)
T.eq("E3 at its own path", creates[1], "dir/FS25_MarketDynamics.xml")

-- F. no mission info at all: still fresh, no error.
reset(); g_currentMission = nil
local f = coordinator(); MarketSerializer:load(f)
T.eq("F1 no mission loads nothing", count(f), 0)
g_currentMission = nil
