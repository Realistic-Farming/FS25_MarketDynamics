#!/usr/bin/env python3
"""Mutation battery for MD-184 (prune settled contracts). Each mutant must be KILLED
by tools/test/lua/MD-184-prune_settled_spec_test.lua. Each anchor must apply once."""
import subprocess, sys, pathlib
ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "src/FuturesMarket.lua"
MUTANTS = [
 ("limit 19", "local MAX_SETTLED_PER_FARM = 20", "local MAX_SETTLED_PER_FARM = 19"),
 ("limit 21", "local MAX_SETTLED_PER_FARM = 20", "local MAX_SETTLED_PER_FARM = 21"),
 ("count across farms", "if c.farmId == farmId and c.status ~= \"active\" then", "if c.status ~= \"active\" then"),
 ("prune active too", "if c.farmId == farmId and c.status ~= \"active\" then", "if c.farmId == farmId then"),
 ("only fulfilled counted", "c.status ~= \"active\" then\n            settled", "c.status == \"fulfilled\" then\n            settled"),
 ("keep oldest not newest", "table.sort(settled, function(a, b) return a > b end)", "table.sort(settled, function(a, b) return a < b end)"),
 ("off by one start", "for i = MAX_SETTLED_PER_FARM + 1, #settled do", "for i = MAX_SETTLED_PER_FARM + 2, #settled do"),
 ("early exit at <", "if #settled <= MAX_SETTLED_PER_FARM then return end", "if #settled < MAX_SETTLED_PER_FARM + 5 then return end"),
 ("no remove broadcast", "if g_server ~= nil then\n            MDMContractSyncEvent.sendToClients(MDMContractSyncEvent.SYNC_REMOVE, {id = id})", "if false then\n            MDMContractSyncEvent.sendToClients(MDMContractSyncEvent.SYNC_REMOVE, {id = id})"),
 ("no delete", "self.contracts[id] = nil\n        MDMLog.info(\"FuturesMarket: pruned", "MDMLog.info(\"FuturesMarket: pruned"),
 ("no prune after fulfil", "    self:_pruneSettled(contract.farmId)\nend\n\n-- Settle a defaulted", "end\n\n-- Settle a defaulted"),
 ("no prune after default", "    self:_pruneSettled(contract.farmId)\nend\n", "end\n", 2),
 ("no prune bc fulfil", "UPIntegration.onContractFulfilled(id, contract.farmId, 0)\n        self:_pruneSettled(contract.farmId)", "UPIntegration.onContractFulfilled(id, contract.farmId, 0)"),
 ("no prune bc default", "UPIntegration.onContractDefaulted(id, contract.farmId, 0)\n        self:_pruneSettled(contract.farmId)", "UPIntegration.onContractDefaulted(id, contract.farmId, 0)"),
 ("prune at load style: also in createContract", "    self.contracts[id] = contract\n", "    self.contracts[id] = contract\n    self:_pruneSettled(params.farmId)\n"),
]
orig = SRC.read_text(encoding="utf-8")
killed = 0
try:
    for m in MUTANTS:
        name, a, b = m[0], m[1], m[2]
        want = m[3] if len(m) > 3 else 1
        n = orig.count(a)
        if n != want:
            print(f"ANCHOR ERROR {name}: {n} matches, want {want}"); sys.exit(2)
        if name == "no prune after default":
            i = orig.rfind(a); mutated = orig[:i] + b + orig[i+len(a):]
        else:
            mutated = orig.replace(a, b)
        SRC.write_text(mutated, encoding="utf-8")
        r = subprocess.run(["node", "tools/test/run-tests.mjs"], cwd=ROOT, capture_output=True, text=True)
        out = r.stdout + r.stderr
        dead = "MD-184-prune_settled_spec_test.lua" in "".join(l for l in out.splitlines() if l.startswith("✗"))
        print(("KILLED  " if dead else "SURVIVED"), name); killed += dead
finally:
    SRC.write_text(orig, encoding="utf-8")
print(f"{killed}/{len(MUTANTS)} killed"); sys.exit(0 if killed == len(MUTANTS) else 1)
