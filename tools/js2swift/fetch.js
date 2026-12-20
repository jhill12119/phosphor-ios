// Fetches the web game's JavaScript into tools/js2swift/src: node fetch.js <units.json>
// A unit's files come from the units file's "source" URL. "creator-inline.js" is the game's big inline script in
// creator.html (the editor, the game loop, the player), which the other scripts depend on.
const fs = require('fs'), path = require('path');
async function main() {
    const unitsPath = process.argv[2], cfg = JSON.parse(fs.readFileSync(unitsPath, 'utf8'));
    const dir = path.dirname(unitsPath), want = new Set();
    for (const u of cfg.units) for (const f of u.program || [u.file]) want.add(f);
    for (const f of want) {
        const name = path.basename(f), out = path.resolve(dir, f);
        let text;
        if (name === 'creator-inline.js') {
            const html = await get(cfg.source + 'creator.html');
            const blocks = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
            text = blocks.sort((a, b) => b.length - a.length)[0];
            if (!text || text.length < 100000) throw new Error('creator.html: the inline game script was not found');
            // the page's body without its scripts: the host builds the page's elements from it
            const bm = html.match(/<body[^>]*>([\s\S]*)<\/body>/i);
            const body = (bm ? bm[1] : '').replace(/<script[\s\S]*?<\/script>/gi, '');
            fs.writeFileSync(path.resolve(dir, 'src/creator-body.html'), body);
            console.log('creator-body.html', body.length);
        } else text = await get(cfg.source + name);
        fs.writeFileSync(out, text);
        console.log(name, text.length);
    }
}
async function get(url) { const r = await fetch(url); if (!r.ok) throw new Error(url + ': ' + r.status); return r.text(); }
main().catch(e => { console.error(e.message); process.exit(1); });
