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
            // the page's elements that have an id (tag and attributes), so the host makes the right element for each
            const dom = {};
            for (const m of html.matchAll(/<([a-zA-Z][\w-]*)\s([^>]*\bid="([^"]+)"[^>]*)>/g)) {
                const attrs = {};
                for (const a of m[2].matchAll(/([\w-:]+)(?:="([^"]*)")?/g)) attrs[a[1]] = a[2] === undefined ? '' : a[2];
                dom[m[3]] = { tag: m[1].toLowerCase(), attrs };
            }
            fs.writeFileSync(path.resolve(dir, 'src/creator-dom.json'), JSON.stringify(dom));
            console.log('creator-dom.json', Object.keys(dom).length);
        } else text = await get(cfg.source + name);
        fs.writeFileSync(out, text);
        console.log(name, text.length);
    }
}
async function get(url) { const r = await fetch(url); if (!r.ok) throw new Error(url + ': ' + r.status); return r.text(); }
main().catch(e => { console.error(e.message); process.exit(1); });
