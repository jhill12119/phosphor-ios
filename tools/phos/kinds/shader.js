// shader Name { uniform custom: vec4, fn shade(base: vec3, n: vec3, v: vec3, l: vec3, lit: vec3, uv: vec2, time: num) -> vec3 }
// GPU code: how a surface is colored. Written once; printed as GLSL for the web engine (its material's customFS:
// the engine calls shade() with the surface color, normal, view and light directions, the lit color, uv, time and
// the material's custom numbers) and as Metal (MSL) for the app. Other functions in the block are helpers it calls.
'use strict';
const { PhosError } = require('../core/lex');
const { T, fromAst } = require('../core/types');
const { printer } = require('../backends/code');

// the engine's hook, in order: what shade() is given
const SHADE = [['base', 'vec3'], ['n', 'vec3'], ['v', 'vec3'], ['l', 'vec3'], ['lit', 'vec3'], ['uv', 'vec2'], ['time', 'num']];
// what each engine passes beyond those (the web engine: uCustom, the material's custom: [4 numbers])
const UNIFORMS = { custom: 'vec4' };

const GLSL_PRELUDE = `float ph_mod(float a, float b) { return mod(a, b); }
float ph_hash(vec2 p, float s) { return fract(sin(dot(p, vec2(127.1, 311.7)) + s * 17.13) * 43758.5453); }
float ph_noise(float x, float z, float s) {
  vec2 p = vec2(x, z), i = floor(p), f = fract(p), u = f * f * (3.0 - 2.0 * f);
  return mix(mix(ph_hash(i, s), ph_hash(i + vec2(1.0, 0.0), s), u.x), mix(ph_hash(i + vec2(0.0, 1.0), s), ph_hash(i + vec2(1.0, 1.0), s), u.x), u.y);
}
float ph_fbm(float x, float z, float oct, float s) {
  float a = 0.5, t = 0.0, n = 0.0;
  for (float k = 0.0; k < 8.0; k += 1.0) { if (k >= oct) break; t += a * ph_noise(x, z, s + k); n += a; x *= 2.0; z *= 2.0; a *= 0.5; }
  return t / n;
}
`;
const MSL_PRELUDE = GLSL_PRELUDE
  .replace('return mod(a, b);', 'return a - b * floor(a / b);')
  .replace(/\bvec2\b/g, 'float2');

module.exports = {
  kind: 'shader',
  about: 'GPU code: a surface\'s color, as GLSL (web) and Metal (app)',
  shader: true,
  schema: {
    named: { uniform: { ty: 'expr', about: 'a value the engine gives every pixel: custom: vec4 (the material\'s 4 numbers)' } },
    fns: true,
  },
  check(d) {
    const sh = d.fns.find(f => f.name === 'shade');
    if (!sh) throw new PhosError(`shader ${d.name} needs fn shade(${SHADE.map(([n, t]) => n + ': ' + t).join(', ')}) -> vec3`, d.loc);
    if (sh.params.length !== SHADE.length || sh.params.some((p, i) => !p.type || fromAst(p.type).name !== fromAst({ name: SHADE[i][1], args: [] }).name))
      throw new PhosError(`shade takes (${SHADE.map(([n, t]) => n + ': ' + t).join(', ')}): the names are yours, the types and order are the engine's`, sh.loc);
    if (!sh.ret || fromAst(sh.ret).name !== 'vec3') throw new PhosError('shade returns a vec3 (the color)', sh.loc);
    d.uniforms = [];
    for (const u of d.named.uniform || []) {
      const e = u.value.expr;
      if (!UNIFORMS[u.name]) throw new PhosError(`the engine gives a shader only: ${Object.keys(UNIFORMS).join(', ')} (more uniforms are a planned addition)`, u.node.loc);
      if (e.n !== 'id' || e.name !== UNIFORMS[u.name]) throw new PhosError(`uniform ${u.name} is a ${UNIFORMS[u.name]}`, u.node.loc);
      d.uniforms.push(u.name);
    }
  },
  scope(d, prog, scope) {
    for (const u of d.uniforms) scope.set(u, { ty: T[UNIFORMS[u]], mutable: false, emit: { glsl: u, msl: u } });
  },
  emit: {
    js(d) { return `P.define('shader', ${JSON.stringify(d.name)}, { glsl: ${JSON.stringify(glsl(d))} });\n`; },
    swift(d) { return `let shader_${d.name}_msl = """\n${msl(d)}"""\n`; },
  },
  glsl, msl,
};

// helpers first (in the order written), shade last with the engine's extra parameters appended
function gpu(d, lang) {
  const pr = printer({ lang, decl: d, fnName: (n) => n });
  const helpers = d.fns.filter(f => f.name !== 'shade').map(f => pr.fn(f)).join('\n');
  const sh = d.fns.find(f => f.name === 'shade');
  let text = pr.fn(sh);
  const extra = Object.keys(UNIFORMS).map(u => `${lang === 'glsl' ? 'vec4' : 'float4'} ${d.uniforms.includes(u) ? u : 'ph_' + u}`).join(', ');
  text = text.replace(/\) \{\n/, `, ${extra}) {\n`);
  return (lang === 'glsl' ? GLSL_PRELUDE : MSL_PRELUDE) + (helpers ? helpers + '\n' : '') + text + '\n';
}
function glsl(d) { return gpu(d, 'glsl'); }
function msl(d) { return gpu(d, 'msl'); }
