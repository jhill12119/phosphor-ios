#!/usr/bin/env node
// Pixel compare of the Swift shots and the web shots: node compare.js <swift dir> <web dir> <out dir>
// For each parity-<n>.png on both sides: the mean difference per channel (0-255), the share of pixels off by more
// than 24 in any channel, and a diff image (gray where they match, red where the Swift frame is off).
'use strict';
const fs = require('fs'), path = require('path'), { PNG } = require('pngjs');
const [sw, web, out] = process.argv.slice(2);
fs.mkdirSync(out, { recursive: true });
const lines = ['image parity (Swift against the web game)'];
for (const f of fs.readdirSync(web).filter(f => /^(parity-(\d+|dry|wet)|minimap|play-minimap|play-map|play-map-drag)\.png$/.test(f)).sort()) {
    if (!fs.existsSync(path.join(sw, f))) { lines.push(`${f}: no Swift shot`); continue; }
    const a = PNG.sync.read(fs.readFileSync(path.join(sw, f))), b = PNG.sync.read(fs.readFileSync(path.join(web, f)));
    if (a.width !== b.width || a.height !== b.height) { lines.push(`${f}: sizes differ, Swift ${a.width}x${a.height}, web ${b.width}x${b.height}`); continue; }
    const d = new PNG({ width: a.width, height: a.height });
    let sum = 0, off = 0;
    for (let i = 0; i < a.data.length; i += 4) {
        const e = Math.max(Math.abs(a.data[i] - b.data[i]), Math.abs(a.data[i + 1] - b.data[i + 1]), Math.abs(a.data[i + 2] - b.data[i + 2]));
        sum += Math.abs(a.data[i] - b.data[i]) + Math.abs(a.data[i + 1] - b.data[i + 1]) + Math.abs(a.data[i + 2] - b.data[i + 2]);
        if (e > 24) off++;
        const g = (b.data[i] + b.data[i + 1] + b.data[i + 2]) / 9;
        d.data[i] = e > 24 ? 255 : g; d.data[i + 1] = e > 24 ? 0 : g; d.data[i + 2] = e > 24 ? 0 : g; d.data[i + 3] = 255;
    }
    const n = a.width * a.height;
    fs.writeFileSync(path.join(out, f.replace('.png', '-diff.png')), PNG.sync.write(d));
    lines.push(`${f}: mean difference ${(sum / n / 3).toFixed(2)} of 255, ${(100 * off / n).toFixed(2)}% of pixels off by more than 24`);
}
fs.writeFileSync(path.join(out, 'parity.txt'), lines.join('\n') + '\n');
console.log(lines.join('\n'));
