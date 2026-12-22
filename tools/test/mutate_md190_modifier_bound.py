# #190 (R-162): mutation battery for the modifier bound, the forage-only crop stress, the share
# and the hold. Each mutation breaks one part of the change, runs the whole suite, and expects a
# named FAIL; the file is restored byte-identical (sha256-checked) after each one.
# Usage: python3 tools/test/mutate_md190_modifier_bound.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

E = "src/MarketEngine.lua"
R = "src/RWEIntegration.lua"
S = "src/MarketSerializer.lua"
MUTATIONS = [
    ("B1-no-ceiling", E, one("math.max(MODIFIER_PRODUCT_MIN, math.min(MODIFIER_PRODUCT_MAX, modifierProduct))", "math.max(MODIFIER_PRODUCT_MIN, modifierProduct)"), "stacked events are not capped"),
    ("B2-no-floor", E, one("math.max(MODIFIER_PRODUCT_MIN, math.min(MODIFIER_PRODUCT_MAX, modifierProduct))", "math.min(MODIFIER_PRODUCT_MAX, modifierProduct)"), "a cutting stack goes below 0.60"),
    ("B3-ceiling-1.9", E, one("local MODIFIER_PRODUCT_MAX = 1.80", "local MODIFIER_PRODUCT_MAX = 1.90"), "wrong upper bound"),
    ("B4-ceiling-1.6", E, one("local MODIFIER_PRODUCT_MAX = 1.80", "local MODIFIER_PRODUCT_MAX = 1.60"), "a single 1.60 event is cut"),
    ("B5-floor-0.65", E, one("local MODIFIER_PRODUCT_MIN = 0.60", "local MODIFIER_PRODUCT_MIN = 0.65"), "a single 0.65 event is cut"),
    ("B6-bound-includes-volatility", E, one("local currentPrice = entry.base * entry.volatilityFactor * modifierProduct", "local currentPrice = entry.base * math.max(MODIFIER_PRODUCT_MIN, math.min(MODIFIER_PRODUCT_MAX, entry.volatilityFactor * modifierProduct))"), "the bound swallows the volatility factor"),
    ("B7-zero-clamped-to-floor", E, one("if type(f) == \"number\" and f == f and f > 0 and f < math.huge then", "if type(f) == \"number\" and f == f and f < math.huge then"), "a stray 0 or negative factor multiplies in"),
    ("B8-inf-not-skipped", E, one("f > 0 and f < math.huge then", "f > 0 then"), "an infinite factor multiplies in"),
    ("B9-log-every-time", E, one("if not self._badFactorLogged[key] then", "if true then"), "a bad factor logs on every recompute"),
    ("B10-bound-after-consumers", E, one("    modifierProduct = math.max(MODIFIER_PRODUCT_MIN, math.min(MODIFIER_PRODUCT_MAX, modifierProduct))\n", "    modifierProduct = modifierProduct\n"), "the bound is not applied at all (same as B1 and B2 together)"),
    ("F1-all-fill-types", R, one("if idx ~= nil and self.engine.prices[idx] ~= nil then out[#out + 1] = idx end", "if idx ~= nil and self.engine.prices[idx] ~= nil then out[#out + 1] = idx end\n    end\n    for idx in pairs(self.engine.prices) do out[#out + 1] = idx"), "crop stress lifts every priced fill type again"),
    ("F2-drop-chaff", R, one('"FORAGE", "CHAFF" }', '"FORAGE" }'), "CHAFF missing from the list"),
    ("F3-add-wheat", R, one('"FORAGE", "CHAFF" }', '"FORAGE", "CHAFF", "WHEAT" }'), "wheat added to the list"),
    ("F4-resolve-once", R, one("    local out = {}\n    local ftm = g_fillTypeManager\n", "    if self._fi then return self._fi end\n    local out = {}\n    self._fi = out\n    local ftm = g_fillTypeManager\n"), "the names are resolved at the first check only; a fill type registered later is never found"),
    ("F6-mild-5-percent", R, one("liveFactor = 1.06", "liveFactor = 1.05"), "the mild size changed"),
    ("F7-strong-15-percent", R, one("liveFactor = 1.12", "liveFactor = 1.15"), "the strong size changed"),
    ("C1-count-not-area", R, one("total = total + area\n            count = count + 1\n            if isCriticalField(cs, modifier.fieldStress, fieldId) then critical = critical + area end", "total = total + 1\n            count = count + 1\n            if isCriticalField(cs, modifier.fieldStress, fieldId) then critical = critical + 1 end"), "fields counted, not area"),
    ("C2-count-unowned", R, one("and owned(fieldId) == true then", "then"), "NPC land counts"),
    ("C3-count-bare-land", R, one("and lastCrop[fieldId] ~= nil\n", "\n"), "bare land dilutes the share"),
    ("C4-threshold-0.5", R, one("local CS_CRITICAL_THRESHOLD  = 0.70", "local CS_CRITICAL_THRESHOLD  = 0.50"), "critical threshold moved"),
    ("D1-no-hold", R, one("        newFactor = self.heldFactor\n", "        newFactor = liveFactor\n"), "the lift ends at harvest"),
    ("D2-hold-in-spring", R, one("    if not inHoldSeason() then\n        self.heldFactor = nil\n    else", "    if false then\n        self.heldFactor = nil\n    else"), "spring never ends the hold"),
    ("D3-hold-never-raises", R, one("if liveFactor ~= nil and (self.heldFactor == nil or liveFactor >= self.heldFactor) then", "if liveFactor ~= nil and self.heldFactor == nil then"), "a higher stress does not raise the held factor"),
    ("D4-hold-follows-live", R, one("(self.heldFactor == nil or liveFactor >= self.heldFactor)", "true"), "a milder reading lowers the held factor"),
    ("D5-unknown-season-holds", R, one("if env == nil or Season == nil or env.currentSeason == nil then return false end", "if env == nil or Season == nil or env.currentSeason == nil then return true end"), "no season readable holds forever"),
    ("D6-hold-starts-in-summer", R, one("return env.currentSeason == Season.AUTUMN or env.currentSeason == Season.WINTER", "return env.currentSeason ~= Season.SPRING"), "the hold starts outside spring (the pre-decision condition)"),
    ("D7-hold-starts-in-winter", R, one("return env.currentSeason == Season.AUTUMN or env.currentSeason == Season.WINTER", "return env.currentSeason == Season.WINTER"), "autumn is not a hold season"),
    ("D8-hold-ends-in-winter", R, one("return env.currentSeason == Season.AUTUMN or env.currentSeason == Season.WINTER", "return env.currentSeason == Season.AUTUMN"), "winter is not a hold season"),
    ("D9-summer-only-no-spring-reset", R, one("return env.currentSeason == Season.AUTUMN or env.currentSeason == Season.WINTER", "return env.currentSeason ~= Season.SPRING and env.currentSeason ~= Season.SUMMER or env.currentSeason == Season.SPRING"), "spring holds too"),
    ("S1-not-saved", S, one('        xmlFile:setString("marketDynamics.cropStress#heldFactor", tostring(held))', '        local _ = tostring(held)'), "the own XML drops the held factor"),
    ("S2-not-loaded", S, one("if heldStr then coordinator.rweIntegration:restoreHeld(heldStr) end", "if heldStr then local _ = heldStr end"), "the own XML load ignores it"),
    ("S3-twin-not-written", S, one("out.cropStressHeld = tostring(coordinator.rweIntegration.heldFactor)", "out.cropStressHeld = nil"), "the ledger twin drops it"),
    ("S4-twin-not-applied", S, one("coordinator.rweIntegration:restoreHeld(data.cropStressHeld)", "local _ = data.cropStressHeld"), "the ledger twin ignores it"),
    ("S5-restore-no-validate", R, one("if factor == nil or factor <= 1 or factor ~= factor or factor == math.huge then return end", "if factor == nil then return end"), "a junk saved value is applied"),
    ("S6-restore-not-applied", R, one("    self.heldFactor = factor\n    self:_applyStressModifier(factor)", "    self.heldFactor = factor"), "a reload in the hold waits for the next day check"),
    ("S7-restore-on-client", R, one("if g_server == nil or self.cropStressManager == nil or not inHoldSeason() then return end", "if self.cropStressManager == nil or not inHoldSeason() then return end"), "a pure client restores the lift"),
    ("S8-restore-without-scs", R, one("if g_server == nil or self.cropStressManager == nil or not inHoldSeason() then return end", "if g_server == nil or not inHoldSeason() then return end"), "the lift is restored with Seasonal Crop Stress gone, for good"),
    ("S9-restore-in-spring", R, one("if g_server == nil or self.cropStressManager == nil or not inHoldSeason() then return end", "if g_server == nil or self.cropStressManager == nil then return end"), "a spring load restores an ended hold"),
    ("U1-unreadable-returns", R, one("    critical = critical or 0   -- unreadable tables: no live reading; the spring reset and the hold still run\n", "    if critical == nil then return end\n"), "an unreadable field map skips the spring reset"),
]

def sha(path):
    with open(path, "rb") as f: return hashlib.sha256(f.read()).hexdigest()
def run_bar():
    t = os.path.join(ROOT, "tools", "test")
    out, rc = [], 0
    for cmd in (["node", os.path.join(t, "run-tests.mjs")],):
        r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", cwd=t)
        rc = rc or r.returncode
        out += (r.stdout + r.stderr).strip().splitlines()
    return rc, out

only = sys.argv[1:]
rc, out = run_bar()
if rc != 0:
    print("BASELINE IS NOT GREEN; fix that before trusting any mutation result.")
    for l in out[-8:]: print("   " + l)
    sys.exit(2)
print("baseline green")
killed = survived = bad = 0
for mid, rel, fn, why in MUTATIONS:
    if only and not any(mid.startswith(o) for o in only): continue
    path = os.path.join(ROOT, rel)
    before = sha(path)
    raw = open(path, "rb").read()
    crlf = b"\r\n" in raw
    t = raw.decode("utf-8").replace("\r\n", "\n")
    try:
        t2 = fn(t)
    except AssertionError as e:
        print("  BAD EDIT %s (%s)" % (mid, e)); bad += 1; continue
    if t2 == t:
        print("  BAD EDIT %s (the edit changed nothing)" % mid); bad += 1; continue
    open(path, "wb").write((t2.replace("\n", "\r\n") if crlf else t2).encode("utf-8"))
    try:
        rc, out = run_bar()
    finally:
        open(path, "wb").write(raw)
        assert sha(path) == before, "restore failed for " + rel
    named = [l.strip() for l in out if l.strip().startswith("FAIL ") and not l.strip().startswith("FAIL -")]
    if rc != 0 and named:
        killed += 1
        print("  KILLED   %s  (%s)" % (mid, why))
        for l in named[:3]: print("        " + l[:200])
    elif rc != 0:
        bad += 1
        print("  CRASHED  %s: the bars failed without naming a case (not a kill)" % mid)
        for l in out[-4:]: print("        " + l)
    else:
        survived += 1
        print("  SURVIVED %s  (%s)" % (mid, why))
print("mutations: %d killed, %d survived, %d bad edit or crash" % (killed, survived, bad))
sys.exit(0 if survived == 0 and bad == 0 else 1)
