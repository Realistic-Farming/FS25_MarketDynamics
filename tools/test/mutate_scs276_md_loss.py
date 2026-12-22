# SCS #276 decision 6: a mutation battery for reading the yield loss against 0.21. Each mutation
# breaks one part of the change, runs the whole suite, and expects a named FAIL; the file is
# restored byte-identical (sha256-checked) after each one.
# Usage: python3 tools/test/mutate_scs276_md_loss.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

R = "src/RWEIntegration.lua"
MUTATIONS = [
    ("L1-old-line-on-loss", R, one("local CS_CRITICAL_LOSS       = 0.70 * 0.30", "local CS_CRITICAL_LOSS       = 0.70"), "0.70 read as a loss"),
    ("L2-cap-not-factory", R, one("local CS_CRITICAL_LOSS       = 0.70 * 0.30", "local CS_CRITICAL_LOSS       = 0.70 * 0.75"), "derived at the top cap"),
    ("L3-line-lower", R, one("local CS_CRITICAL_LOSS       = 0.70 * 0.30", "local CS_CRITICAL_LOSS       = 0.20"), "a lower line"),
    ("L4-no-tolerance", R, one("local CS_LOSS_TOLERANCE      = 1e-9 ", "local CS_LOSS_TOLERANCE      = 0 "), "stress 0.70 at the factory cap stops counting"),
    ("L5-keep-as-loss", R, one("1 - keep >= CS_CRITICAL_LOSS", "keep >= CS_CRITICAL_LOSS"), "the keep factor read as the loss"),
    ("L6-strictly-above", R, one("1 - keep >= CS_CRITICAL_LOSS - CS_LOSS_TOLERANCE", "1 - keep > CS_CRITICAL_LOSS + CS_LOSS_TOLERANCE"), "the line is no longer inclusive"),
    ("L7-stress-only", R, one('type(cs.getYieldKeepFactor) ~= "function"', "true"), "fieldStress read again"),
    ("L8-nil-falls-back", R, one("    return keep ~= nil and 1 - keep", "    if keep == nil then return (tonumber(fieldStress[fieldId]) or 0) >= CS_CRITICAL_THRESHOLD end\n    return 1 - keep"), "a switched-off mod's stored stress counts"),
    ("L9-no-old-fallback", R, one("        return (tonumber(fieldStress[fieldId]) or 0) >= CS_CRITICAL_THRESHOLD\n", "        return false\n"), "a build with no getter never counts"),
    ("L10-getter-wrong-field", R, one("cs:getYieldKeepFactor(fieldId)", "cs:getYieldKeepFactor(1)"), "every field reads field 1"),
    ("L11-old-line-moved", R, one("local CS_CRITICAL_THRESHOLD  = 0.70", "local CS_CRITICAL_THRESHOLD  = 0.75"), "the fallback line moved"),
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
