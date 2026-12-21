// The JS target: one file, phos-out.js, that the game loads after runtime/phos-rt.js. Every declaration becomes a
// P.define(kind, name, {...}) call on the runtime (window.phos); the pure functions (worlds, maps) are also kept as
// text so the runtime can start worker threads with them.
'use strict';

function build(prog, sources) {
  const parts = [], pure = [];
  for (const d of prog.all) {
    if (d.shadowedBy && d.def.kind === d.shadowedBy.def.kind) continue;
    const e = d.def.emit && d.def.emit.js;
    if (!e) throw new Error(`${d.kind} has no JS output`);
    const text = e(d, prog);
    parts.push(`// ${d.kind} ${d.name} (${d.file}:${d.loc.line})\n${text}`);
    if (d.def.pure) pure.push(require('../kinds/world').pureJS(d));
  }
  const head = `// Made by tools/phos from ${sources.map(s => s.name).join(', ')}. Don't edit: edit those and run phos again.\n`;
  const body = `(function (P) {\n'use strict';\nif (!P) throw new Error('phos-out.js needs phos-rt.js loaded first');\n\n` +
    parts.join('\n') +
    `\n// the pure functions, for worker threads\nP.pureSource(${JSON.stringify(pure.join('\n'))});\nP.ready();\n})(typeof window !== 'undefined' ? window.phos : globalThis.phos);\n`;
  return { files: { 'phos-out.js': head + body }, report: [`js: ${prog.all.length} declarations`] };
}

module.exports = { build };
