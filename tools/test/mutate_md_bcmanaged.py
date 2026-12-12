# Mutation battery for the bcManaged own-XML round trip (bar: MD-bcmanaged-own_xml_spec_test.lua).
# Each mutation breaks one part, runs the whole bar and expects a named FAIL; the file is restored
# byte-identical (sha256-checked). Anchors must apply exactly once. Baseline must be green.
# Usage: python3 tools/test/mutate_md_bcmanaged.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

SAVE = 'xmlFile:setBool  (base .. "#bcManaged",         contract.bcManaged == true)'
LOAD = 'bcManaged         = xmlFile:getBool  (base .. "#bcManaged") or false,'
MS, FM = "src/MarketSerializer.lua", "src/FuturesMarket.lua"
MUTATIONS = [
    ("M1-save-removed", MS, one("        " + SAVE + "\n", ""), "the save line is gone"),
    ("M2-save-always-false", MS, one(SAVE, 'xmlFile:setBool  (base .. "#bcManaged",         false)'), "the flag is always written false"),
    ("M3-save-inverted", MS, one("contract.bcManaged == true)", "contract.bcManaged ~= true)"), "the flag is written inverted"),
    ("M4-save-key-typo", MS, one('"#bcManaged",         contract.bcManaged == true', '"#bcManage",          contract.bcManaged == true'), "written under a different key"),
    ("M5-save-only-with-deal", MS, one(SAVE, "if contract.upDealId then " + SAVE + " end"), "written only for contracts that have a deal id"),
    ("M6-save-always-true", MS, one(SAVE, 'xmlFile:setBool  (base .. "#bcManaged",         true)'), "every contract is written managed"),
    ("M7-load-default-true", MS, one(LOAD, 'bcManaged         = xmlFile:getBool  (base .. "#bcManaged") or true,'), "an old save loads every contract as managed"),
    ("M8-load-ignored", MS, one(LOAD, "bcManaged         = false,"), "the load ignores the flag"),
    ("M9-load-key-typo", MS, one('getBool  (base .. "#bcManaged")', 'getBool  (base .. "#bcManage")'), "read from a different key"),
    ("M10-ledger-out-false", MS, one("bcManaged         = c.bcManaged == true,\n", "bcManaged         = false,\n"), "the ledger block drops the flag"),
    ("M11-ledger-in-false", MS, one("bcManaged         = c.bcManaged == true,  -- preserved", "bcManaged         = false,  -- preserved"), "the ledger restore drops the flag"),
    ("M12-fulfil-ignores-flag", FM, one("    if contract.bcManaged then\n        MDMLog.info(", "    if false then\n        MDMLog.info("), "a managed contract is paid by MDM on fulfil"),
    ("M13-default-ignores-flag", FM, one("    if contract.bcManaged then\n        MDMLog.warn(", "    if false then\n        MDMLog.warn("), "a managed contract is fined by MDM on default"),
]

def sha(p):
    with open(p, "rb") as f: return hashlib.sha256(f.read()).hexdigest()
def run_bar():
    t = os.path.join(ROOT, "tools", "test")
    r = subprocess.run(["node", os.path.join(t, "run-tests.mjs")], capture_output=True, text=True, encoding="utf-8", cwd=t)
    return r.returncode, (r.stdout + r.stderr).strip().splitlines()

only = sys.argv[1:]
rc, out = run_bar()
if rc != 0:
    print("BASELINE IS NOT GREEN"); [print("   " + l) for l in out[-8:]]; sys.exit(2)
print("baseline green")
killed = survived = bad = 0
for mid, rel, fn, why in MUTATIONS:
    if only and not any(mid.startswith(o) for o in only): continue
    path = os.path.join(ROOT, rel); before = sha(path); raw = open(path, "rb").read()
    t = raw.decode("utf-8")
    try: t2 = fn(t)
    except AssertionError as e:
        print("  BAD EDIT %s (%s)" % (mid, e)); bad += 1; continue
    open(path, "wb").write(t2.encode("utf-8"))
    try: rc, out = run_bar()
    finally:
        open(path, "wb").write(raw); assert sha(path) == before
    named = [l.strip() for l in out if l.strip().startswith("FAIL ") and not l.strip().startswith("FAIL -")]
    if rc != 0 and named:
        killed += 1; print("  KILLED   %s  (%s)\n        %s" % (mid, why, named[0][:160]))
    elif rc != 0:
        bad += 1; print("  CRASHED  %s" % mid)
    else:
        survived += 1; print("  SURVIVED %s  (%s)" % (mid, why))
print("mutations: %d killed, %d survived, %d bad edit or crash" % (killed, survived, bad))
sys.exit(0 if survived == 0 and bad == 0 else 1)
