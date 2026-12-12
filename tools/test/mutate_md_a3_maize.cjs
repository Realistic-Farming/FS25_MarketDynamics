// Mutant battery for MD-A3 (maize names in the world events).
// Usage: node tools/test/mutate_md_a1_events_calendar.cjs   (run from anywhere; restores every file)
// Each mutant is applied alone, proved to have landed (hash), run against the suite,
// and the file restored and hash-checked. KILLED = MD-A3 shows a failure or an error.
const fs = require("fs"), cp = require("child_process"), crypto = require("crypto"), path = require("path");
const repo = process.argv[2] || path.resolve(__dirname, "../..");
const h = (s) => crypto.createHash("sha1").update(s).digest("hex").slice(0, 12);

const DR = "src/events/DroughtEvent.lua", BH = "src/events/BumperHarvestEvent.lua", TD = "src/events/TradeDisruptionEvent.lua",
  FP = "src/events/FinancialPanicEvent.lua", LB = "src/events/LivestockBoomEvent.lua", EC = "src/MDMEventConfig.lua";
const mutants = [
  ["M1 drought names corn again", DR, '"canola", "maize", "dryCorn"', '"canola", "corn", "dryCorn"'],
  ["M2 bumper harvest names corn again", BH, '"barley", "maize", "dryCorn"', '"barley", "corn", "dryCorn"'],
  ["M3 trade disruption names corn again", TD, '"canola", "maize", "dryCorn"', '"canola", "corn", "dryCorn"'],
  ["M4 financial panic names CORN again", FP, '"CANOLA", "MAIZE", "DRYCORN"', '"CANOLA", "CORN", "DRYCORN"'],
  ["M5 financial panic drops maize", FP, '"CANOLA", "MAIZE", "DRYCORN"', '"CANOLA", "DRYCORN"'],
  ["M6 trade disruption misspells maize", TD, '"canola", "maize", "dryCorn"', '"canola", "maze", "dryCorn"'],
  ["M7 livestock boom loses maize", LB, '"SILAGE", "MAIZE", "DRYCORN"', '"SILAGE", "DRYCORN"'],
  ["M8 drought expiry removes the wrong id", DR, 'removeModifierById(fillType.index, EVENT_ID .. "_" .. cropName)', 'removeModifierById(fillType.index, EVENT_ID .. "_" .. cropName:upper())'],
  ["M9 custom crops are never skipped (applyExtra)", EC, 'if ft and not MDMEventConfig.hasBuiltInModifier(eventId, ft.index) then\n            g_MarketDynamics.marketEngine:addModifier', 'if ft then\n            g_MarketDynamics.marketEngine:addModifier'],
  ["M10 trade disruption custom crops are never skipped", TD, 'if fillType and not MDMEventConfig.hasBuiltInModifier(EVENT_ID, fillType.index) then', 'if fillType then'],
  ["M11 a modifier of any other event blocks a custom crop", EC, 'id:sub(1, #prefix) == prefix and id:sub(1, #cfgPrefix) ~= cfgPrefix', 'id:sub(1, #cfgPrefix) ~= cfgPrefix'],
  ["M12 the check never finds a modifier", EC, '            return true\n        end\n    end\n    return false', '            return false\n        end\n    end\n    return false'],
  ["M13 the check reads the wrong event prefix", EC, 'local prefix = eventId .. "_"', 'local prefix = eventId .. "x"'],
  ["M14 the check looks at the wrong fill type", EC, 'engine.prices[fillTypeIndex]', 'engine.prices[3]'],
  ["M15 the check always finds one", EC, 'if not entry then return false end', 'if not entry then return true end\n    if true then return true end'],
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
