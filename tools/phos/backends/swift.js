// The Swift target. Each kind with a swift emitter is written natively into PhosOut.swift (worlds, maps, threads,
// models as data, shaders as Metal); the others go into phos-via-js.js, which joins the game's program for
// tools/js2swift to translate, the same way the rest of the game reaches the app today. As kinds get native
// emitters, their declarations move from the second file to the first; nothing else changes.
'use strict';
const jsTarget = require('./js');

function build(prog, sources) {
  const native = [], viaJS = [], report = [];
  for (const d of prog.all) {
    if (d.shadowedBy && d.def.kind === d.shadowedBy.def.kind) continue;
    const e = d.def.emit && d.def.emit.swift;
    if (e) { native.push(`// ${d.kind} ${d.name} (${d.file}:${d.loc.line})\n${e(d, prog)}`); report.push(`swift: ${d.kind} ${d.name}: native`); }
    else { viaJS.push(d); report.push(`swift: ${d.kind} ${d.name}: through JS (js2swift) for now`); }
  }
  const head = `// Made by tools/phos from ${sources.map(s => s.name).join(', ')}. Don't edit: edit those and run phos again.\n// Needs PhosRuntime.swift (tools/phos/runtime).\nimport Foundation\n\n`;
  const files = { 'PhosOut.swift': head + native.join('\n') };
  // each shader also as its own Metal file (each has its own copy of the noise helpers), for the Metal compiler
  for (const d of prog.all) if (d.kind === 'shader') files[`shader-${d.name}.metal`] = `// Made by tools/phos from ${d.file}. Don't edit.\n#include <metal_stdlib>\nusing namespace metal;\n\n${d.def.msl(d)}`;
  if (viaJS.length) {
    // the JS of just these, with the runtime calls the same as on the web
    const sub = Object.assign({}, prog, { all: viaJS });
    files['phos-via-js.js'] = jsTarget.build(sub, sources).files['phos-out.js'];
  }
  return { files, report };
}

module.exports = { build };
