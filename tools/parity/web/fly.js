// JUST FLY end to end in a real browser (WebKit, Safari's engine, or Chromium) on the dev site: the game opened with
// Van's project as tools/parity/web/shoot.js does (no clock shim: real time), PLAY, then what the plane picker's PLAY
// runs (ttGo 'Getting the plane ready' with ttFly). Each second: the black screen, the bar's step and fill, the plane.
// Run it before a build.js change goes live on the dev site (web players share that file): BUILD_JS=<the changed
// build.js> serves that file in place of the site's. Exit 0 flying, 1 not.
//   npm install playwright-core@1.59.1 (its browsers: npx playwright install webkit)
//   BUILD_JS=/path/to/build.js node tools/parity/web/fly.js webkit a330 /tmp/out
// Only the A330 (plane7) and the Giant (plane13) are looked up in window.owBuild for now.
const fs = require('fs'), path = require('path');
const pw = require('playwright-core');
const [engine = 'webkit', kind = 'a330', outDir = '.'] = process.argv.slice(2);
const REPO = path.resolve(__dirname, '../../..');
const islander = JSON.parse(fs.readFileSync(path.join(REPO, 'tools/js2swift/islander-project.json'), 'utf8'));
const URL0 = 'https://dev.aqua-studios.com/editor/3-world/creator.html?pid=' + islander._pid;
(async () => {
    const browser = await pw[engine].launch(engine === 'chromium' ? { headless: true, args: ['--enable-precise-memory-info'] } : { headless: true });
    const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
    const errs = [];
    page.on('pageerror', e => errs.push('pageerror: ' + String(e.message || e).slice(0, 200)));
    page.on('console', m => { const t = m.text(); if (m.type() === 'error') errs.push('console: ' + t.slice(0, 200)); if (/^TITLE /.test(t)) console.log('game: ' + t); });
    await page.addInitScript((p) => {
        if (location.pathname.endsWith('creator.html')) {
            const reg = JSON.parse(localStorage.getItem('ph_projects') || '{}');
            reg[p._pid] = { name: p.name, updated: Date.now(), stages: p.stages.length, objects: p.stages.reduce((n, s) => n + s.objects.length, 0), data: p };
            localStorage.setItem('ph_projects', JSON.stringify(reg)); localStorage.setItem('ph3_project', p._pid);
        }
    }, islander);
    const prog = require(path.join(REPO, 'tools/js2swift/program.json'));
    const have = new Set(prog.units.flatMap(u => u.program || [u.file]).map(f => path.basename(f)));
    if (process.env.LIVE === '1') have.add('rmlive.js');   // LIVE: the web's own (the app's is native, so it is not in the program)
    const html = await (await fetch(URL0.replace(/\?.*$/, ''))).text();
    const inl = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)], big = inl.reduce((a, b) => b[1].length > a[1].length ? b : a);
    const page0 = html.replace(/<script>([\s\S]*?)<\/script>/g, (m) => m === big[0] ? m : '<script></script>');
    await page.route('**/*', r => {
        const q = r.request(), u = new URL(q.url());
        if (q.method() !== 'GET') return r.fulfill({ status: 204, body: '' });
        if (process.env.BUILD_JS && u.pathname === '/editor/3-world/build.js') return r.fulfill({ status: 200, contentType: 'text/javascript', body: fs.readFileSync(process.env.BUILD_JS, 'utf8') });
        if (q.resourceType() === 'document' && u.pathname === '/editor/3-world/creator.html') return r.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: page0 });
        if (q.resourceType() === 'script' && u.pathname.startsWith('/editor/3-world/') && !have.has(path.basename(u.pathname))) return r.fulfill({ status: 200, contentType: 'text/javascript', body: '' });
        return r.continue();
    });
    const t0 = Date.now(), sec = () => ((Date.now() - t0) / 1000).toFixed(1);
    await page.goto(URL0, { waitUntil: 'load', timeout: 180000 });
    console.log(`${sec()} s: loaded (${engine})`);
    await page.evaluate(() => startPlay());
    await page.waitForTimeout(8000);
    // as a player: JUST FLY on the title page, the plane's card, its first livery, PLAY
    const click = async (what, fn, arg) => {
        for (let i = 0; i < 40; i++) {
            const r = await page.evaluate(fn, arg);
            if (r) { console.log(`${sec()} s: clicked ${what}: ${r}`); await page.waitForTimeout(3500); return true; }
            await page.waitForTimeout(500);
        }
        console.log(`${sec()} s: no ${what}: ` + await page.evaluate(() => [...document.querySelectorAll('#ttPage [data-pg] > *, #ttPage figure, #ttPage button')].map(e => e.textContent.trim().slice(0, 30)).join(' | ')));
        return false;
    };
    const ok1 = await click('JUST FLY', () => { const b = document.querySelector('#ttPage [data-fly]'); if (!b || getComputedStyle(b).display === 'none') return null; b.click(); return b.textContent.trim(); });
    const ok2 = ok1 && await click('the plane', (k) => {
        const names = { a330: /A330/i, a321: /A321/i, b744: /747/ }, g = document.querySelector('#ttPage [data-pg]'); if (!g) return null;
        const c = [...g.children].find(e => (names[k] || new RegExp(k, 'i')).test(e.textContent)); if (!c) return null; c.click(); return c.textContent.trim().slice(0, 40);
    }, kind);
    const ok3 = ok2 && await click('a livery', () => {
        const g = document.querySelector('#ttPage [data-pg]'), d = document.querySelector('#ttPage [data-pd]');
        if (d && d.style.display === 'block') return 'details shown';
        const c = g && g.children[0]; if (!c || /liveries/.test(c.textContent)) return null; c.click(); return c.textContent.trim().slice(0, 40);
    });
    const ok4 = ok3 && await click('PLAY', () => { const b = document.querySelector('#ttPage [data-pplay]'); if (!b || getComputedStyle(b).display === 'none') return null; b.click(); return b.textContent.trim(); });
    if (!ok4) { await page.screenshot({ path: path.join(outDir, `fly-${engine}-menu.png`) }); console.log('RESULT ' + engine + ': could not reach PLAY'); for (const e of [...new Set(errs)].slice(0, 12)) console.log(e); await browser.close(); process.exitCode = 1; return; }
    const tf = Date.now(); let last = '', ok = false, sawBlack = false;
    for (let i = 0; i < 300; i++) {
        await page.waitForTimeout(1000);
        const s = await page.evaluate((k) => {
            const bl = document.getElementById('ttBlack'), st = document.getElementById('ttStep'), f = document.getElementById('ttFill');
            const W = window.owBuild && window.owBuild[{ a330: 'plane7', giant: 'plane13' }[k] || ''], L = W ? W.list() : [], mine = L.filter(P => P.tf), seat = W ? W.seat() : null;
            return { black: bl ? bl.style.display : 'none', op: bl ? getComputedStyle(bl).opacity : '', line: bl && bl.querySelector('span') ? bl.querySelector('span').textContent : '',
                     step: st ? st.textContent : '', fill: f ? f.style.width : '', inBlack: !!(f && bl && bl.contains(f)), planes: L.length, mine: mine.length,
                     made: mine.length ? !!mine[0].M : false, seated: !!(seat && seat.P && seat.P.tf), busy: false };
        }, kind);
        if (s.black === 'block') sawBlack = true;
        const line = `black ${s.black} ${(+s.op).toFixed(2)} "${s.line}" step "${s.step}" ${s.fill}${s.inBlack ? '' : ' (bar not in the black screen)'} planes ${s.planes} ours ${s.mine} drawn ${s.made} seated ${s.seated}`;
        if (line !== last) { console.log(`${((Date.now() - tf) / 1000).toFixed(0)} s after JUST FLY: ${line}`); last = line; }
        if (sawBlack && s.black === 'none' && !s.busy) { ok = s.mine > 0 && s.made; break; }
    }
    await page.screenshot({ path: path.join(outDir, `fly-${engine}.png`) });
    console.log(`RESULT ${engine}: ${ok ? 'FLYING: black screen gone, our plane in the list and drawn' : 'NOT FLYING'} after ${((Date.now() - tf) / 1000).toFixed(0)} s`);
    for (const e of [...new Set(errs)].slice(0, 12)) console.log(e);
    // LIVE=1: once seated, high graphics on, then LIVE (rmlive.js), a few seconds of its frames, and what it says
    let liveOk = true;
    if (ok && process.env.LIVE === '1') {
        const before = errs.length;
        const hq = await page.evaluate(() => { const b = document.querySelector('[data-hq1]'); if (b) b.click(); return !!b; });
        let st = null;
        for (let i = 0; i < 30; i++) {          // the sky picture loads before high graphics draws
            await page.waitForTimeout(500);
            st = await page.evaluate(() => ({ on: !!(window.owHQ && window.owHQ.on), env: !!(window.owHQ && window.owHQ.env) }));
            if (st.on && st.env) break;
        }
        await page.evaluate(() => { const L = window.owLive; if (L) { L.on = true; L.err = ''; L.lastT = 0; L.ema = 16; } });
        const why = await page.evaluate(() => window.owLive ? '' : `no owLive: engine ${typeof engine}, gl ${typeof engine !== 'undefined' && engine.gl ? (engine.gl.constructor && engine.gl.constructor.name) : 'none'}, owHQ ${!!window.owHQ}, rmlive script ${!!document.querySelector('script[src*="rmlive"]')}, same hq ${typeof engine !== 'undefined' && engine.hq === window.owHQ}, page ${location.pathname}${location.search.slice(0, 40)}, load ${(performance.getEntriesByType('navigation')[0] || {}).type}`);
        if (why) console.log('LIVE: ' + why);
        const t0 = Date.now(); let s = null;
        for (let i = 0; i < 8; i++) {
            await page.waitForTimeout(1000);
            s = await page.evaluate(() => { const L = window.owLive || {}; return { on: !!L.on, err: L.err || '', fps: Math.round(L.fps || 0), si: L.si }; });
            console.log(`LIVE ${((Date.now() - t0) / 1000).toFixed(0)} s: on ${s.on} fps ${s.fps} scale step ${s.si}${s.err ? ' error: ' + s.err : ''}`);
            if (s.err) break;
        }
        await page.screenshot({ path: path.join(outDir, `fly-${engine}-live.png`) });
        const fresh = [...new Set(errs.slice(before))];
        liveOk = !!(s && s.on && !s.err && fresh.filter(e => !/Pointer lock/.test(e)).length === 0);
        console.log(`RESULT LIVE ${engine}: ${liveOk ? 'ON, no errors' : 'FAILED'} (high graphics ${hq ? 'switched' : 'switch not found'}, on ${st && st.on}, sky ${st && st.env})`);
        for (const e of fresh.slice(0, 12)) console.log('  since LIVE: ' + e);
    }
    // HELD=1: the plane's doors shut, the cities keep only their painted boxes and their ground (build.js cityHeld); a door open, they load again
    let heldOk = true;
    if (ok && process.env.HELD === '1') {
        const before = errs.length;
        const kinds = () => page.evaluate(() => { const n = {}; for (const [k, e] of owBuild.city.meshes()) if (e) { const c = k.split('|').pop()[0]; n[c] = (n[c] || 0) + 1; } return n; });
        const door = (v) => page.evaluate((v) => { for (const m of Object.values(owBuild)) { const q = m && typeof m.seat === 'function' && m.seat(); if (q && q.P) { q.P.door = v; q.P.doorWant = v; return true; } } return false; }, v);
        await page.waitForTimeout(8000); const k0 = await kinds(), shut = await door(0); await page.waitForTimeout(4000);
        const k1 = await kinds(); await page.evaluate(() => { if (window.owLive) owLive.on = false; const c = owBuild.city.near()[0]; if (c) { const dx = c.x - (player.pos[0] + terr.origin[0]), dz = c.z - (player.pos[2] + terr.origin[1]); player.yaw = Math.atan2(-dx, -dz); player.pitch = -0.05; } }); await page.waitForTimeout(3000); await page.screenshot({ path: path.join(outDir, `fly-${engine}-held.png`) }); console.log('HELD: ' + await page.evaluate(() => owBuild.city.mem())); await door(1); await page.waitForTimeout(8000);
        const k2 = await kinds(), fresh = errs.slice(before);
        const only = (k) => Object.keys(k).every(c => c === 't' || c === 'f'), n = (k) => Object.values(k).reduce((a, b) => a + b, 0);
        heldOk = shut && only(k1) && !only(k2) && fresh.length === 0;
        console.log(`HELD: door open ${JSON.stringify(k0)}; shut ${JSON.stringify(k1)}; open again ${JSON.stringify(k2)}`);
        console.log(`RESULT HELD ${engine}: ${heldOk ? 'boxes only while shut, the city back once open, no errors' : 'FAILED'} (seated ${shut}, meshes ${n(k0)} -> ${n(k1)} -> ${n(k2)})`);
        for (const e of fresh.slice(0, 12)) console.log('  since HELD: ' + e);
    }
    // MEMWALK=1: seated, the door shut, the plane carried along x at 300 m (MEMWALK_KM, default 14 km, 250 m/s); every 4 s the
    // GPU geometry by who made it (the caller of PH.Mesh.fromGeometry), the terrain's, the cities', and the JS heap (chromium)
    if (ok && process.env.MEMWALK === '1') {
        await page.evaluate(() => {
            const f0 = PH.Mesh.fromGeometry;
            PH.Mesh.fromGeometry = function (g, m) { if (g && !g._who) { const st = (new Error().stack || '').split('\n').map(l => (l.match(/at ([\w$.]+) /) || l.match(/^([\w$.]+)@/) || [])[1]).filter(Boolean).filter(n => !/fromGeometry/.test(n)); g._who = st.slice(0, 2).join('<') || '?'; } return f0.call(this, g, m); };
            window.__memwalk = () => {
                const by = {}, bytes = (g) => { let n = 0; for (const k in g) { const v = g[k]; if (v && v.byteLength && ArrayBuffer.isView(v)) n += v.byteLength; } return n; };
                const tset = new Set(); try { for (const m of terrMeshes.values()) tset.add(m.geo); } catch (_) {}
                const cset = new Set(); for (const [, e] of owBuild.city.meshes()) if (e) for (const f of ['m', 'n', 'b', 'gl', 'd', 'L']) if (e[f]) for (const q of [].concat(e[f])) if (q && q.geo) cset.add(q.geo);
                let tot = 0;
                for (const g of engine._vaoCache.keys()) { const b = bytes(g); tot += b; const w = tset.has(g) ? 'terrain' : cset.has(g) ? 'city:' + (g._who || '?') : (g._who || 'untagged'); by[w] = (by[w] || 0) + b; }
                const top = Object.entries(by).sort((a, b) => b[1] - a[1]).slice(0, 8).map(([k, v]) => k + ' ' + (v / 1048576).toFixed(1));
                const pm = performance.memory;
                return { geos: engine._vaoCache.size, mb: +(tot / 1048576).toFixed(1), heap: pm ? +(pm.usedJSHeapSize / 1048576).toFixed(0) : null, terrNodes: terr && terr.nodes.size, floor: terr && terr.floor, cities: owBuild.city.near().length, cityMeshes: owBuild.city.meshes().size, top };
            };
        });
        const km = +(process.env.MEMWALK_KM || 14), t0w = Date.now();
        const P0 = await page.evaluate(() => { for (const m of Object.values(owBuild)) { const q = m && typeof m.seat === 'function' && m.seat(); if (q && q.P) { const P = q.P; P.door = 0; P.doorWant = 0; window.__wp = { P, x: P.x, z: P.z, y: P.y }; return [P.x, P.z]; } } return null; });
        console.log('MEMWALK: start ' + JSON.stringify(P0) + ' ' + JSON.stringify(await page.evaluate(() => __memwalk())));
        for (let t = 0; t * 250 / 1000 < km; t += 4) {
            await page.evaluate((d) => { const w = __wp, P = w.P; clearInterval(w.iv); const x0 = w.x, t1 = performance.now();
                w.iv = setInterval(() => { const s = d + (performance.now() - t1) / 1000 * 250; P.x = x0 + s; P.z = w.z; P.y = w.y + 300; P.onG = false; P.V = 0; P.door = 0; P.doorWant = 0; }, 30); }, t * 250);
            await page.waitForTimeout(4000);
            console.log(`MEMWALK ${t * 250 / 1000 + 1} km: ` + JSON.stringify(await page.evaluate(() => __memwalk())));
        }
        console.log(`MEMWALK done in ${((Date.now() - t0w) / 1000).toFixed(0)} s; errors since: ` + errs.slice(-5).join(' | '));
    }
    await browser.close();
    process.exitCode = ok && liveOk && heldOk ? 0 : 1;
})().catch(e => { console.log('script failed: ' + e.message); process.exit(2); });
