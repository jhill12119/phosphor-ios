// Pieces several kinds share: the interactions map, model parts, and turning fixed values into output text.
'use strict';
const { PhosError } = require('../core/lex');
const { T } = require('../core/types');
const { constValue } = require('../core/check');

// ---- the interactions map: interact { action: input | input | ... }
// inputs: key("KeyE"), button("BOARD") (an on-screen button), stick("move.y") (a touch stick's axis, -1..1),
//         axis(key("KeyA"), key("KeyD")) (two inputs as -1..1), tap() (tapping the thing), near(3m) (coming close)
const INPUTS = {
  key: { args: ['text'], about: 'a keyboard key, by its code (KeyE, ArrowUp, Space)' },
  button: { args: ['text'], about: 'an on-screen button with this label' },
  stick: { args: ['text'], about: 'a touch stick axis: move.x, move.y, look.x, look.y' },
  axis: { args: ['input', 'input'], about: 'two inputs as one axis: the first -1, the second +1' },
  tap: { args: [], about: 'tapping or clicking the thing' },
  near: { args: ['num'], about: 'the player coming within this distance' },
};
function readInput(e, err) {
  if (e.n !== 'call' || e.fn.n !== 'id' || !INPUTS[e.fn.name]) throw err(`an input is one of ${Object.keys(INPUTS).map(k => k + '(...)').join(', ')}`, e);
  const spec = INPUTS[e.fn.name];
  if (e.args.length !== spec.args.length) throw err(`${e.fn.name} takes ${spec.args.length} argument${spec.args.length === 1 ? '' : 's'} (${spec.about})`, e);
  const args = e.args.map((a, i) => {
    if (spec.args[i] === 'input') return readInput(a.value, err);
    const v = constValue(a.value);
    if (spec.args[i] === 'text' && typeof v !== 'string') throw err(`${e.fn.name} takes a text ("...")`, a.value);
    if (spec.args[i] === 'num' && typeof v !== 'number') throw err(`${e.fn.name} takes a number`, a.value);
    return v;
  });
  return { type: e.fn.name, args };
}
function interactBlock(b, m, decl) {
  const err = (msg, n) => new PhosError(msg, n.loc);
  b.actions = [];
  for (const x of m.body) {
    if (x.n !== 'prop' || x.tag) throw err('an interact block lists actions: name: input | input', x);
    const alts = [];
    const flat = (e) => { if (e.n === 'bin' && e.op === '|') { flat(e.l); flat(e.r); } else alts.push(readInput(e, err)); };
    flat(x.value);
    if (b.actions.some(a => a.name === x.name)) throw err(`the action ${x.name} is given twice`, x);
    b.actions.push({ name: x.name, inputs: alts, loc: x.loc });
  }
  decl.extraEvents = decl.extraEvents || {};
  for (const a of b.actions) decl.extraEvents[a.name] = [['value', 'num']];
}
// what code sees of the actions: input.row is 0..1 (a key, button) or -1..1 (a stick, an axis)
function inputScope(decl) {
  const ia = decl.blocks.interact;
  const f = {}; if (ia) for (const a of ia.actions) f[a.name] = T.num;
  return T.obj(f, 'input');
}

// ---- model parts: part name: shape(args)
const SHAPES = {
  box: { size: 'vec3' },
  sphere: { r: 'num' },
  cylinder: { r: 'num', h: 'num' },
  cone: { r: 'num', h: 'num' },
  plane: { size: 'vec2' },
  mesh: { url: 'text' },
};
const PART_COMMON = { color: 'color', at: 'vec3', turn: 'vec3', scale: 'vec3', glow: 'num', unlit: 'bool', shader: 'shader', custom: 'vec4', metallic: 'num', roughness: 'num', opacity: 'num' };
const partSpec = {
  ty: 'expr', about: 'a shape: box(size:), sphere(r:), cylinder(r:, h:), cone(r:, h:), plane(size:), mesh(url:)',
  check(out, err) {
    const e = out.expr;
    if (e.n !== 'call' || e.fn.n !== 'id' || !SHAPES[e.fn.name]) throw err(`a part is one of ${Object.keys(SHAPES).map(s => s + '(...)').join(', ')}`);
    const shape = e.fn.name, want = Object.assign({}, SHAPES[shape], PART_COMMON), part = { shape };
    for (const a of e.args) {
      if (!a.name) throw err(`a part's values are named (${Object.keys(SHAPES[shape]).concat('color', 'at').map(k => k + ':').join(' ')})`);
      const ty = want[a.name];
      if (!ty) throw err(`a ${shape} has no ${a.name} (it has: ${Object.keys(want).join(', ')})`);
      if (ty === 'shader') { if (a.value.n !== 'id') throw err('shader: the name of a shader'); part.shader = a.value.name; continue; }
      const v = constValue(a.value);
      const n = { vec2: 2, vec3: 3, vec4: 4, color: 4 }[ty];
      if (n && !(Array.isArray(v) && v.length === n && v.every(x => typeof x === 'number'))) throw err(`${a.name} is a ${ty}`);
      if (ty === 'num' && typeof v !== 'number') throw err(`${a.name} is a number`);
      if (ty === 'bool' && typeof v !== 'boolean') throw err(`${a.name} is true or false`);
      if (ty === 'text' && typeof v !== 'string') throw err(`${a.name} is a text`);
      part[a.name] = v;
    }
    for (const k of Object.keys(SHAPES[shape])) if (!(k in part)) throw err(`a ${shape} needs ${k}:`);
    out.part = part;
  },
};
const modelSchema = { named: { part: partSpec } };
// the model's parts as plain data, with each shader checked to exist
function partsOf(block, prog) {
  return (block.named.part || []).map(p => {
    const part = Object.assign({ name: p.name }, p.value.part);
    if (part.shader && !prog.find(part.shader, 'shader')) throw new PhosError(`no shader called ${part.shader}`, p.node.loc);
    return part;
  });
}

// JSON for the output, keeping it readable
const js = (v) => JSON.stringify(v);

module.exports = { INPUTS, interactBlock, inputScope, SHAPES, partSpec, modelSchema, partsOf, js };
