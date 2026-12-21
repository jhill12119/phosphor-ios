#!/usr/bin/env node
// phos: the Phos compiler.
//   node tools/phos/phos.js build <file.phos | folder>... [--target js,swift] [--out dir]
//   node tools/phos/phos.js check <file.phos | folder>...       (errors only, no output)
//   node tools/phos/phos.js kinds                                (what the language has, from kinds/)
'use strict';
const fs = require('fs');
const path = require('path');
const { compile, load } = require('./core/compile');

function main(argv) {
  const cmd = argv[0];
  const opt = { target: 'js', out: 'phos-out' };
  const inputs = [];
  for (let i = 1; i < argv.length; i++) {
    if (argv[i] === '--target') opt.target = argv[++i];
    else if (argv[i] === '--out') opt.out = argv[++i];
    else inputs.push(argv[i]);
  }
  if (cmd === 'kinds') {
    for (const k of Object.values(require('./kinds'))) console.log(`${k.kind.padEnd(8)} ${k.about}${k.emit.swift ? '' : '  [swift: through JS for now]'}`);
    return 0;
  }
  if ((cmd !== 'build' && cmd !== 'check') || !inputs.length) {
    console.error('usage: phos build <file.phos | folder>... [--target js,swift] [--out dir]\n       phos check <file.phos | folder>...\n       phos kinds');
    return 2;
  }
  const targets = cmd === 'check' ? [] : opt.target.split(',');
  let res;
  try { res = compile(load(inputs), targets); }
  catch (e) { if (e.loc) { console.error(e.message); return 1; } throw e; }
  if (cmd === 'check') { console.log(`ok: ${res.prog.all.length} declarations`); return 0; }
  for (const t of targets) {
    const dir = targets.length > 1 ? path.join(opt.out, t) : opt.out;
    fs.mkdirSync(dir, { recursive: true });
    for (const [name, text] of Object.entries(res.out[t].files)) { fs.writeFileSync(path.join(dir, name), text); console.log(`wrote ${path.join(dir, name)}`); }
    for (const line of res.out[t].report) console.log(line);
  }
  return 0;
}

if (require.main === module) process.exitCode = main(process.argv.slice(2));
module.exports = { main };
