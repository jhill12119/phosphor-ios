// Phos in a real browser: compiles the examples, puts them beside phosphor.js in a folder, opens test/web.html in
// headless Chromium (WebGL2 in software), and checks what the page reports.
//   node tools/phos/test/web.js [chromium]       (exit 0: passed)
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { compile, load } = require('../core/compile');

const browser = process.argv[2] || ['chromium-browser', 'chromium', 'google-chrome'].find(b => { try { execFileSync('which', [b], { stdio: 'ignore' }); return true; } catch (_) { return false; } });
// a snap Chromium reads only the home folder (not /tmp): the page goes beside this test
const dir = fs.mkdtempSync(path.join(process.env.PHOS_WEB_DIR || __dirname, 'web-run-'));
const res = compile(load([path.join(__dirname, '../examples')]), ['js']);
fs.writeFileSync(path.join(dir, 'phos-out.js'), res.out.js.files['phos-out.js']);
fs.copyFileSync(path.join(__dirname, '../runtime/phos-rt.js'), path.join(dir, 'phos-rt.js'));
fs.copyFileSync(path.join(__dirname, '../../js2swift/src/phosphor.js'), path.join(dir, 'phosphor.js'));
fs.copyFileSync(path.join(__dirname, 'web.html'), path.join(dir, 'web.html'));
const dom = execFileSync(browser, ['--headless=new', '--no-sandbox', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--allow-file-access-from-files',
  '--virtual-time-budget=5000', '--dump-dom', 'file://' + path.join(dir, 'web.html')], { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'ignore'] });
const m = /PHOS-RESULT\n([\s\S]*?)\nPHOS-END/.exec(dom);
if (!m) { console.log('no result from the page'); process.exit(1); }
const out = m[1].replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
console.log(out);
const okAll = /^meshes 6$/m.test(out) && /^shader errors 0$/m.test(out) && /^custom programs 1$/m.test(out) && /^riding true/m.test(out) && /^gl error 0$/m.test(out) && /^phos errors 0$/m.test(out);
console.log(okAll ? 'web: passed' : 'web: FAILED');
fs.rmSync(dir, { recursive: true, force: true });
process.exitCode = okAll ? 0 : 1;
