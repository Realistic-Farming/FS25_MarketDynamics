// Mutant battery for MD-E8 (Rare event frequency).
// Usage: node tools/test/mutate_md_e8_rare_frequency.cjs   (run from anywhere; restores every file)
// Each mutant is applied alone, proved to have landed (hash), run against the suite,
// and the file restored and hash-checked. KILLED = MD-E8 shows a failure or an error.
const fs = require("fs"), cp = require("child_process"), crypto = require("crypto"), path = require("path");
const repo = process.argv[2] || path.resolve(__dirname, "../..");
const h = (s) => crypto.createHash("sha1").update(s).digest("hex").slice(0, 12);

const UI = "src/gui/SettingsUI.lua", MS = "src/MarketSerializer.lua", DL = "src/gui/MDMEventSettingsDialog.lua", PDA = "src/gui/MdRfPdaGuest.lua";
const MAP = "if math.abs(eventFrequency - 0.15) < 0.01 or math.abs(eventFrequency - 0.4) < 0.01 then";
const mutants = [
  ["M1 F5 Rare is 0.15 again", UI, 'values = { 0.5, 1.0, 2.0 },', 'values = { 0.15, 1.0, 2.0 },'],
  ["M2 F5 Rare is 0.4 again", UI, 'values = { 0.5, 1.0, 2.0 },', 'values = { 0.4, 1.0, 2.0 },'],
  ["M3 F5 Frequent changed to 3.0", UI, 'values = { 0.5, 1.0, 2.0 },', 'values = { 0.5, 1.0, 3.0 },'],
  ["M4 the option match is exact again", UI, 'if math.abs(v - value) <= OPTION_TOLERANCE then return i end', 'if v == value then return i end'],
  ["M5 the tolerance is zero", UI, 'local OPTION_TOLERANCE = 0.005', 'local OPTION_TOLERANCE = 0'],
  ["M6 the tolerance is too wide", UI, 'local OPTION_TOLERANCE = 0.005', 'local OPTION_TOLERANCE = 0.6'],
  ["M7 a missing match returns the last option", UI, 'return 1\nend\n\n-- ── Setting definitions', 'return #opt.values\nend\n\n-- ── Setting definitions'],
  ["M8 the load map is gone", MS, MAP, 'if false then'],
  ["M9 the load map drops the 0.4 saves", MS, MAP, 'if math.abs(eventFrequency - 0.15) < 0.01 then'],
  ["M10 the load map drops the 0.15 saves", MS, MAP, 'if math.abs(eventFrequency - 0.4) < 0.01 then'],
  ["M11 the load map target is 0.4", MS, 'eventFrequency = 0.5\n            end', 'eventFrequency = 0.4\n            end'],
  ["M12 the load map target is 1.0", MS, 'eventFrequency = 0.5\n            end', 'eventFrequency = 1.0\n            end'],
  ["M13 the load map matches exact values only", MS, MAP, 'if eventFrequency == 0.15 or eventFrequency == 0.4 then'],
  ["M14 the load map takes every value below 0.5", MS, MAP, 'if eventFrequency < 0.5 then'],
  ["M15 the load map tolerance is too wide", MS, MAP, 'if math.abs(eventFrequency - 0.15) < 0.01 or math.abs(eventFrequency - 0.4) < 0.1 then'],
  ["M16 the load map is applied before the positive check", MS, 'if eventFrequency and eventFrequency > 0 then', 'if eventFrequency and eventFrequency > -1 then'],
  ["M17 the previous arrow uses the first option for a no-match value", UI, 'local curIdx = findOptionIndex(opt, curVal)\n                local nxtIdx', 'local curIdx = 1\n                local nxtIdx'],
  ["M18 the label ignores the tolerance", UI, 'local curIdx = findOptionIndex(opt, curVal)\n    local rawLabel', 'local curIdx = 1\n    for i, v in ipairs(opt.values) do if v == curVal then curIdx = i; break end end\n    local rawLabel'],
  ["M19 the event dialog Rare is 0.4 again", DL, 'local FREQ_RARE      = 0.5', 'local FREQ_RARE      = 0.4'],
  ["M20 the Esc card Rare is 0.4 again", PDA, 'math.abs(freq - 0.5) < 0.05', 'math.abs(freq - 0.4) < 0.05'],
];

let killed = 0, ran = 0;
const originals = {};
try {
  for (const [name, rel, rawFrom, rawTo] of mutants) {
    const file = path.join(repo, rel);
    const orig = originals[rel] || (originals[rel] = fs.readFileSync(file, "utf8"));
    const nl = orig.includes("\r\n") ? (x) => x.replace(/\r?\n/g, "\r\n") : (x) => x;
    const from = nl(rawFrom), to = nl(rawTo);
    const n = orig.split(from).length - 1;
    if (n !== 1) { console.log(`${name}: anchor found ${n} times, NOT RUN`); continue; }
    fs.writeFileSync(file, orig.replace(from, () => to));
    if (h(fs.readFileSync(file, "utf8")) === h(orig)) { console.log(`${name}: did not land, NOT RUN`); continue; }
    ran++;
    let out = "";
    try {
      out = cp.execSync("node run-tests.mjs", { cwd: path.join(repo, "tools/test"), encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: 300000 });
    } catch (e) { out = (e.stdout || "") + (e.stderr || ""); }
    fs.writeFileSync(file, orig);
    if (h(fs.readFileSync(file, "utf8")) !== h(orig)) throw new Error(`restore failed for ${rel}`);
    const line = (out.match(/^.*MD-E8.*$/m) || ["(no MD-E8 line)"])[0].trim();
    const survived = /\(\d+ passed, 0 failed\)$/.test(line) && !/error/i.test(line);
    const noLine = /\(no MD-/.test(line);
    if (!survived && !noLine) killed++;
    const rows = (out.match(/FAIL [A-M]\d*b?/g) || []).slice(0, 4).join(", ");
    console.log(`${name}: ${noLine ? "NO TEST LINE (not counted)" : survived ? "SURVIVED" : "KILLED"} :: ${line}${rows ? " :: " + rows : ""}`);
  }
} finally {
  for (const [rel, text] of Object.entries(originals)) fs.writeFileSync(path.join(repo, rel), text);
  const ok = Object.entries(originals).every(([rel, text]) => h(fs.readFileSync(path.join(repo, rel), "utf8")) === h(text));
  console.log(`restored ${ok ? "OK" : "MISMATCH"}; killed ${killed} of ${ran} run, ${mutants.length} defined`);
}
