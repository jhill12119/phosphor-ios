// model Name { part name: shape(...) ... }: a model, made of parts. A vehicle or object uses it by name, or has
// its own model { } block. The parts are plain data; the runtime builds meshes from them.
'use strict';
const { modelSchema, partsOf, js } = require('./common');

module.exports = {
  kind: 'model',
  about: 'a 3D model made of parts (box, sphere, cylinder, cone, plane, mesh), each with a color, place and turn',
  sharesName: true,                       // vehicle Rowboat may use model Rowboat
  schema: modelSchema,
  check(d, prog) { d.parts = partsOf(d, prog); },
  emit: {
    js(d) { return `P.define('model', ${js(d.name)}, { parts: ${js(d.parts)} });\n`; },
    swift(d) {
      // plain data: native in Swift already
      // in PhosPart's own order (Swift's memberwise arguments go in order)
      const parts = d.parts.map(p => `    PhosPart(${PART_ORDER.filter(k => k in p).map(k => `${k}: ${swiftValue(p[k])}`).join(', ')})`).join(',\n');
      return `let model_${d.name} = PhosModel(name: ${js(d.name)}, parts: [\n${parts}\n])\n`;
    },
  },
};
const PART_ORDER = ['name', 'shape', 'size', 'r', 'h', 'url', 'color', 'at', 'turn', 'scale', 'glow', 'unlit', 'shader', 'custom', 'metallic', 'roughness', 'opacity'];
function swiftValue(v) {
  if (typeof v === 'string') return JSON.stringify(v);
  if (typeof v === 'boolean') return String(v);
  if (typeof v === 'number') return String(v);
  if (Array.isArray(v)) return `[${v.join(', ')}]`;
  return 'nil';
}
module.exports.swiftValue = swiftValue;
