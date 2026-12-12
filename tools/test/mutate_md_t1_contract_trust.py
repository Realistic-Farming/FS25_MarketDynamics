# MD-T1 / MD-T2: mutation battery for the server-side trust of contract requests.
# Each mutation breaks one clause of authorize() or cleanCreateParams() (or one of the two transports),
# runs the bars (tools/test/run-tests.mjs), and expects a FAIL; the file is restored byte-identical
# (sha256-checked) after each one. The baseline must be green first.
# Usage: python3 -u tools/test/mutate_md_t1_contract_trust.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
EV = "src/events/MDMContractRequestEvent.lua"
BR = "src/MDMNetworkSyncBridge.lua"

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

MUTATIONS = [
    ("T1-farm-clause-removed", EV, one("if farm == nil or params.farmId ~= farm.farmId then", "if farm == nil then"),
     "any member may create for any farm"),
    ("T2-manager-skips-farm-check", EV, one("        if isAdmin then return true end\n        if farm == nil or params.farmId", "        if isAdmin or (farm ~= nil and farm:isUserFarmManager(userId)) then return true end\n        if farm == nil or params.farmId"),
     "a farm manager creates for any farm (the old rule)"),
    ("T3-client-price-kept", EV, one("lockedPrice      = price,", "lockedPrice      = params.lockedPrice,"),
     "the client's locked price is stored"),
    ("T4-client-name-kept", EV, one("fillTypeName     = ftName,", "fillTypeName     = params.fillTypeName,"),
     "the display title is stored as the name"),
    ("T5-no-quantity-max", EV, one(" or qty > MDMContractRequestEvent.MAX_QUANTITY_L", ""),
     "an absurd quantity is accepted"),
    ("T6-zero-quantity-ok", EV, one("or qty <= 0 or", "or qty < 0 or"),
     "quantity 0 is accepted"),
    ("T7-nan-quantity-ok", EV, one("return type(v) == \"number\" and v == v and v ~= math.huge and v ~= -math.huge", "return type(v) == \"number\""),
     "NaN and infinity pass the number check"),
    ("T8-past-deadline-ok", EV, one("or due <= now or due > maxDue", "or due > maxDue"),
     "a deadline in the past is accepted"),
    ("T9-no-day-max", EV, one("or due <= now or due > maxDue", "or due <= now"),
     "a deadline beyond 3650 days is accepted"),
    ("T10-no-wire-limit", EV, one("\n        or due / 1000 > MDMContractRequestEvent.MAX_WIRE_SECONDS then", "\n        then"),
     "a deadline past the Int32 seconds limit is accepted"),
    ("T11-forfeit-any-manager", EV, one("if contract ~= nil and farm ~= nil and contract.farmId == farm.farmId then return true end", "if farm ~= nil and farm:isUserFarmManager(userId) then return true end"),
     "any farm manager forfeits any contract (the old rule)"),
    ("T12-admin-action-open", EV, one("    if isAdmin then return true end\n    return false, \"admin action \"", "    do return true end\n    return false, \"admin action \""),
     "admin actions open to everyone"),
    ("T13-no-realdays-scale", EV, one("if isFiniteNumber(ts) and ts > 1 then scale = ts end", "scale = 1"),
     "real-day contracts are cut at 3650 days of server time, not scaled"),
    ("T14-bridge-skips-check", BR, one("local allowed, why = MDMContractRequestEvent.authorize(userId, action, params)", "local allowed, why = true, nil"),
     "the NetworkSync handler does not check the user"),
    ("T15-event-skips-check", EV, one("local allowed, why = MDMContractRequestEvent.authorize(userId, self.action, self.params)", "local allowed, why = true, nil"),
     "the own event does not check the user"),
    ("T15b-no-user-is-host", EV, one("        if userId == nil then\n            -- A connection", "        if false then\n            -- A connection"),
     "a connection that resolves to no user is treated as the host"),
    ("T16-host-unclean", EV, one("fm:createContract(clean)", "fm:createContract(params)"),
     "execute passes the raw params (host, single player and both transports)"),
    ("T17-unknown-product-ok", EV, one('if type(ftName) ~= "string" or ftName == "" then return nil, "unknown fillTypeIndex " .. tostring(ft) end', ""),
     "an unknown product index is accepted"),
    ("T18-unknown-farm-ok", EV, one("and g_farmManager:getFarmById(farmId) == nil then", "and false then"),
     "an unknown farm id is accepted (admin)"),
    ("T19-fractional-farm-ok", EV, one("or farmId <= 0 or farmId ~= math.floor(farmId) then", "or farmId <= 0 then"),
     "a fractional farm id is accepted"),
    ("T20-zero-farm-ok", EV, one("or farmId <= 0 or farmId ~= math.floor(farmId) then", "or farmId ~= math.floor(farmId) then"),
     "farm id 0 is accepted"),
    ("T21-fractional-product-ok", EV, one("if not isFiniteNumber(ft) or ft ~= math.floor(ft) then return nil", "if not isFiniteNumber(ft) then return nil"),
     "a fractional product index is accepted"),
    ("T22-zero-price-ok", EV, one("if not isFiniteNumber(price) or price <= 0 then", "if not isFiniteNumber(price) then"),
     "a zero quote is accepted"),
    ("T23-no-engine-ok", EV, one('if engine == nil then return nil, "no market engine" end', ""),
     "no market engine is not refused (raises instead)"),
    ("T24-client-time-scale", EV, one("createdScale = g_currentMission.timeScale", "createdScale = params.createdTimeScale"),
     "the client's created time scale is stored"),
    ("T25-no-slack", EV, one("(MDMContractRequestEvent.MAX_DELIVERY_DAYS * scale + 1)", "(MDMContractRequestEvent.MAX_DELIVERY_DAYS * scale)"),
     "no slack for a client clock ahead of the server's"),
    ("T26-admin-field-dropped", EV, one("    return user.isMasterUser == true or user.isAdmin == true\nend", "    return user.isMasterUser == true\nend"),
     "the isAdmin field no longer counts"),
    ("T27-title-not-used", "src/FuturesMarket.lua", one("        return MDMUtil.fillTypeTitle(contract.fillTypeIndex, contract.fillTypeName)", "        return contract.fillTypeName"),
     "the settlement messages print the stored internal name"),
    ("T28-title-ignores-index", "src/Logger.lua", one("    if ft ~= nil and type(ft.title) == \"string\" and ft.title ~= \"\" then\n        return ft.title", "    if false then\n        return ft.title"),
     "the title helper always returns the stored name"),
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
