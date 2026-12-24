# MD-T7: targeted mutation battery for the contract settlement notice reaching every player of the owning
# farm. Each mutation breaks one part of the change, runs the bars (tools/test/run-tests.mjs, then
# tools/test/notice-keys-check.mjs over every locale file) and expects a named FAIL; the file is restored
# byte-identical (sha256-checked) after each one. The bars must be green before any run.
#
# NOT RUN, and why:
#   - the engine's real broadcastEvent and event registration (InitEventClass): the runner has a recording
#     stand-in; the in-game check owes them;
#   - the modDesc.xml sourceFile line for the new event: the runner loads files by name, so a missing
#     line would only show in game.
# Usage: python3 tools/test/mutate_md_t7.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

E = "src/events/MDMContractNoticeEvent.lua"
F = "src/FuturesMarket.lua"
MUTATIONS = [
    ("S1-no-broadcast", E, one("        g_server:broadcastEvent(MDMContractNoticeEvent.new(data))\n", "        local _ = data\n"),
     "the server never tells the clients"),
    ("S2-broadcast-runs-locally", E, one("g_server:broadcastEvent(MDMContractNoticeEvent.new(data))", "g_server:broadcastEvent(MDMContractNoticeEvent.new(data), true)"),
     "the broadcast also runs on the server, so a host sees the notice twice"),
    ("S3-no-local-show", E, one("function MDMContractNoticeEvent.announce(data)\n    MDMContractNoticeEvent.show(data)\n", "function MDMContractNoticeEvent.announce(data)\n"),
     "single player and the listen host see nothing"),
    ("S4-any-farm", E, one("or g_localPlayer.farmId ~= data.farmId then return false end", "then return false end"),
     "every client sees every farm's notice"),
    ("S5-no-player-check", E, one("if data == nil or g_localPlayer == nil or", "if data == nil or"),
     "a client with no local player is not skipped"),
    ("S6-run-from-client", E, one("    if not connection:getIsServer() then return end\n    MDMContractNoticeEvent.show", "    MDMContractNoticeEvent.show"),
     "an event from a client connection is shown"),
    ("S7-name-not-title", E, one("FuturesMarket.displayName({ fillTypeIndex = data.fillTypeIndex, fillTypeName = data.fillTypeName })", "tostring(data.fillTypeName)"),
     "the product is the stored name, not this machine's title"),
    ("S8-sign-flipped", E, one('local key = net >= 0 and "mdm_notice_defaulted_plus" or "mdm_notice_defaulted_minus"', 'local key = net >= 0 and "mdm_notice_defaulted_minus" or "mdm_notice_defaulted_plus"'),
     "a charge reads as a payment"),
    ("S9-fulfilled-sign", E, one('local key = net >= 0 and "mdm_notice_fulfilled_plus" or "mdm_notice_fulfilled_minus"', 'local key = "mdm_notice_fulfilled_plus"'),
     "a clawback reads as a top-up"),
    ("S10-wrong-type", E, one("FSBaseMission.INGAME_NOTIFICATION_OK", "FSBaseMission.INGAME_NOTIFICATION_CRITICAL"),
     "a fulfilment is shown as critical"),
    ("S11-raw-money", E, one("local amount = MDMHUD.money(math.abs(net))", "local amount = string.format(\"%.0f\", math.abs(net))"),
     "the amount skips the game's money formatter"),
    ("S12-no-write-net", E, one("    streamWriteInt32(streamId, wholeUnits(d.net))\n", ""),
     "the net amount does not travel"),
    ("S13-no-clamp", E, one("    if n > INT32_MAX then n = INT32_MAX elseif n < -INT32_MAX then n = -INT32_MAX end\n", ""),
     "an absurd amount wraps on the wire"),
    ("S14-no-round", E, one("n = math.floor(math.abs(n) + 0.5) * (n < 0 and -1 or 1)", "n = math.floor(n)"),
     "a fractional amount is cut, not rounded"),
    ("S15-index-lost", E, one("fillTypeIndex = (index ~= 0) and index or nil,", "fillTypeIndex = index,"),
     "an unresolved contract's 0 comes back as index 0"),
    ("S21-raw-net-for-key", E, one("    local net = wholeUnits(data.net)\n", "    local net = tonumber(data.net) or 0\n"),
     "the text key follows the unrounded net, so the host and a client can differ"),
    ("S16-fulfilled-silent", F, one("        farmId = contract.farmId, kind = MDMContractNoticeEvent.KIND_FULFILLED,", "        farmId = -1, kind = MDMContractNoticeEvent.KIND_FULFILLED,"),
     "a fulfilment is announced for the wrong farm"),
    ("S17-default-wrong-net", F, one("delivered = delivered, quantity = contract.quantity, net = net,", "delivered = delivered, quantity = contract.quantity, net = 0,"),
     "a default announces a zero amount"),
    ("S18-default-silent", F, one("    MDMContractNoticeEvent.announce({\n        farmId = contract.farmId, kind = MDMContractNoticeEvent.KIND_DEFAULTED,", "    local _unused = ({\n        farmId = contract.farmId, kind = MDMContractNoticeEvent.KIND_DEFAULTED,"),
     "a default is not announced"),
    ("S19-locale-key-gone", "translations/translation_fr.xml", one('<text name="mdm_notice_defaulted_minus"', '<text name="mdm_notice_defaulted_minus_x"'),
     "a locale file loses a key (the locale check)"),
    ("S20-locale-placeholder", "translations/translation_de.xml", one('text="[EN] Contract defaulted: %s - %s L / %s L delivered, charged %s after penalty"', 'text="[EN] Contract defaulted: %s - %d L / %s L delivered, charged %s after penalty"'),
     "a locale file has a number specifier (the locale check)"),
]

def sha(path):
    with open(path, "rb") as f: return hashlib.sha256(f.read()).hexdigest()
def run_bar():
    t = os.path.join(ROOT, "tools", "test")
    out, rc = [], 0
    for cmd in (["node", os.path.join(t, "run-tests.mjs")], ["node", os.path.join(t, "notice-keys-check.mjs")]):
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
