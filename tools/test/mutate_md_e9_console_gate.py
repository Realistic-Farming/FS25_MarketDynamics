# Mutation battery for the server gate on mdmEvent and mdmExpire (bar: MD-E9-console_server_gate_spec_test.lua).
# Each mutation puts one plausible wrong version in src/AdminCommands.lua, runs the whole bar and
# expects a named FAIL; the file is restored byte-identical (sha256-checked). Anchors apply exactly once.
# Usage: python3 tools/test/mutate_md_e9_console_gate.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

MS = "src/AdminCommands.lua"
G1 = '    if not isEventOwner("mdmEvent") then return end\n'
G2 = '    if not isEventOwner("mdmExpire") then return end\n'
COND = 'if g_currentMission ~= nil and g_currentMission:getIsServer() then'
MSG = '    print("[MDM] " .. name .. ": only the server (single player, host or dedicated) can change events")\n'
USAGE = '    if not eventId or eventId == "" then\n        print("[MDM] Usage: mdmEvent <eventId>")'
def gate_after_usage(t):
    t = one(G1 + USAGE, USAGE)(t)
    return one('    local ok, err = g_MarketDynamics.worldEvents:forceFireEvent', G1 + '    local ok, err = g_MarketDynamics.worldEvents:forceFireEvent')(t)
MUTATIONS = [
    ("M1-event-ungated", MS, one(G1, ""), "mdmEvent has no gate"),
    ("M2-expire-ungated", MS, one(G2, ""), "mdmExpire has no gate"),
    ("M3-inverted", MS, one(COND, 'if g_currentMission ~= nil and not g_currentMission:getIsServer() then'), "the gate is inverted"),
    ("M4-always-true", MS, one(COND, 'if true then'), "every machine passes"),
    ("M5-isClient", MS, one(COND, 'if g_currentMission ~= nil and g_currentMission.isClient then'), "clients pass instead of the server"),
    ("M6-nil-mission-passes", MS, one(COND, 'if g_currentMission == nil or g_currentMission:getIsServer() then'), "no mission counts as the server"),
    ("M7-field-not-method", MS, one(COND, 'if g_currentMission ~= nil and g_currentMission.isServer then'), "reads the unreliable field"),
    ("M8-silent-refusal", MS, one(MSG, ""), "the refusal says nothing"),
    ("M9-gate-after-usage", MS, gate_after_usage, "a client with no argument sees usage, not the refusal"),
    ("M10-refusal-still-runs", MS, one(MSG + "    return false", MSG + "    return true"), "the refusal prints but the command still runs"),
    ("M11-status-gated", MS, one('local function cmdStatus(self)\n', 'local function cmdStatus(self)\n    if g_currentMission == nil or not g_currentMission:getIsServer() then return end\n'), "a read-only command is gated too"),
    ("M12-events-list-gated", MS, one('local function cmdEvents(self)\n', 'local function cmdEvents(self)\n    if g_currentMission == nil or not g_currentMission:getIsServer() then return end\n'), "mdmEvents is gated too"),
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
