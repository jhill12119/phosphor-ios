// world Name { seed, size, sea, fn height(x: num, z: num) -> num { }, fn biome(...) ... }: world generation.
// Its functions are pure (they read only their arguments, the world's fixed values and other pure functions), so
// they can run on any thread: a map draws from them in a worker, the terrain asks for heights on its threads.
'use strict';
const { PhosError } = require('../core/lex');
const { T, fromAst } = require('../core/types');
const { printer, mangle } = require('../backends/code');

// a kind made of fixed values and pure functions (world, map): others reach them as Name.value, Name.fn(...)
function pureKind(kind, about, props, required = []) {
  return {
    kind, about,
    schema: { props, fns: true },
    pureFns: true,
    members(d) {
      for (const [k, p] of Object.entries(d.props)) if (typeof p.value === 'number' || typeof p.value === 'string')
        d.members.set(k, { ty: p.ty, emit: { js: JSON.stringify(p.value), swift: `${d.name}.${mangle('swift', k)}` } });
      for (const f of d.fns) {
        // another declaration may call it before it is typed: its parameter and return types are its own
        const ptys = f.params.map(p => ({ name: p.name, ty: p.type ? fromAst(p.type) : T.any }));
        d.members.set(f.name, { ty: T.fn(ptys, f.ret ? fromAst(f.ret) : T.any), emit: { js: `${d.name}$${f.name}`, swift: `${d.name}.${mangle('swift', f.name)}` } });
      }
    },
    check(d) {
      for (const r of required) if (!d.fns.some(f => f.name === r)) throw new PhosError(`${kind} ${d.name} needs fn ${r}`, d.loc);
      for (const f of d.fns) if (!f.ret) throw new PhosError(`${d.name}.${f.name}: a ${kind}'s functions say what they return (-> num)`, f.loc);
    },
  };
}

function pureJS(d) {
  const pr = printer({ lang: 'js', decl: d, fnName: (n) => `${d.name}$${n}` });
  return d.fns.map(f => pr.fn(f, { name: `${d.name}$${f.name}` })).join('\n') + '\n';
}
function pureSwift(d, extra = '') {
  const pr = printer({ lang: 'swift', decl: d, fnName: (n) => mangle('swift', n) });
  const consts = Object.entries(d.props).filter(([, p]) => typeof p.value === 'number').map(([k, p]) => `  static let ${mangle('swift', k)}: Double = ${pr.constText(p.value)}\n`).join('');
  const fns = d.fns.map(f => '  ' + pr.fn(f, { prefix: 'static ', name: mangle('swift', f.name) }).split('\n').join('\n  ')).join('\n');
  return `enum ${d.name} {\n${consts}${fns}\n${extra}}\n`;
}
const fixed = (d) => Object.fromEntries(Object.entries(d.props).filter(([, v]) => v.value !== undefined && !v.ref).map(([k, v]) => [k, v.value]));

const world = pureKind('world', 'world generation: its seed, size, sea level and pure functions (height, biome ...)', {
  seed: { ty: 'num', default: 1 },
  size: { ty: 'num', default: 4000, about: 'meters across' },
  sea: { ty: 'num', default: 0, about: 'the sea level, meters' },
}, ['height']);
world.emit = {
  js(d) {
    return pureJS(d) + `P.define('world', ${JSON.stringify(d.name)}, Object.assign(${JSON.stringify(fixed(d))}, { fns: { ${d.fns.map(f => `${f.name}: ${d.name}$${f.name}`).join(', ')} } }));\n`;
  },
  swift(d) { return pureSwift(d); },
};
world.pure = true;

module.exports = world;
module.exports.pureKind = pureKind;
module.exports.pureJS = pureJS;
module.exports.pureSwift = pureSwift;
module.exports.fixed = fixed;
