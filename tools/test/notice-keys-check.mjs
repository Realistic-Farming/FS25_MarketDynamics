// MD-T7: every locale file carries the four settlement-notice texts, with the placeholders the code
// fills (src/events/MDMContractNoticeEvent.lua buildText): the two fulfilled texts take two %s (the
// product, the formatted amount), the two defaulted texts take four %s (the product, litres delivered,
// litres contracted, the formatted amount). No number specifier (every value is passed as text) and no
// fixed "$". A locale without a translation carries the English text behind "[EN] ".
// Usage: node tools/test/notice-keys-check.mjs   (exit 1 on any failure)
import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const DIR = join(ROOT, "translations");
const SHAPES = {
  mdm_notice_fulfilled_plus: 2,
  mdm_notice_fulfilled_minus: 2,
  mdm_notice_defaulted_plus: 4,
  mdm_notice_defaulted_minus: 4,
};
const files = readdirSync(DIR).filter((f) => /^translation_[a-z]{2}\.xml$/.test(f)).sort();
let fails = 0, checked = 0;
for (const f of files) {
  const text = readFileSync(join(DIR, f), "utf8");
  for (const [key, want] of Object.entries(SHAPES)) {
    const m = text.match(new RegExp(`name="${key}"[ \\t\\r\\n]+text="([^"]*)"`));
    if (!m) { console.log(`FAIL ${f} ${key}: missing`); fails++; continue; }
    const v = m[1];
    checked++;
    const specs = v.replace(/%%/g, "").match(/%[-+ 0#]*\d*(?:\.\d+)?[a-zA-Z]/g) || [];
    const s = specs.filter((x) => x.endsWith("s")).length;
    if (v.includes("$")) { console.log(`FAIL ${f} ${key}: a fixed "$" in "${v}"`); fails++; }
    if (s !== want || specs.length !== s) { console.log(`FAIL ${f} ${key}: placeholders ${JSON.stringify(specs)} in "${v}", want ${want} %s and nothing else`); fails++; }
  }
}
console.log(`${fails ? "FAIL" : "PASS"} - ${checked} notice texts in ${files.length} locale files, ${fails} failed.`);
process.exit(fails ? 1 : 0);
