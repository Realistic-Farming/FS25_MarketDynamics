# MD-N2: targeted mutation battery for a contract storing the internal fill type name and an old title
# being repaired at load. Each mutation breaks one part of the change, runs tools/test/run-tests.mjs and
# expects a named FAIL; the file is restored byte-identical (sha256-checked) after each one. The bars must
# be green before any run.
#
# NOT RUN, and why:
#   - the Esc PDA screen's send of the internal name and the HUD, admin dialog, market screen list and
#     UsedPlus deal name reading FuturesMarket.displayName: GUI or integration code the offline runner does not
#     drive (the server replaces the name in createContract, which the bars do cover);
#   - the log wording of the repair.
# Usage: python3 tools/test/mutate_md_n2.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

S = "src/MarketSerializer.lua"
F = "src/FuturesMarket.lua"
MUTATIONS = [
    ("N1-no-server-name", F, one("    params.fillTypeName = FuturesMarket.internalName(params.fillTypeIndex) or params.fillTypeName\n", ""),
     "createContract keeps the caller's title"),
    ("N2-caller-name-wins", F, one("FuturesMarket.internalName(params.fillTypeIndex) or params.fillTypeName", "params.fillTypeName or FuturesMarket.internalName(params.fillTypeIndex)"),
     "the caller's title beats the registry's name"),
    ("N3-screen-sends-title", "src/gui/MarketScreen.lua", one("FuturesMarket.internalName(crop.idx) or crop.title", "crop.title"),
     "the Market screen sends the display title again"),
    ("N4-no-title-lookup", S, one("    local byTitle = resolveByTitle(savedName, savedIndex)\n", "    local byTitle = nil\n"),
     "an old title is never matched"),
    ("N5-no-hint-strip", S, one('if bare ~= savedText and bare ~= "" then', "if false then"),
     "the (hint) suffix is not removed"),
    ("N6-ambiguous-first", S, one("if #hits == 1 then return hits[1] end", "if #hits >= 1 then return hits[1] end"),
     "a title shared by two products takes the first"),
    ("N7-index-always", S, one("savedIndex ~= nil and not isInternalNameShape(savedName) and", "savedIndex ~= nil and"),
     "a removed mod's name gets the saved index"),
    ("N8-index-unregistered", S, one(" and nameOfIndex(savedIndex) ~= nil then\n        return savedIndex", " then\n        return savedIndex"),
     "an unregistered saved index is accepted"),
    ("N9-ledger-keeps-saved-name", S, one("fillTypeName      = ftName or c.fillTypeName or nameOfIndex(ftIndex),", "fillTypeName      = c.fillTypeName or nameOfIndex(ftIndex),"),
     "the ledger restore keeps the old title"),
    ("N10-xml-keeps-saved-name", S, one("fillTypeName      = ftName or savedName or nameOfIndex(ftIndex),", "fillTypeName      = savedName or nameOfIndex(ftIndex),"),
     "the XML restore keeps the old title"),
    ("N11-display-stored-first", F, one("    if contract.fillTypeIndex ~= nil and g_fillTypeManager ~= nil\n        and g_fillTypeManager.getFillTypeByIndex ~= nil then", "    if false then"),
     "the display text is the stored name, not the title"),
    ("N12-display-no-fallback", F, one('    if type(contract.fillTypeName) == "string" and contract.fillTypeName ~= "" then\n        return contract.fillTypeName\n    end\n    return "?"', '    return "?"'),
     "an unresolved contract shows nothing"),
    ("N13-case-sensitive", S, one("return (string.lower((tostring(text):gsub(\"^%s+\", \"\"):gsub(\"%s+$\", \"\"))))", "return (tostring(text):gsub(\"^%s+\", \"\"):gsub(\"%s+$\", \"\"))"),
     "the title match is case sensitive"),
    ("N14-no-trim", S, one(":gsub(\"^%s+\", \"\"):gsub(\"%s+$\", \"\")", ""),
     "the title match keeps edge spaces"),
    ("N15-internal-shape-lowercase", S, one('text:match("^[A-Z0-9_]+$")', 'text:match("^[A-Za-z0-9_]+$")'),
     "a one-word title counts as an internal name"),
    ("N16-name-fallback-wrong", S, one("if how ~= \"unknown\" then return index, how, nameOfIndex(index) or savedName end", "if how ~= \"unknown\" then return index, how, savedName end"),
     "a resolved contract keeps the saved spelling of its name"),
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
