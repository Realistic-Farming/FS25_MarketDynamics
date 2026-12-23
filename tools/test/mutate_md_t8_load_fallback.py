# Mutation battery for the own-folder-only load and save (bar: MD-T8-load_fallback_spec_test.lua).
# Each mutation puts one plausible wrong version in src/MarketSerializer.lua, runs the whole bar and
# expects a named FAIL; the file is restored byte-identical (sha256-checked). Anchors apply exactly once.
# Usage: python3 tools/test/mutate_md_t8_load_fallback.py [id-prefix ...]
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def one(old, new):
    def f(t):
        assert t.count(old) == 1, (old[:60], t.count(old))
        return t.replace(old, new, 1)
    return f

LOAD_END = "    -- No fallback folder: a career with no file of its own starts fresh (another career's\n    -- file in the slot or in tempsavegame is not its state).\n"
SAVE_NIL = '        MDMLog.info("MarketSerializer: savegame directory not set — cannot save")\n        return\n'
OWN = 'local path = SAVE_PATH_TEMPLATE:format(savegameDir .. "/")\n        if fileExists(path) then\n            xmlFile = XMLFile.load("MDMLoad", path)'
SLOT_LOAD = ('    if not xmlFile then\n        local p = ("%ssavegame%d/FS25_MarketDynamics.xml"):format(getUserProfileAppPath(), g_currentMission.missionInfo.savegameIndex)\n'
             '        if fileExists(p) then xmlFile = XMLFile.load("MDMLoad", p) end\n    end\n')
TMP_LOAD = ('    if not xmlFile then\n        local p = ("%stempsavegame/FS25_MarketDynamics.xml"):format(getUserProfileAppPath())\n'
            '        if fileExists(p) then xmlFile = XMLFile.load("MDMLoad", p) end\n    end\n')
MS = "src/MarketSerializer.lua"
MUTATIONS = [
    ("M1-load-slot-fallback", MS, one(LOAD_END, LOAD_END + SLOT_LOAD), "the slot folder is read when the own file is missing"),
    ("M2-load-temp-fallback", MS, one(LOAD_END, LOAD_END + TMP_LOAD), "tempsavegame is read when the own file is missing"),
    ("M3-load-temp-when-nil", MS, one(LOAD_END, LOAD_END + TMP_LOAD.replace("if not xmlFile then", "if not xmlFile and not g_currentMission.missionInfo.savegameDirectory then")), "tempsavegame is read for an unsaved career"),
    ("M4-load-temp-wins", MS, one(LOAD_END, LOAD_END + TMP_LOAD.replace("if not xmlFile then", "do")), "tempsavegame replaces the own file"),
    ("M5-load-own-ignored", MS, one(OWN, OWN.replace("if fileExists(path) then", "if false then")), "the own file is never read"),
    ("M6-load-own-path-wrong", MS, one(OWN, OWN.replace('savegameDir .. "/"', 'savegameDir')), "the own path loses its slash"),
    ("M7-save-slot-fallback", MS, one(SAVE_NIL, '        savegameDir = ("%ssavegame%d"):format(getUserProfileAppPath(), g_currentMission.missionInfo.savegameIndex)\n'), "save writes into the slot folder for an unsaved career"),
    ("M8-save-temp-fallback", MS, one(SAVE_NIL, '        savegameDir = ("%stempsavegame"):format(getUserProfileAppPath())\n'), "save writes into the shared folder for an unsaved career"),
    ("M9-save-never", MS, one('    local savegameDir = g_currentMission.missionInfo.savegameDirectory\n    if not savegameDir then\n' + SAVE_NIL, '    local savegameDir = nil\n    if not savegameDir then\n' + SAVE_NIL), "save never writes"),
    ("M10-save-wrong-name", MS, one('local SAVE_PATH_TEMPLATE = "%sFS25_MarketDynamics.xml"', 'local SAVE_PATH_TEMPLATE = "%sFS25_MarketDynamicsX.xml"'), "the file name differs"),
    ("M11-load-both-in-order", MS, one(LOAD_END, LOAD_END + SLOT_LOAD + TMP_LOAD), "the old two-folder search is back"),
    ("M12-save-double-slash", MS, one('local path    = SAVE_PATH_TEMPLATE:format(savegameDir .. "/")', 'local path    = SAVE_PATH_TEMPLATE:format(savegameDir .. "//")'), "the save path gets a double slash"),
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
