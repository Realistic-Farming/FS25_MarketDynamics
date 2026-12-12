#!/usr/bin/env python3
"""Mutation battery for UI audit B2 (admin dialog locked price shown twice).
Each mutant edits src/gui/MDMContractAdminDialog.lua once (anchor must match exactly once),
runs the suite, and must be KILLED (the suite fails). Run from the repo root."""
import subprocess, sys, pathlib
SRC = pathlib.Path("src/gui/MDMContractAdminDialog.lua")
orig = SRC.read_text()
A = 'self.admPriceValue:setText(MDMHUD.money((c.lockedPrice or 0) * 1000) .. " " .. per)'
M = [
 ("label back in the value", A, 'self.admPriceValue:setText(string.format(g_i18n:getText("mdm_locked_price_fmt"), MDMHUD.money((c.lockedPrice or 0) * 1000)))'),
 ("unit dropped", A, 'self.admPriceValue:setText(MDMHUD.money((c.lockedPrice or 0) * 1000))'),
 ("space dropped", A, 'self.admPriceValue:setText(MDMHUD.money((c.lockedPrice or 0) * 1000) .. per)'),
 ("per litre not per 1000 L", A, 'self.admPriceValue:setText(MDMHUD.money((c.lockedPrice or 0)) .. " " .. per)'),
 ("per 100 L", A, 'self.admPriceValue:setText(MDMHUD.money((c.lockedPrice or 0) * 100) .. " " .. per)'),
 ("no nil guard", '(c.lockedPrice or 0) * 1000) .. " " .. per', 'c.lockedPrice * 1000) .. " " .. per'),
 ("fixed dollar", A, 'self.admPriceValue:setText("$" .. ((c.lockedPrice or 0) * 1000) .. " " .. per)'),
 ("wrong unit key", 'getModText("mdm_screen_per_1000l")', 'getModText("mdm_screen_per_head")'),
 ("fallback unit empty", 'per = "/ 1,000L" end', 'per = "" end'),
 ("fallback unit wrong", 'per = "/ 1,000L" end', 'per = "/ head" end'),
 ("label prefix in value", A, 'self.admPriceValue:setText("Locked price: " .. MDMHUD.money((c.lockedPrice or 0) * 1000) .. " " .. per)'),
 ("value cell skipped", 'if self.admPriceValue    then', 'if false then'),
]
bad = 0
try:
    for name, old, new in M:
        if orig.count(old) != 1:
            print("ANCHOR FAIL", name, orig.count(old)); bad += 1; continue
        SRC.write_text(orig.replace(old, new))
        r = subprocess.run(["node", "tools/test/run-tests.mjs"], capture_output=True, text=True)
        killed = r.returncode != 0
        print(("KILLED  " if killed else "SURVIVED"), name)
        bad += 0 if killed else 1
finally:
    SRC.write_text(orig)
print("killed %d of %d" % (len(M) - bad, len(M)))
sys.exit(1 if bad else 0)
