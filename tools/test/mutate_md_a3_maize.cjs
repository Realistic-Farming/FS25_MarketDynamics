// Mutant battery for MD-A3 (maize names in the world events).
// Usage: node tools/test/mutate_md_a3_maize.cjs   (run from anywhere; restores every file)
// Each mutant is applied alone, proved to have landed (hash), run against the suite,
// and the file restored and hash-checked. KILLED = MD-A3 shows a failure or an error.
const fs = require("fs"), cp = require("child_process"), crypto = require("crypto"), path = require("path");
const repo = process.argv[2] || path.resolve(__dirname, "../..");
const h = (s) => crypto.createHash("sha1").update(s).digest("hex").slice(0, 12);

const DR = "src/events/DroughtEvent.lua", BH = "src/events/BumperHarvestEvent.lua", TD = "src/events/TradeDisruptionEvent.lua",
  FP = "src/events/FinancialPanicEvent.lua", LB = "src/events/LivestockBoomEvent.lua", EC = "src/MDMEventConfig.lua";
const mutants = [
  ["M1 drought names corn again", DR, '"canola", "maize", "sunflower"', '"canola", "corn", "sunflower"'],
  ["M2 bumper harvest names corn again", BH, '"barley", "maize", "oat"', '"barley", "corn", "oat"'],
  ["M3 trade disruption names corn again", TD, '"canola", "maize", "sunflower"', '"canola", "corn", "sunflower"'],
  ["M4 financial panic names CORN again", FP, '"CANOLA", "MAIZE",', '"CANOLA", "CORN",'],
  ["M5 financial panic drops maize", FP, '"CANOLA", "MAIZE",', '"CANOLA",'],
  ["M6 trade disruption misspells maize", TD, '"canola", "maize", "sunflower"', '"canola", "maze", "sunflower"'],
  ["M7 livestock boom loses maize", LB, '"SILAGE", "MAIZE"', '"SILAGE"'],
  ["M8 drought expiry removes the wrong id", DR, 'removeModifierById(fillType.index, EVENT_ID .. "_" .. cropName)', 'removeModifierById(fillType.index, EVENT_ID .. "_" .. cropName:upper())'],
  ["M9 custom crops are never skipped (applyExtra)", EC, 'if ft and not MDMEventConfig.hasBuiltInModifier(eventId, ft.index) then\n            g_MarketDynamics.marketEngine:addModifier', 'if ft then\n            g_MarketDynamics.marketEngine:addModifier'],
  ["M10 trade disruption custom crops are never skipped", TD, 'if fillType and not MDMEventConfig.hasBuiltInModifier(EVENT_ID, fillType.index) then', 'if fillType then'],
  ["M11 a modifier of any other event blocks a custom crop", EC, 'id:sub(1, #prefix) == prefix and id:sub(1, #cfgPrefix) ~= cfgPrefix', 'id:sub(1, #cfgPrefix) ~= cfgPrefix'],
  ["M12 the check never finds a modifier", EC, '            return true\n        end\n    end\n    return false', '            return false\n        end\n    end\n    return false'],
  ["M13 the check reads the wrong event prefix", EC, 'local prefix = eventId .. "_"', 'local prefix = eventId .. "x"'],
  ["M14 the check looks at the wrong fill type", EC, 'engine.prices[fillTypeIndex]', 'engine.prices[3]'],
  ["M15 the check always finds one", EC, 'if not entry then return false end', 'if not entry then return true end\n    if true then return true end'],
  ["M16 drought names dryCorn again", DR, '"maize", "sunflower"', '"maize", "dryCorn", "sunflower"'],
  ["M17 bumper harvest names dryCorn again", BH, '"maize", "oat"', '"maize", "dryCorn", "oat"'],
  ["M18 trade disruption names dryCorn again", TD, '"maize", "sunflower"', '"maize", "dryCorn", "sunflower"'],
  ["M19 financial panic names DRYCORN again", FP, '"CANOLA", "MAIZE",', '"CANOLA", "MAIZE", "DRYCORN",'],
  ["M20 livestock boom names DRYCORN again", LB, '"SILAGE", "MAIZE"', '"SILAGE", "MAIZE", "DRYCORN"'],
  ["M21 drought names maize twice (not deduped)", DR, '"maize", "sunflower"', '"maize", "maize", "sunflower"'],
  ["M22 livestock boom maps dryCorn to MAIZE without dedup", LB, '"SILAGE", "MAIZE"', '"SILAGE", "MAIZE", "MAIZE"'],
  ["M23 restore keeps the old names", TD, 'local cropName = SAVED_NAMES[savedName] or savedName', 'local cropName = savedName'],
  ["M24 restore does not map corn", TD, '{ corn = "maize", dryCorn = "maize" }', '{ dryCorn = "maize" }'],
  ["M25 restore does not map dryCorn", TD, '{ corn = "maize", dryCorn = "maize" }', '{ corn = "maize" }'],
  ["M26 restore is not deduped", TD, 'if fillType and not restored[fillType.index] then', 'if fillType then'],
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
    const line = (out.match(/^.*MD-A3-maize.*$/m) || ["(no MD-A3 line)"])[0].trim();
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
