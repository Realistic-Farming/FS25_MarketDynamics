#!/usr/bin/env python3
"""Mutation battery for MD #189 (each station keeps its own price, R multiplies it). Each mutant edits one src file once
(anchor must match exactly once), runs the suite, and must be KILLED. Run from the repo root."""
import subprocess, sys, pathlib
H = pathlib.Path("src/PriceHook.lua")
E = pathlib.Path("src/MarketEngine.lua")
S = pathlib.Path("src/md16/Md16SalePhase.lua")
M = [
 ("old hook: engine price replaces the station price", H, "return price * factor * premium", "return engine:getPrice(fillTypeIndex) * premium"),
 ("client multiplies again", H, "if self.isServer == false then", "if false then"),
 ("client check inverted", H, "if self.isServer == false then", "if self.isServer == true then"),
 ("toolType not forwarded", H, "superFunc(self, fillTypeIndex, toolType)", "superFunc(self, fillTypeIndex)"),
 ("R squared", H, "return price * factor * premium", "return price * factor * factor * premium"),
 ("R inverted", E, "local ratio = entry.current / entry.base", "local ratio = entry.base / entry.current"),
 ("purchasable cap removed", H, "            if factor > 1 then\n                local purchasable", "            if false then\n                local purchasable"),
 ("cap also below the base", H, "            if factor > 1 then\n                local purchasable", "            do\n                local purchasable"),
 ("cap drops the premium", H, "return price * factor * premium", "return price * factor"),
 ("big bags counted", H, 'if name == "PALLETS" then', 'if name == "PALLETS" or name == "BIGBAGS" then'),
 ("futures ignore Dynamic Prices off", H, "if engine ~= nil and not (g_MarketDynamics.settings and not g_MarketDynamics.settings.pricesEnabled) then", "if engine ~= nil then"),
 ("empty pallet counts", H, "if startType ~= nil and level > 0 then", "if startType ~= nil and level >= 0 then"),
 ("buying stations ignored", H, "if provided then set[index] = true end", "if false then set[index] = true end"),
 ("hidden pallets skipped", H, 'if isPallet and type(item.xmlFilename) == "string"', 'if isPallet and item.showInStore ~= false and type(item.xmlFilename) == "string"'),
 ("pallet source ignored", H, "pcall(readPalletFillTypes, set)", "-- no pallets"),
 ("purchasable cache never refreshed", H, "count == purchasableStationCount and", "true and"),
 ("cache survives a mission change", H, "and purchasableOwner == g_currentMission.storageSystem then", "then"),
 ("NaN factor passes", E, "if ratio ~= ratio or ratio == math.huge or ratio < 0 then return nil end", ""),
 ("empty shop gets cached", H, "if not okPallets or sawItems == false then", "if false then"),
 ("premium dropped", H, "premium = md16Rate / baselineRate", "premium = 1"),
 ("premium is the absolute rate", H, "premium = md16Rate / baselineRate", "premium = md16Rate"),
 ("rateFor loses the baseline", S, "return top.rate, top.baselineRate", "return top.rate"),
 ("untracked returns zero", H, "                return price\n            end\n\n            -- [MD-16]", "                return 0\n            end\n\n            -- [MD-16]"),
 ("Dynamic Prices off ignored", H, "if g_MarketDynamics.settings and not g_MarketDynamics.settings.pricesEnabled then\n                return price\n            end\n\n            -- A client", "if false then\n                return price\n            end\n\n            -- A client"),
 ("futures record the station price", H, "pricePerLiter = engine:getPrice(fillTypeIndex)", "pricePerLiter = nil"),
 ("futures record R-free price at the station", H, "pricePerLiter = station:getEffectiveFillTypePrice(fillTypeIndex)\n            end", "pricePerLiter = station:getEffectiveFillTypePrice(fillTypeIndex)\n            end\n            pricePerLiter = pricePerLiter * 2"),
]
orig = {f: f.read_text() for f in (H, E, S)}
bad = 0
try:
    for name, f, old, new in M:
        if orig[f].count(old) != 1:
            print("ANCHOR FAIL", name, orig[f].count(old)); bad += 1; continue
        f.write_text(orig[f].replace(old, new))
        try:
            r = subprocess.run(["node", "tools/test/run-tests.mjs"], capture_output=True, text=True, timeout=240)
            killed = r.returncode != 0
        except subprocess.TimeoutExpired:
            killed = True
        print(("KILLED  " if killed else "SURVIVED"), name)
        bad += 0 if killed else 1
        f.write_text(orig[f])
finally:
    for f, t in orig.items(): f.write_text(t)
print("killed %d of %d" % (len(M) - bad, len(M)))
sys.exit(1 if bad else 0)
