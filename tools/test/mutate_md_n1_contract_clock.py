# MD-N1: mutation battery for contracts and the update guard on the monotonic clock.
# Each mutation puts one clause back on the legacy day count or breaks the save marker, runs the bars
# (tools/test/run-tests.mjs) and expects a FAIL; the file is restored byte-identical (sha256-checked).
# NOT RUN, and why: the GUI readers (MarketScreen, MdRfPdaGuest, MDMHUD, the admin dialog) and
# BCIntegration.getDeliveryMs; the offline runner does not drive them.
# Usage: python3 -u tools/test/mutate_md_n1_contract_clock.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FM = "src/FuturesMarket.lua"
SE = "src/MarketSerializer.lua"
MD = "src/MarketDynamics.lua"
EV = "src/events/MDMContractRequestEvent.lua"

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

MUTATIONS = [
    ("N1-create-legacy", FM, one("    local now = MDMUtil.getMonotonicTime()\n    local contract = {", "    local now = MDMUtil.getGameTime()\n    local contract = {"),
     "deliveryStartTime is made on the legacy day count"),
    ("N2-expiry-legacy", FM, one("function FuturesMarket:checkExpiry()\n    local now = MDMUtil.getMonotonicTime()", "function FuturesMarket:checkExpiry()\n    local now = MDMUtil.getGameTime()"),
     "the deadline check reads the legacy day count"),
    ("N3-delivery-legacy", FM, one("function FuturesMarket:onCropDelivered(farmId, fillTypeIndex, liters, pricePerLiter)\n    local now = MDMUtil.getMonotonicTime()", "function FuturesMarket:onCropDelivered(farmId, fillTypeIndex, liters, pricePerLiter)\n    local now = MDMUtil.getGameTime()"),
     "the delivery match reads the legacy day count"),
    ("N4-md16-legacy", "src/md16/Md16SalePhase.lua", one("if MDMUtil ~= nil and type(MDMUtil.getMonotonicTime) == \"function\" then now = MDMUtil.getMonotonicTime() or 0 end", "if MDMUtil ~= nil and type(MDMUtil.getGameTime) == \"function\" then now = MDMUtil.getGameTime() or 0 end"),
     "the MD-16 sale frame reads the legacy day count"),
    ("N5-event-deadline-legacy", EV, one("local now = MDMUtil.getMonotonicTime()", "local now = MDMUtil.getGameTime()"),
     "the server's deadline check reads the legacy day count"),
    ("N6-guard-legacy", MD, one("if MDMUtil.getMonotonicTime() < self.lastSavedContractTime then", "if MDMUtil.getGameTime() < self.lastSavedContractTime then"),
     "the update guard compares the legacy day count"),
    ("N7-guard-kept", MD, one("        self.lastSavedContractTime = nil\n", ""),
     "the guard is never cleared"),
    ("N8-guard-dropped", MD, one("        if MDMUtil.getMonotonicTime() < self.lastSavedContractTime then\n            return\n        end", "        if false then\n            return\n        end"),
     "the guard never waits"),
    ("N9-no-marker-save", SE, one('    xmlFile:setString("marketDynamics#contractClock", CONTRACT_CLOCK_MARK)\n', ""),
     "the own XML save writes no marker, so every load converts again"),
    ("N10-no-marker-table", SE, one("        contractClock = CONTRACT_CLOCK_MARK,\n", ""),
     "the ledger table carries no marker"),
    ("N11-never-convert", SE, one("    if markIsMono then return nil end\n", "    do return nil end\n"),
     "an old save is never converted"),
    ("N12-always-convert", SE, one("    if markIsMono then return nil end\n", ""),
     "a marked save is converted again"),
    ("N13-offset-sign", SE, one("    local v = t - offset\n", "    local v = t + offset\n"),
     "the conversion shifts the wrong way"),
    ("N14-no-floor-deadline", SE, one("    if isDeadline then return math.max(1, v) end\n", ""),
     "a deadline that shifts below zero is kept"),
    ("N15-start-not-converted", SE, one("deliveryStartTime = toContractClock(deliveryStartTime, clockOffset, false),", "deliveryStartTime = deliveryStartTime,"),
     "the own XML start time is not converted"),
    ("N16-table-start-not-converted", SE, one("deliveryStartTime = toContractClock(tonumber(c.deliveryStartTime) or 0, clockOffset, false),", "deliveryStartTime = c.deliveryStartTime or 0,"),
     "the ledger start time is not converted"),
    ("N17-table-deadline-not-converted", SE, one("deliveryTime      = toContractClock(deliveryTime, clockOffset, true),\n                    deliveryStartTime = toContractClock(tonumber", "deliveryTime      = deliveryTime,\n                    deliveryStartTime = toContractClock(tonumber"),
     "the ledger deadline is not converted"),
    ("N18-no-guard-time-saved", SE, one('    xmlFile:setString("marketDynamics#contractClockTime", tostring(MDMUtil.getMonotonicTime()))\n', ""),
     "the own XML save writes no guard time"),
    ("N20-load-time-offset", SE, one("    if type(savedLegacy) == \"number\" and type(savedMono) == \"number\" then return savedLegacy - savedMono end\n", ""),
     "the conversion uses the offset at load, not the one the save was written under"),
    ("N19-no-guard-derived", SE, one("            coordinator.lastSavedContractTime = toContractClock(coordinator.lastSavedGameTime, clockOffset, true)\n", ""),
     "an old save gets no guard"),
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
