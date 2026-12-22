// Mutant battery for MD-A1 (world events on the game calendar).
// Usage: node tools/test/mutate_md_a1_events_calendar.cjs   (run from anywhere; restores every file)
// Each mutant is applied alone, proved to have landed (hash), run against the suite,
// and the file restored and hash-checked. KILLED = MD-A1 shows a failure or an error.
const fs = require("fs"), cp = require("child_process"), crypto = require("crypto"), path = require("path");
const repo = process.argv[2] || path.resolve(__dirname, "../..");
const h = (s) => crypto.createHash("sha1").update(s).digest("hex").slice(0, 12);

const WES = "src/WorldEventSystem.lua", MD = "src/MarketDynamics.lua", DR = "src/events/DroughtEvent.lua";
const mutants = [
  ["M1 the rate per year is not divided by days per month", WES,
    "return math.max(0, event.ratePerYear) / (periodsInYear() * days)",
    "return math.max(0, event.ratePerYear) / periodsInYear()"],
  ["M2 a game year is one month long", WES,
    "    return 12\nend", "    return 1\nend"],
  ["M3 a step of several days draws once, like one day", WES,
    "freqScale * days)", "freqScale)"],
  ["M4 no cap: every free kind can start in one step", WES,
    "            self:_fireEvent(event, monoNow)\n            break\n", "            self:_fireEvent(event, monoNow)\n"],
  ["M5 durations are in game days, not months", WES,
    "return lo * monthMs(), math.max(lo, hi) * monthMs()", "return lo * DAY_MS, math.max(lo, hi) * DAY_MS"],
  ["M6 the cooldown is a fixed 30 day month", WES,
    "return event.cooldownMonths * monthMs()", "return event.cooldownMonths * 30 * DAY_MS"],
  ["M7 the cooldown months are read as days", WES,
    "return event.cooldownMonths * monthMs()", "return event.cooldownMonths * DAY_MS"],
  ["M8 the old probability is not scaled by days per month", WES,
    "local ticksPerDay = DAY_MS / (LEGACY_TICK_MS * days)", "local ticksPerDay = DAY_MS / LEGACY_TICK_MS"],
  ["M9 the old durations lose the days per month scale", WES,
    "    local scale = MDMUtil.getMonthLengthScale()\n    return (event.minDurationMs", "    local scale = 1\n    return (event.minDurationMs"],
  ["M10 the default model's day change draws nothing", MD,
    "    self.worldEvents:stepDays(1)     -- one draw per game day (hazard per game year)\n", ""],
  ["M11 the calendar day cursor never advances", MD,
    "    self.eventDay = day\n    self.worldEvents:stepDays(crossed)", "    self.worldEvents:stepDays(crossed)"],
  ["M12 the first calendar reading draws a day", MD,
    "    if self.eventDay == nil then\n        self.eventDay = day\n        return\n    end",
    "    if self.eventDay == nil then\n        self.eventDay = day - 1\n    end"],
  ["M13 the events-off setting is ignored", WES,
    "    if not settings or settings.eventsEnabled == false then return end\n    self:_rollForEvents(n)",
    "    if not settings then return end\n    self:_rollForEvents(n)"],
  ["M14 the frequency setting is ignored", WES,
    "getHazardPerDay(event) * freqScale * days)", "getHazardPerDay(event) * days)"],
  ["M15 a pure client rolls", WES,
    "function WorldEventSystem:stepDays(n)\n    if g_server == nil then return end\n", "function WorldEventSystem:stepDays(n)\n"],
  ["M16 an event lasts three times its longest duration", WES,
    "    local duration  = minDur + math.random() * (maxDur - minDur)\n    local legacyNow = MDMUtil.getGameTime()",
    "    local duration  = 3 * maxDur\n    local legacyNow = MDMUtil.getGameTime()"],
  ["M17 a disabled event still rolls", WES,
    "        if not (disabled and disabled[id]) and not self.active[id] then", "        if not self.active[id] then"],
  ["M18 the drought rate is 8 a year, not 0.08", DR,
    "ratePerYear    = 0.08,", "ratePerYear    = 8,"],
  ["M19 the drought lasts 6 to 14 game days", DR,
    "minDurationMonths = 6,", "minDurationMonths = 0.2,"],
  ["M20 a raw-dt timer draws again every 5 minutes", WES,
    "    local changed = false\n    local monoNow, legacyNow",
    "    local changed = false\n    self._t = (self._t or 0) + dt\n    if self._t >= 300000 then self._t = 0; self:stepDays(1) end\n    local monoNow, legacyNow"],
  ["M21 a days-per-month change leaves the event life as it was", WES,
    "    if prev == nil or prev == dpp then return end\n", "    do return end\n"],
  ["M22 a days-per-month change leaves the cooldown as it was", WES,
    "            event.lastFiredMonotonicMs = monoNow - (monoNow - event.lastFiredMonotonicMs) * ratio\n", "\n"],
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
    const line = (out.match(/^.*MD-A1-events.*$/m) || ["(no MD-A1 line)"])[0].trim();
    const survived = /\(\d+ passed, 0 failed\)$/.test(line) && !/error/i.test(line);
    if (!survived) killed++;
    const rows = (out.match(/FAIL [A-M]\d*b?/g) || []).slice(0, 4).join(", ");
    console.log(`${name}: ${survived ? "SURVIVED" : "KILLED"} :: ${line}${rows ? " :: " + rows : ""}`);
  }
} finally {
  for (const [rel, text] of Object.entries(originals)) fs.writeFileSync(path.join(repo, rel), text);
  const ok = Object.entries(originals).every(([rel, text]) => h(fs.readFileSync(path.join(repo, rel), "utf8")) === h(text));
  console.log(`restored ${ok ? "OK" : "MISMATCH"}; killed ${killed} of ${ran} run, ${mutants.length} defined`);
}
