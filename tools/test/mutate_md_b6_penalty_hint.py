#!/usr/bin/env python3
"""Mutation battery for UI audit B6 (penalty hint always 15%). Each mutant edits one src file once
(anchor must match exactly once), runs the suite, and must be KILLED. Run from the repo root."""
import subprocess, sys, pathlib
D = pathlib.Path("src/gui/MDMContractDialog.lua")
G = pathlib.Path("src/gui/MdRfPdaGuest.lua")
RD = 'local rate = (s and tonumber(s.futuresPenalty)) or 0.15'
RG = 'local rate = tonumber(mdm.settings and mdm.settings.futuresPenalty) or 0.15'
FD = 'string.format("%s: %d%%", label, math.floor(rate * 100 + 0.5))'
FG = 'string.format("%s: %d%%", tr("mdm_default_penalty", "Default Penalty"), math.floor(rate * 100 + 0.5))'
M = [
 ("dialog: fixed 15", D, RD, 'local rate = 0.15'),
 ("dialog: fallback 8%", D, 'or 0.15', 'or 0.08'),
 ("dialog: no fallback", D, RD, 'local rate = s.futuresPenalty'),
 ("dialog: floor not round", D, 'rate * 100 + 0.5', 'rate * 100'),
 ("dialog: ceil", D, 'math.floor(rate * 100 + 0.5)', 'math.ceil(rate * 100)'),
 ("dialog: fraction not percent", D, 'math.floor(rate * 100 + 0.5)', 'rate'),
 ("dialog: reads the wrong setting", D, 's.futuresPenalty', 's.eventFrequency'),
 ("dialog: label dropped", D, '"%s: %d%%", label,', '"%s%d%%", "",'),
 ("dialog: old fixed text back", D, FD, 'g_i18n:getText("mdm_default_penalty_hint")'),
 ("dialog: hint cleared", D, 'self.sumPenalty:setText(string.format("%s: %d%%", label', 'self.sumPenalty:setText(string.format("%s%d%%", ""'),
 ("guest: fixed 15", G, RG, 'local rate = 0.15'),
 ("guest: fallback 8%", G, 'or 0.15\n            hint', 'or 0.08\n            hint'),
 ("guest: floor not round", G, 'rate * 100 + 0.5', 'rate * 100'),
 ("guest: reads the wrong setting", G, 'mdm.settings.futuresPenalty', 'mdm.settings.eventFrequency'),
 ("guest: old fixed text back", G, FG, 'tr("mdm_default_penalty_hint", "Default penalty: 15% on unfulfilled qty")'),
 ("guest: fraction not percent", G, 'math.floor(rate * 100 + 0.5))\n', 'rate)\n'),
]
orig = {D: D.read_text(), G: G.read_text()}
bad = 0
try:
    for name, f, old, new in M:
        if orig[f].count(old) != 1:
            print("ANCHOR FAIL", name, orig[f].count(old)); bad += 1; continue
        f.write_text(orig[f].replace(old, new))
        r = subprocess.run(["node", "tools/test/run-tests.mjs"], capture_output=True, text=True)
        killed = r.returncode != 0
        print(("KILLED  " if killed else "SURVIVED"), name)
        bad += 0 if killed else 1
        f.write_text(orig[f])
finally:
    for f, t in orig.items(): f.write_text(t)
print("killed %d of %d" % (len(M) - bad, len(M)))
sys.exit(1 if bad else 0)
