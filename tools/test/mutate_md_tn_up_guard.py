# Mutation battery for the engine-correct server guard on UsedPlus calls and settlement (bar: MD-Tn-up_server_guard_spec_test.lua).
# Each mutation puts one plausible wrong version in src/UPIntegration.lua and src/FuturesMarket.lua, runs the whole bar and
# expects a named FAIL; the file is restored byte-identical (sha256-checked). Anchors apply exactly once.
# Usage: python3 tools/test/mutate_md_tn_up_guard.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

UP, FM = "src/UPIntegration.lua", "src/FuturesMarket.lua"
G = "    if g_server == nil then return end  -- g_currentMission.isServer and .isClient are never set by the engine\n"
GN = "    if g_server == nil then return nil end  -- g_currentMission.isServer and .isClient are never set by the engine\n"
OLD = "    if g_currentMission and g_currentMission.isClient and not g_currentMission.isServer then return end\n"
def nth(guard, n, new):
    def f(t):
        parts = t.split(guard)
        assert len(parts) > n, (guard[:40], len(parts))
        return guard.join(parts[:n]) + new + guard.join(parts[n:]) if False else (guard.join(parts[:n]) + new + guard.join(parts[n:]))
    return f
def drop(guard, n): return nth(guard, n, "")
def swap(guard, n, new):
    # replace the n-th (1-based) occurrence of guard by new
    def f(t):
        i = -1
        for _ in range(n):
            i = t.index(guard, i + 1)
        return t[:i] + new + t[i + len(guard):]
    return f
MUTATIONS = []
for k in range(1, 7):   # six void guards in UPIntegration
    MUTATIONS.append(("M%d-up-guard-%d-removed" % (k, k), UP, swap(G, k, ""), "UPIntegration void guard %d removed" % k))
MUTATIONS.append(("M7-up-credit-guard-removed", UP, swap(GN, 1, ""), "getCreditScore guard removed"))
MUTATIONS.append(("M8-fm-fulfil-guard-removed", FM, swap(G, 1, ""), "a client can fulfil"))
MUTATIONS.append(("M9-fm-default-guard-removed", FM, swap(G, 2, ""), "a client can default"))
MUTATIONS.append(("M10-up-old-field-guard", UP, swap(G, 3, OLD), "the field-based guard is back (never fires)"))
MUTATIONS.append(("M11-fm-old-field-guard", FM, swap(G, 1, OLD), "the field-based guard is back in settlement"))
MUTATIONS.append(("M12-inverted", UP, swap(G, 2, "    if g_server ~= nil then return end\n"), "guard inverted: the server is stopped"))
MUTATIONS.append(("M13-credit-inverted", UP, swap(GN, 1, "    if g_server ~= nil then return nil end\n"), "credit guard inverted"))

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
