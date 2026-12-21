// Phos compiling: source files -> checked program -> each target's output.
//
// Targets (backends/): js (the web game; complete) and swift (the app; each kind's native Swift where it has one,
// the rest through its JS, which tools/js2swift translates with the game). A target is a module exporting
// build(prog) -> { files: { name: text }, report: [lines] }.
'use strict';
const fs = require('fs');
const path = require('path');
const { parse } = require('./parse');
const { checkProgram } = require('./check');

const TARGETS = {
  js: () => require('../backends/js'),
  swift: () => require('../backends/swift'),
};

function load(paths) {
  const files = [];
  for (const p of paths) {
    const st = fs.statSync(p);
    const list = st.isDirectory() ? fs.readdirSync(p).filter(f => f.endsWith('.phos')).sort().map(f => path.join(p, f)) : [p];
    for (const f of list) files.push({ name: f, text: fs.readFileSync(f, 'utf8') });
  }
  return files;
}

// sources: [{ name, text }]
function compile(sources, targets = ['js'], kinds = require('../kinds')) {
  const asts = sources.map(s => parse(s.text, s.name));
  const prog = checkProgram(asts, kinds);
  const out = {};
  for (const t of targets) {
    if (!TARGETS[t]) throw new Error(`no target ${t} (there are: ${Object.keys(TARGETS).join(', ')})`);
    out[t] = TARGETS[t]().build(prog, sources);
  }
  return { prog, out };
}

module.exports = { compile, load, TARGETS };
