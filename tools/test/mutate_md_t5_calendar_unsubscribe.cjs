// Mutant battery for MD-T5 (calendar unsubscribe).
// Usage: node tools/test/mutate_md_a1_events_calendar.cjs   (run from anywhere; restores every file)
// Each mutant is applied alone, proved to have landed (hash), run against the suite,
// and the file restored and hash-checked. KILLED = MD-T5 shows a failure or an error.
const fs = require("fs"), cp = require("child_process"), crypto = require("crypto"), path = require("path");
const repo = process.argv[2] || path.resolve(__dirname, "../..");
const h = (s) => crypto.createHash("sha1").update(s).digest("hex").slice(0, 12);

const MD = "src/MarketDynamics.lua";
const mutants = [
  ["M1 the old order again for HOUR", MD, 'unsubscribe(MessageType.HOUR_CHANGED, self, self._onNativeHourChanged)', 'unsubscribe(MessageType.HOUR_CHANGED, self._onNativeHourChanged, self)'],
  ["M2 the old order again for DAY", MD, 'unsubscribe(MessageType.DAY_CHANGED,  self, self._onNativeDayChanged)', 'unsubscribe(MessageType.DAY_CHANGED,  self._onNativeDayChanged,  self)'],
  ["M3 HOUR is not unsubscribed", MD, '        g_messageCenter:unsubscribe(MessageType.HOUR_CHANGED, self, self._onNativeHourChanged)\n', ''],
  ["M4 DAY is not unsubscribed", MD, '        g_messageCenter:unsubscribe(MessageType.DAY_CHANGED,  self, self._onNativeDayChanged)\n', ''],
  ["M5 DAY is unsubscribed from the HOUR type", MD, 'unsubscribe(MessageType.DAY_CHANGED,  self, self._onNativeDayChanged)', 'unsubscribe(MessageType.HOUR_CHANGED,  self, self._onNativeDayChanged)'],
  ["M6 HOUR is unsubscribed with the day callback", MD, 'unsubscribe(MessageType.HOUR_CHANGED, self, self._onNativeHourChanged)', 'unsubscribe(MessageType.HOUR_CHANGED, self, self._onNativeDayChanged)'],
  ["M7 the native branch is skipped", MD, 'elseif self.calendarSource == "native" and g_messageCenter ~= nil then', 'elseif false and g_messageCenter ~= nil then'],
  ["M8 the incumbent day unsubscription is gone", MD, '        g_messageCenter:unsubscribe(MessageType.DAY_CHANGED, self, self._onIncumbentDayChanged)\n', ''],
  ["M9 the incumbent unsubscription uses the old order", MD, 'unsubscribe(MessageType.DAY_CHANGED, self, self._onIncumbentDayChanged)', 'unsubscribe(MessageType.DAY_CHANGED, self._onIncumbentDayChanged, self)'],
  ["M10 the TimeGuard hour tick is not detached", MD, '        tg:unsubscribeTick("hour", "MDM-calendar")\n', ''],
  ["M11 the TimeGuard day tick is not detached", MD, '        tg:unsubscribeTick("day",  "MDM-calendar")\n', ''],
  ["M12 delete skips the calendar source test (never unsubscribes native)", MD, 'self.calendarSource == "native" and', 'self.calendarSource == "poll" and'],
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
    const line = (out.match(/^.*MD-T5.*$/m) || ["(no MD-T5 line)"])[0].trim();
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
