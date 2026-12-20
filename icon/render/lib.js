// shared: launch the GPU headless shell, open Islander with high graphics on, start play
const puppeteer = require('/home/ubuntu/harmony-browse/node_modules/puppeteer-core');
const wait = (ms) => new Promise(r => setTimeout(r, ms));
module.exports = async (W, H, prof) => {
  const b = await puppeteer.launch({ executablePath: '/srv/vh-render/chrome-headless-shell-linux64/chrome-headless-shell', headless: true, protocolTimeout: 3600000,
    userDataDir: prof, env: Object.assign({}, process.env, { VK_ICD_FILENAMES: '/usr/share/vulkan/icd.d/nvidia_icd.json', DISPLAY: '', WAYLAND_DISPLAY: '' }),
    args: ['--no-sandbox', '--enable-gpu', '--ignore-gpu-blocklist', '--use-angle=vulkan', '--enable-features=Vulkan', '--autoplay-policy=no-user-gesture-required'] });
  const p = await b.newPage(); await p.setViewport({ width: W, height: H, deviceScaleFactor: 1 });
  const errs = []; p.on('pageerror', e => errs.push(e.message)); p.on('console', m => { const t = m.text(); if (m.type() === 'error' && !/404|Failed to load/.test(t)) errs.push(t); if (/^ICON|HQ render|WebGL|GL_|context|warn/i.test(t)) console.log('console:', m.type(), t.slice(0, 300)); });
  const fs = require('fs'), SRC = fs.readFileSync('/var/www/aqua-dev/editor/3-world/build.js', 'utf8').replace('window.owBuild = {', 'window.__ev = (x) => eval(x); window.owBuild = {').replace('  spawnMesh(out.solid, ox, oz);\n', '  spawnMesh(out.solid, ox, oz);\n  if (window.__icon) window.__icon(out.solid, ox, oz);\n');
  if (!SRC.includes('window.__icon(out.solid')) throw new Error('hook spot moved');
  await p.setRequestInterception(true); p.on('request', q => /3-world\/build\.js/.test(q.url()) ? q.respond({ status: 200, contentType: 'application/javascript', body: SRC }) : q.continue());
  await p.evaluateOnNewDocument(() => { try { localStorage.setItem('ow_hq', '1'); } catch (_) {} });
  await p.goto('https://dev.aqua-studios.com/editor/3-world/creator.html?new=1&openworld=1&tertest=1&detail=high', { waitUntil: 'load', timeout: 120000 });
  await require('/home/vanh/branches/creative/work/open-world/test/_engine.js')(p, errs);
  await wait(6000); await p.evaluate(() => { document.getElementById('p2gate')?.remove(); startPlay(); }); await wait(8000);
  const X = (s) => p.evaluate((s) => __ev(s), s);
  return { b, p, errs, wait, X };
};
