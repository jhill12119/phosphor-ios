// The numbers the web runtime gives (noise, a map's pixels), as JSON: test/swift-check.sh compares Swift's with them.
//   node tools/phos/test/values.js > js-values.json
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { compile, load } = require('../core/compile');

const res = compile(load([path.join(__dirname, '../examples')]), ['js']);
const sb = { console, Math, Object, Array, String, Number, JSON, Promise, Set, Map, Error, Uint8ClampedArray };
sb.globalThis = sb;
vm.createContext(sb);
vm.runInContext(fs.readFileSync(path.join(__dirname, '../runtime/phos-rt.js'), 'utf8'), sb);
vm.runInContext(res.out.js.files['phos-out.js'], sb);
const P = sb.phos;
const out = { hash: [], noise: [], fbm: [], height: [], map: [] };
for (const [a, b, s] of [[3, -4, 9], [0, 0, 0], [-123456, 7891011, 1234], [2147483647, -2147483648, 5]]) out.hash.push(P.hash(a, b, s));
for (const [x, z, s] of [[1.25, -3.5, 7], [0.5, 0.5, 0], [-1000.75, 333.3, 1234], [12.000001, -0.999999, 3]]) out.noise.push(P.noise(x, z, s));
for (const [x, z, o, s] of [[10.3, 4.7, 5, 1234], [-2, 3, 1, 0], [0.01, 0.02, 8, 99], [5, 5, 3.5, 1]]) out.fbm.push(P.fbm(x, z, o, s));
for (const [x, z] of [[0, 0], [100, -50], [-1500, 900], [1999, 1999]]) out.height.push(P.world('Isle').height(x, z));
P.renderMap('IsleMap').then(m => {
  for (const [i, j] of [[0, 0], [256, 256], [100, 300], [511, 511], [200, 250], [300, 180]]) out.map.push(Array.from(m.data.slice((j * m.size + i) * 4, (j * m.size + i) * 4 + 4)));
  process.stdout.write(JSON.stringify(out) + '\n');
});
