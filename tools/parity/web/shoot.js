#!/usr/bin/env node
// The web side of the game-level image parity check: the web game in Chrome, run the way the Swift harness runs the
// translated game in PARITY_FRAMES mode (tools/js2swift/run/main.swift), and shots of its 3D canvas.
//   node shoot.js <out dir> [frames] [shots] [seed] [query]
// Both sides: Math.random is mulberry32 from the seed, the clock is virtual (0 at load, 1/60 s a frame, Date.now is
// 1800000000000 + it), timers run on that clock, a frame runs only once every request has its answer (its body
// read), requests other than GET are not sent (a 204 answer), the page is 1280x800 at scale 1, and there are no
// Workers for the parity frames (the game's no-worker paths run on both). The play check (PLAY_ONLY) keeps them: the
// world map draws only with Workers, and the app runs the game's worker source in its host.
// Chrome: CHROME names it, else the usual places. Needs puppeteer-core (npm i puppeteer-core).
'use strict';
const fs = require('fs'), path = require('path');
const puppeteer = require('puppeteer-core');
const [out = 'web-shots', frames = '180', shotList = '60,180', seed = '1', query0 = 'islander'] = process.argv.slice(2);
// Van's Islander by default (tools/js2swift/islander-project.json): put in the browser's project list as the editor's
// save does and opened with ?pid=, as main.swift and the app do; "?openworld=1" is the Open World the editor makes
const islander = query0 === 'islander' ? JSON.parse(fs.readFileSync(path.join(__dirname, '../../js2swift/islander-project.json'), 'utf8')) : null;
const det = process.env.ISLANDER_DETAIL || 'medium';   // as main.swift: medium trees unless ISLANDER_DETAIL says ("project": his own)
const query = islander ? '?pid=' + islander._pid + (det === 'project' ? '' : '&detail=' + det) : query0;
const URL0 = 'https://dev.aqua-studios.com/editor/3-world/creator.html' + query;
const CHROME = process.env.CHROME || ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/usr/bin/google-chrome', '/usr/bin/chromium-browser', '/snap/bin/chromium'].find(p => fs.existsSync(p));

function shim(seed, workers) {
    let s = seed >>> 0, clock = 0;
    const EPOCH = 1800000000000;
    Math.random = function () {
        s = (s + 0x6D2B79F5) >>> 0; const a = s;
        let t = Math.imul(a ^ (a >>> 15), 1 | a);
        t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
    performance.now = () => clock;
    const RD = Date;
    function D(...a) { if (!new.target) return new RD(EPOCH + Math.floor(clock)).toString(); return a.length ? new RD(...a) : new RD(EPOCH + Math.floor(clock)); }
    D.prototype = RD.prototype; D.now = () => EPOCH + Math.floor(clock); D.parse = RD.parse; D.UTC = RD.UTC;
    window.Date = D;
    // timers and frames on the virtual clock
    let nextId = 1, timers = [], rafs = [];
    window.setTimeout = (f, ms, ...rest) => { const id = nextId++; timers.push({ id, due: clock + Math.max(0, +ms || 0), f, rest }); return id; };
    window.setInterval = (f, ms, ...rest) => { const id = nextId++, e = Math.max(4, +ms || 4); timers.push({ id, due: clock + e, f, rest, every: e }); return id; };
    window.clearTimeout = window.clearInterval = id => { timers = timers.filter(t => t.id !== id); };
    window.requestAnimationFrame = f => { const id = nextId++; rafs.push({ id, f }); return id; };
    window.cancelAnimationFrame = id => { rafs = rafs.filter(r => r.id !== id); };
    if (!workers) { delete window.Worker; window.Worker = undefined; }
    else { window.__wmsg = 0; const W = window.Worker; window.Worker = class extends W { constructor(...a) { super(...a); this.addEventListener('message', () => window.__wmsg++); } }; }
    // requests: counted until their body is read; writes are not sent
    let inFlight = 0;
    const realFetch = window.fetch.bind(window);
    window.fetch = async (input, opts = {}) => {
        const method = String(opts.method || (input && input.method) || 'GET').toUpperCase();
        if (method !== 'GET') return new Response(null, { status: 204 });
        inFlight++;
        try {
            const r = await realFetch(input, opts), body = await r.arrayBuffer();
            const c = new Response(r.status === 204 || r.status === 304 ? null : body, { status: r.status, statusText: r.statusText, headers: r.headers });
            Object.defineProperty(c, 'url', { value: r.url });
            return c;
        } finally { inFlight--; }
    };
    // one callback, then everything it queued (microtasks) before the next, as the Swift host drains after each
    const mc = new MessageChannel(), waiters = [];
    mc.port1.onmessage = () => waiters.shift()();
    const turn = () => new Promise(r => { waiters.push(r); mc.port2.postMessage(0); });
    const call = async (f, args) => { try { if (typeof f === 'function') f(...args); } catch (e) { console.error('Uncaught', e && e.stack || e); } await turn(); };
    window.__parity = {
        inFlight: () => inFlight,
        async step(t) {
            clock = t;
            for (;;) {
                const due = timers.filter(x => x.due <= t);
                if (!due.length) break;
                const x = due.reduce((a, b) => (b.due < a.due || b.due === a.due && b.id < a.id) ? b : a);
                if (x.every) x.due += x.every; else timers = timers.filter(y => y !== x);
                await call(x.f, x.rest);
            }
            const now = rafs; rafs = [];
            for (const r of now) await call(r.f, [t]);
        },
    };
}

(async () => {
    fs.mkdirSync(out, { recursive: true });
    const browser = await puppeteer.launch({ executablePath: CHROME, headless: 'new',
        args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist', '--window-size=1280,800', '--force-device-scale-factor=1'] });
    const page = await browser.newPage();
    await page.setViewport({ width: 1280, height: 800, deviceScaleFactor: 1 });
    const log = [];
    page.on('console', m => log.push(m.type() + ': ' + m.text()));
    page.on('pageerror', e => log.push('pageerror: ' + e.message));
    page.on('requestfailed', r => log.push('requestfailed: ' + r.url().slice(0, 120) + ' ' + (r.failure() || {}).errorText));
    // the device the Swift host says it is (JSHost navigator): an iPad, so the game takes its touch-device paths on both
    await page.setUserAgent('Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) PhosphorApp');
    await page.evaluateOnNewDocument(() => { for (const [k, v] of [['platform', 'iPad'], ['maxTouchPoints', 5], ['hardwareConcurrency', 6], ['language', 'en-US']]) Object.defineProperty(Navigator.prototype, k, { get: () => v }); });
    // the play check (PLAY_ONLY) keeps Workers: the world map draws only with them, and the app runs its workers
    await page.evaluateOnNewDocument(shim, +seed, !!process.env.PLAY_ONLY);
    if (islander) await page.evaluateOnNewDocument((p) => {
        let reg = null; try { reg = JSON.parse(localStorage.getItem('ph_projects') || 'null'); } catch (_) {}
        if (!reg || typeof reg !== 'object') reg = {};
        reg[p._pid] = { name: p.name, updated: Date.now(), stages: p.stages.length, objects: p.stages.reduce((n, s) => n + s.objects.length, 0), data: p };
        localStorage.setItem('ph_projects', JSON.stringify(reg)); localStorage.setItem('ph3_project', p._pid);
    }, islander);
    // the page runs the scripts the translated program has (tools/js2swift/program.json) and no others: beta.js (the
    // studio's sign-in gate) and iconify.js are not part of it, so they get an empty script. Nothing but GET goes out.
    const prog = require(path.resolve(__dirname, '../../js2swift/program.json'));
    const have = new Set(prog.units.flatMap(u => u.program || [u.file]).map(f => path.basename(f)));
    await page.setRequestInterception(true);
    // creator.html with only its big inline script (creator-inline.js, as fetch.js takes it): the small ones (the
    // project gate that sends a visitor with no project to the account page) are not in the program either
    const html = await (await fetch(URL0.replace(/\?.*$/, ''))).text();
    const inl = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)], big = inl.reduce((a, b) => b[1].length > a[1].length ? b : a);
    const page0 = html.replace(/<script>([\s\S]*?)<\/script>/g, (m) => m === big[0] ? m : '<script></script>');
    log.push(`inline scripts: kept 1 of ${inl.length}`);
    page.on('request', r => {
        const u = new URL(r.url());
        if (r.method() !== 'GET') return r.respond({ status: 204, body: '' });
        if (r.resourceType() === 'document' && u.pathname === '/editor/3-world/creator.html') return r.respond({ status: 200, contentType: 'text/html; charset=utf-8', body: page0 });
        if (r.resourceType() === 'script' && u.pathname.startsWith('/editor/3-world/') && !have.has(path.basename(u.pathname))) {
            log.push('left out: ' + u.pathname);
            return r.respond({ status: 200, contentType: 'text/javascript', body: '' });
        }
        r.continue();
    });
    const t0 = Date.now();
    await page.goto(URL0, { waitUntil: 'load', timeout: 120000 });
    console.log('loaded:', Date.now() - t0, 'ms');
    const settle = async () => {
        const until = Date.now() + 60000;
        do { await new Promise(r => setTimeout(r, 5)); } while (await page.evaluate(() => window.__parity.inFlight()) > 0 && Date.now() < until);
    };
    // the 3D canvas at 1280x800 like the Swift frames: the page keeps a bar, so the window grows by its height
    const vh = await page.evaluate(() => { const c = document.getElementById('view'); return c ? c.getBoundingClientRect().height : 800; });
    if (Math.round(vh) !== 800) {
        await page.setViewport({ width: 1280, height: 800 + (800 - Math.round(vh)), deviceScaleFactor: 1 });
        await page.evaluate(() => window.dispatchEvent(new Event('resize')));
        console.log('view canvas was', vh, 'tall; now', await page.evaluate(() => document.getElementById('view').getBoundingClientRect().height));
    }
    await settle();
    const shots = new Set(shotList.split(',').map(Number));
    for (let f = 1; f <= +frames; f++) {
        await page.evaluate(t => window.__parity.step(t), f * 1000 / 60);
        await settle();
        if (shots.has(f)) {
            // the 3D canvas alone (#view; the Swift shots have no HTML on them), everything else hidden
            const box = await page.evaluate(() => {
                const c = document.getElementById('view') || [...document.querySelectorAll('canvas')].sort((a, b) => b.width * b.height - a.width * a.height)[0];
                window.__hid = [];
                document.querySelectorAll('body *').forEach(e => { if (e !== c && !e.contains(c)) { window.__hid.push([e, e.style.visibility]); e.style.visibility = 'hidden'; } });
                const r = c.getBoundingClientRect(); return { x: r.x, y: r.y, width: r.width, height: r.height };
            });
            await page.screenshot({ path: path.join(out, `parity-${f}.png`), clip: box });
            await page.evaluate(() => { for (const [e, v] of window.__hid) e.style.visibility = v; });
            console.log(`shot parity-${f}.png ${Math.round(box.width)}x${Math.round(box.height)}`);
        }
    }
    // PLAY_ONLY: the frames above only let the page settle (as main.swift): straight to the play check
    if (!process.env.PLAY_ONLY) {
    // one frame more with the water hidden: what is under it (the refraction's background), as main.swift does
    {
        await page.evaluate(() => { for (const m of scene.meshes) if (m.material && m.material.refract2 > 0) m.visible = false; });
        await page.evaluate(t => window.__parity.step(t), (+frames + 1) * 1000 / 60);
        await settle();
        const box = await page.evaluate(() => {
            const c = document.getElementById('view') || [...document.querySelectorAll('canvas')].sort((a, b) => b.width * b.height - a.width * a.height)[0];
            window.__hid = [];
            document.querySelectorAll('body *').forEach(e => { if (e !== c && !e.contains(c)) { window.__hid.push([e, e.style.visibility]); e.style.visibility = 'hidden'; } });
            const r = c.getBoundingClientRect(); return { x: r.x, y: r.y, width: r.width, height: r.height };
        });
        await page.screenshot({ path: path.join(out, 'parity-dry.png'), clip: box });
        await page.evaluate(() => { for (const [e, v] of window.__hid) e.style.visibility = v; });
        console.log('shot parity-dry.png');
    }
    // and the water again, opaque and without refraction: its own lit color (main.swift does the same)
    {
        await page.evaluate(() => { for (const m of scene.meshes) if (m.material && m.material.refract2 > 0) { m.visible = true; m.material.opacity = 0.999; m.material.refract2 = 0; } });
        await page.evaluate(t => window.__parity.step(t), (+frames + 2) * 1000 / 60);
        await settle();
        const box = await page.evaluate(() => {
            const c = document.getElementById('view') || [...document.querySelectorAll('canvas')].sort((a, b) => b.width * b.height - a.width * a.height)[0];
            window.__hid = [];
            document.querySelectorAll('body *').forEach(e => { if (e !== c && !e.contains(c)) { window.__hid.push([e, e.style.visibility]); e.style.visibility = 'hidden'; } });
            const r = c.getBoundingClientRect(); return { x: r.x, y: r.y, width: r.width, height: r.height };
        });
        await page.screenshot({ path: path.join(out, 'parity-wet.png'), clip: box });
        await page.evaluate(() => { for (const [e, v] of window.__hid) e.style.visibility = v; });
        console.log('shot parity-wet.png');
    }
    // the minimap's canvas (worldmap.js) as it is, for main.swift's minimap.png
    {
        const url = await page.evaluate(() => { const c = document.getElementById('wmMini'); return c && c.width ? c.toDataURL('image/png') : null; });
        if (url) { fs.writeFileSync(path.join(out, 'minimap.png'), Buffer.from(url.split(',')[1], 'base64')); console.log('shot minimap.png'); }
        else console.log('minimap: none');
        console.log('minimap: ' + await page.evaluate(() => { try { return 'worldMap=' + JSON.stringify(project.ui && project.ui.worldMap) + ' mode=' + mode + ' terr=' + !!terr + ' stage=' + !!terrStage() + ' bayMapOn=' + !!window.bayMapOn + ' display=' + document.getElementById('wmMini').style.display; } catch (e) { return String(e); } }));
    }
    }   // !PLAY_ONLY
    // play as the app opens it: PLAY pressed, the title page, PLAY on it; then what the page shows at fixed places
    // ("hud:" lines, as main.swift prints the app's; the same elements left out: what the app draws itself)
    {
        let f = +frames + 4;
        const step = async (k) => { for (let i = 0; i < k; i++) { f++; await page.evaluate(t => window.__parity.step(t), f * 1000 / 60); await settle(); } };
        // real Workers answer in real time, not on the virtual clock: up to 30 s of frames, until a second passes with no
        // message (worldmap.js's FAIL means none run); the Swift side's workers run in its timers, settled each frame
        const workersIn = async () => {
            if (!process.env.PLAY_ONLY) return;
            let last = -1, quiet = 0;
            for (let i = 0; i < 120 && quiet < 4; i++) {
                await new Promise(r => setTimeout(r, 250)); await step(2);
                const n = await page.evaluate(() => window.__wmsg); quiet = n === last ? quiet + 1 : 0; last = n;
            }
            console.log('workers: web, ' + last + ' messages counted');
        };
        const disp = () => page.evaluate(() => ['ttPage', 'wmMini', 'wmMiniBtn'].map(id => { const e = document.getElementById(id); return e ? e.style.display : 'none'; }));
        await page.evaluate(() => { try { startPlay(); } catch (e) { console.error('startPlay', e); } });
        await step(150);   // as main.swift: the title's buttons slide in first
        let d = await disp();
        console.log(`play: mode=${await page.evaluate(() => mode)} title=${d[0]} minimap=${d[1]} map button=${d[2]}`);
        await page.screenshot({ path: path.join(out, 'play-title.png') });
        await page.evaluate(() => { const b = document.querySelector('#ttPage [data-play]'); if (b) b.click(); else console.log('play: no PLAY on a title page'); });
        await step(240);
        d = await disp();
        console.log(`play: after PLAY title=${d[0]} minimap=${d[1]} map button=${d[2]}`);
        const rows = await page.evaluate(() => {
            const skipIds = new Set(['wmMini', 'wmMiniBtn', 'wmMap', 'ttPage', 'ttBlack', 'view', 'editorUI', 'cross', 'stop']), skipCls = ['ph-tc', 'ph-tc-chip', 'ph-tc-swap'];
            const out = [];
            const walk = (e, depth) => {
                for (const [i, c] of [...e.children].entries()) {
                    if (skipIds.has(c.id) || skipCls.some(k => c.classList.contains(k)) || c.tagName === 'STYLE' || c.tagName === 'SCRIPT') continue;
                    const cs = getComputedStyle(c);
                    if (cs.display === 'none' || cs.visibility === 'hidden' || +cs.opacity <= 0.001 || c.hidden) continue;
                    if (cs.position === 'fixed') out.push([+cs.zIndex || 0, out.length, (c.id ? '#' + c.id : 'h' + depth + '.' + i + '.' + c.className) + ' ' + (c.innerText || c.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 60)]);
                    else if (depth < 6) walk(c, depth + 1);
                }
            };
            walk(document.body, 0);
            return out.sort((a, b) => a[0] - b[0] || a[1] - b[1]).map(r => r[2]);
        });
        for (const r of rows) console.log('hud: ' + r);
        await page.screenshot({ path: path.join(out, 'play-hud.png') });
        // the minimap in play, then MAP: the world map, and a drag on it (as main.swift does)
        const save = async (sel, name) => {
            const r = await page.evaluate((s) => { const c = document.querySelector(s); return c && c.width ? [c.toDataURL('image/png'), c.width, c.height] : null; }, sel);
            if (r) { fs.writeFileSync(path.join(out, name + '.png'), Buffer.from(r[0].split(',')[1], 'base64')); console.log(`map: ${name}.png ${r[1]}x${r[2]}`); }
            else console.log(`map: ${name}: nothing drawn`);
        };
        await workersIn();
        await save('#wmMini', 'play-minimap');
        await page.evaluate(() => { const b = document.getElementById('wmMiniBtn'); if (b) b.click(); });
        await step(120);
        await workersIn();
        console.log('map: after MAP display=' + await page.evaluate(() => { const e = document.getElementById('wmMap'); return e ? e.style.display : 'none'; }));
        await save('#wmMap canvas', 'play-map');
        await page.evaluate(() => {
            const big = document.querySelector('#wmMap canvas'); if (!big) return;
            big.setPointerCapture = () => {};   // a made-up pointer cannot be captured (Chrome throws)
            const W = innerWidth / 2, H = innerHeight / 2;
            const ptr = (type, x) => big.dispatchEvent(new PointerEvent(type, { pointerId: 1, clientX: x, clientY: H, pointerType: 'touch', isPrimary: true, button: 0, buttons: type === 'pointerup' ? 0 : 1, bubbles: true }));
            ptr('pointerdown', W); for (let i = 1; i <= 10; i++) ptr('pointermove', W + i * 20); ptr('pointerup', W + 200);
        });
        await step(60);
        await save('#wmMap canvas', 'play-map-drag');
    }
    // what the page is: a whole-page shot and a few facts, for when the canvas shot is empty
    await page.screenshot({ path: path.join(out, 'page.png') });
    const facts = await page.evaluate(() => {
        const c = document.createElement('canvas'), gl = c.getContext('webgl2'), dbg = gl && gl.getExtension('WEBGL_debug_renderer_info');
        return { href: location.href, title: document.title, webgl2: !!gl, renderer: dbg ? gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : null,
                 canvases: [...document.querySelectorAll('canvas')].map(x => `${x.id || '-'} ${x.width}x${x.height}`), PH: typeof window.PH, scripts: document.scripts.length };
    });
    console.log('page:', JSON.stringify(facts));
    // the water meshes' materials (run/main.swift prints the same)
    console.log(await page.evaluate(() => { try { return `scene: reflections=${scene.reflections} sky=${scene.sky && scene.sky.mode} envMap=${scene.envMap ? 'set' : 'none'} fog=${scene.fog.on},${scene.fog.density}`; } catch (e) { return 'scene: ' + e.message; } }));
    console.log(await page.evaluate(() => { try {
        const L = 'lights: ambient=[' + scene.ambient + '] ' + scene.lights.map(l => `${l.type} color=[${l.color}] dir=[${l.dir}] intensity=${l.intensity}`).join('; ');
        const W = scene.meshes.filter(m => m.material && m.material.waveAmp > 0 && !m._inst).map(m => `water mesh: matrix=[${Array.from(m.matrix)}] nor0=[${m.geo.nor[0]},${m.geo.nor[1]},${m.geo.nor[2]}] tiling=${m.tiling}`);
        return [L, ...W].join('\n'); } catch (e) { return 'lights: ' + e.message; } }));
    const waters = await page.evaluate(() => {
        try {
            return scene.meshes.filter(m => m.material && m.material.waveAmp > 0).map(m => {
                const mat = m.material, line = Object.keys(mat).sort().map(k => { const v = mat[k];
                    if (typeof v === 'number' || typeof v === 'boolean' || typeof v === 'string') return `${k}=${v}`;
                    if (Array.isArray(v) || ArrayBuffer.isView(v)) return `${k}=[${Array.from(v).join(',')}]`;
                    return null; }).filter(x => x).join(' ');
                const dm = mat.depthMap; return 'water: ' + line + (dm ? ` depthMap=${dm.x0},${dm.z0},${dm.span}` : '');
            });
        } catch (e) { return ['water: ' + e.message]; }
    });
    for (const w of waters) console.log(w);
    fs.writeFileSync(path.join(out, 'console.txt'), log.join('\n') + '\n');
    console.log('console lines:', log.length);
    await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
