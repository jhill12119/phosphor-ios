// Compares test/values.js's numbers (the web) with test/swift-main.swift's (Swift): node compare.js js.json swift.json
'use strict';
const fs = require('fs');
const [a, b] = process.argv.slice(2).map(f => JSON.parse(fs.readFileSync(f, 'utf8')));
let bad = 0;
for (const k of Object.keys(a)) {
  a[k].forEach((x, i) => {
    const y = b[k] && b[k][i];
    const same = Array.isArray(x) ? JSON.stringify(x) === JSON.stringify(y) : Math.abs(x - y) <= 1e-12 * Math.max(1, Math.abs(x));
    if (!same) { bad++; console.log(`differ: ${k}[${i}] web ${JSON.stringify(x)} swift ${JSON.stringify(y)}`); }
  });
}
console.log(bad ? `${bad} differ` : `web and Swift agree (${Object.values(a).flat().length} values)`);
process.exitCode = bad ? 1 : 0;
