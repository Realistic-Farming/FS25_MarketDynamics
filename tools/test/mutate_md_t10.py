# MD-T10: targeted mutation battery for "a sale fills the oldest contract first, on both paths".
# Each mutation breaks one part of the change, runs tools/test/run-tests.mjs and expects a named FAIL; the
# file is restored byte-identical (sha256-checked) after each one. The bars must be green before any run.
#
# NOT RUN, and why:
#   - the debug log lines of onCropDelivered (not behaviour).
# Usage: python3 tools/test/mutate_md_t10.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

F = "src/FuturesMarket.lua"
P = "src/md16/Md16FuturesPlan.lua"
MUTATIONS = [
    ("T1-no-sort", F, one("    table.sort(ids, function(a, b)\n        local na, nb = tonumber(a), tonumber(b)\n        if na ~= nil and nb ~= nil then return na < nb end\n        return tostring(a) < tostring(b)\n    end)\n", ""),
     "the ids are not sorted at all"),
    ("T2-text-sort", F, one("if na ~= nil and nb ~= nil then return na < nb end", "if false then return na < nb end"),
     "the ids sort as text, so 10 comes before 2"),
    ("T3-newest-first", F, one("return na < nb end", "return na > nb end"),
     "newest first"),
    ("T4-tracker-pairs", F, one("for _, id in ipairs(self:getMatchingContractIds(farmId, fillTypeIndex, now)) do", "for id, _ in pairs(self.contracts) do"),
     "the tracker walks pairs again"),
    ("T5-plan-own-text-sort", P, one("local ids = futuresMarket:getMatchingContractIds(frame.farmId, frame.fillTypeIndex, frame.now or 0)\n",
        "local ids = futuresMarket:getMatchingContractIds(frame.farmId, frame.fillTypeIndex, frame.now or 0)\n    table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)\n"),
     "the MD-16 plan sorts the ids as text again"),
    ("T6-plan-no-farm", F, one("and contract.fillTypeIndex == fillTypeIndex and timeMatch then", "and timeMatch then"),
     "the helper ignores the product"),
    ("T7-no-farm", F, one('if contract.status == "active" and contract.farmId == farmId', 'if contract.status == "active"'),
     "the helper ignores the farm"),
    ("T8-no-status", F, one('if contract.status == "active" and contract.farmId == farmId', 'if contract.farmId == farmId'),
     "the helper takes settled contracts"),
    ("T9-no-start", F, one("local timeMatch = (now or 0) >= (contract.deliveryStartTime or 0)", "local timeMatch = true"),
     "the helper ignores deliveryStartTime"),
    ("T11-plan-own-scan", P, one('    if type(futuresMarket.getMatchingContractIds) ~= "function" then return nil, "NO_FUTURES" end\n', ""),
     "a bare table without the helper crashes instead of being refused"),
    ("T12-plan-now-zero", P, one("frame.farmId, frame.fillTypeIndex, frame.now or 0)", "frame.farmId, frame.fillTypeIndex, 0)"),
     "the plan ignores the sale time"),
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
