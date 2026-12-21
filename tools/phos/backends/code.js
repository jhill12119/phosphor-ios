// Printing typed Phos code (fn and on bodies) in each target language: js, swift, glsl, msl.
// A new target is a new entry in LANGS (its spellings) and, where its rules differ, a case below.
//
// How a name prints is decided by what it refers to (set by core/types.js):
//   a local or parameter: its name;  state (var): self.name;  a fixed property: its value;
//   something the kind put in scope: its emit[lang] (a text, or a function of the lang);
//   the declaration's own function: its name in the output (fnName);  another declaration's member: its emit.
'use strict';
const { isVec, isNum } = require('../core/types');

const RESERVED = {
  js: 'break case catch class const continue debugger default delete do else enum export extends false finally for function if import in instanceof new null return super switch this throw true try typeof var void while with yield let static await arguments eval self P'.split(' '),
  swift: 'associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private protocol public rethrows static struct subscript typealias var break case continue default defer do else fallthrough for guard if in repeat return switch where while as Any catch false is nil super self Self throw throws true try Type'.split(' '),
  glsl: 'attribute const uniform varying layout centroid flat smooth break continue do for while switch case default if else in out inout float int void bool true false invariant discard return mat2 mat3 mat4 vec2 vec3 vec4 ivec2 ivec3 ivec4 bvec2 bvec3 bvec4 uint sampler2D struct input output filter sizeof cast namespace using lowp mediump highp precision'.split(' '),
  msl: 'float float2 float3 float4 half int uint bool true false void if else for while do return break continue struct constant device thread threadgroup kernel vertex fragment using namespace metal sampler texture2d auto const static'.split(' '),
};
const mangle = (lang, n) => RESERVED[lang].includes(n) ? n + '_' : n;

function num(lang, v) {
  if (!isFinite(v)) return lang === 'js' ? String(v) : (v > 0 ? '1e30' : '-1e30');
  let s = String(+v.toPrecision(12));
  if ((lang === 'glsl' || lang === 'msl' || lang === 'swift') && !/[.eE]/.test(s)) s += '.0';
  if (s.startsWith('-') && lang !== 'js') s = '(' + s + ')';
  return s;
}

const TYPE = {
  js: () => '',
  swift: (t) => !t ? 'Any' : ({ num: 'Double', bool: 'Bool', text: 'String', vec2: 'SIMD2<Double>', vec3: 'SIMD3<Double>', vec4: 'SIMD4<Double>', color: 'SIMD4<Double>', void: 'Void', any: 'Any', record: '[String: Any]' })[t.name] || (t.name === 'list' ? `[${TYPE.swift(t.of)}]` : 'Any'),
  glsl: (t) => ({ num: 'float', bool: 'bool', vec2: 'vec2', vec3: 'vec3', vec4: 'vec4', color: 'vec4', void: 'void' })[t.name],
  msl: (t) => ({ num: 'float', bool: 'bool', vec2: 'float2', vec3: 'float3', vec4: 'float4', color: 'float4', void: 'void' })[t.name],
};

// builtins: name -> spelling per language (a text: called by that name; a function: prints the call itself)
const B = (js, swift, glsl, msl) => ({ js, swift, glsl, msl });
const same4 = (n) => B(null, 'ph_' + n, n, n);
const BUILTIN = {
  sin: same4('sin'), cos: same4('cos'), tan: same4('tan'), asin: same4('asin'), acos: same4('acos'), atan: same4('atan'),
  sqrt: same4('sqrt'), exp: same4('exp'), log: same4('log'), abs: same4('abs'), floor: same4('floor'), ceil: same4('ceil'),
  round: same4('round'), sign: same4('sign'), fract: same4('fract'), pow: same4('pow'), min: same4('min'), max: same4('max'),
  clamp: same4('clamp'), mix: same4('mix'), step: same4('step'), smoothstep: same4('smoothstep'),
  atan2: B(null, 'atan2', (a) => `atan(${a[0]}, ${a[1]})`, 'atan2'),
  mod: B(null, 'ph_mod', 'mod', 'ph_mod'),
  length: same4('length'), distance: same4('distance'), dot: same4('dot'), cross: same4('cross'), normalize: same4('normalize'),
  vec2: B((a) => vecCall(a, 2), (a) => swiftVec(a, 2), 'vec2', 'float2'),
  vec3: B((a) => vecCall(a, 3), (a) => swiftVec(a, 3), 'vec3', 'float3'),
  vec4: B((a) => vecCall(a, 4), (a) => swiftVec(a, 4), 'vec4', 'float4'),
  rgb: B((a) => `[${a.join(', ')}, 1]`, (a) => `SIMD4<Double>(${a.join(', ')}, 1)`, (a) => `vec4(${a.join(', ')}, 1.0)`, (a) => `float4(${a.join(', ')}, 1.0)`),
  rgba: B((a) => `[${a.join(', ')}]`, (a) => `SIMD4<Double>(${a.join(', ')})`, 'vec4', 'float4'),
  noise: B(null, 'ph_noise', 'ph_noise', 'ph_noise'), fbm: B(null, 'ph_fbm', 'ph_fbm', 'ph_fbm'), hash: B(null, 'ph_hash', null, null),
  len: B((a) => `${a[0]}.length`, (a) => `${a[0]}.count`, null, null),
  text: B((a) => `String(${a[0]})`, (a) => `String(describing: ${a[0]})`, null, null),
  num: B((a) => `Number(${a[0]})`, (a) => `(Double(String(describing: ${a[0]})) ?? .nan)`, null, null),
  print: B('console.log', 'print', null, null),
};
const vecCall = (a, n) => a.length === 1 ? `P.splat(${a[0]}, ${n})` : `P.vec(${n}, ${a.join(', ')})`;
const swiftVec = (a, n) => a.length === 1 ? `SIMD${n}<Double>(repeating: ${a[0]})` : `ph_vec${n}(${a.join(', ')})`;
// JS: scalar math stays Math.*; on vectors it goes through P (the runtime's vector helpers)
const JS_MATH = new Set(['sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'sqrt', 'exp', 'log', 'abs', 'floor', 'ceil', 'round', 'sign', 'pow', 'min', 'max']);

// ctx: { lang, decl, names (a function (e) -> text for names the kind spells itself), fnName(f) }
function printer(ctx) {
  const lang = ctx.lang;
  const ind = (n) => '  '.repeat(n);

  function fn(f, opts = {}) {
    const ps = f.ptys.map(p => mangle(lang, p.name));
    const name = opts.name || f.name;
    const body = stmts(f.body, 1);
    if (lang === 'js') return `function ${name}(${ps.join(', ')}) {\n${body}}`;
    if (lang === 'swift') {
      const sig = f.ptys.map(p => `_ ${mangle(lang, p.name)}: ${TYPE.swift(p.ty)}`).join(', ');
      const r = f.rty && f.rty.name !== 'void' ? ` -> ${TYPE.swift(f.rty)}` : '';
      return `${opts.prefix || ''}func ${name}(${sig})${r} {\n${body}}`;
    }
    const T = TYPE[lang];
    const sig = f.ptys.map(p => `${T(p.ty)} ${mangle(lang, p.name)}`).join(', ');
    return `${T(f.rty || { name: 'void' })} ${name}(${sig}) {\n${body}}`;
  }

  function stmts(list, depth) { return list.map(s => stmt(s, depth)).join(''); }
  function stmt(s, d) {
    const I = ind(d);
    switch (s.n) {
      case 'let': {
        const n = mangle(lang, s.name);
        const v = s.value ? expr(s.value) : (lang === 'js' ? 'undefined' : zero(s.ty));
        if (lang === 'js') return `${I}${s.mutable ? 'let' : 'const'} ${n} = ${v};\n`;
        if (lang === 'swift') return `${I}${s.mutable ? 'var' : 'let'} ${n}: ${TYPE.swift(s.ty)} = ${v}\n`;
        return `${I}${TYPE[lang](s.ty)} ${n} = ${v};\n`;
      }
      case 'assign': {
        const t = expr(s.target), v = expr(s.value);
        const semi = lang === 'swift' ? '' : ';';
        if (lang === 'js' && s.op !== '=' && isVec(s.target.ty)) {
          const f = { '+=': 'add', '-=': 'sub', '*=': 'mul', '/=': 'div' }[s.op];
          return `${I}${t} = P.${f}(${t}, ${v});\n`;
        }
        return `${I}${t} ${s.op} ${v}${semi}\n`;
      }
      case 'if': {
        let out = `${I}if ${paren(expr(s.cond))} {\n${stmts(s.then, d + 1)}${I}}`;
        if (s.else) {
          if (s.else.length === 1 && s.else[0].n === 'if') out += ' else ' + stmt(s.else[0], d).trimStart();
          else out += ` else {\n${stmts(s.else, d + 1)}${I}}\n`;
        } else out += '\n';
        return out;
      }
      case 'while': return `${I}while ${paren(expr(s.cond))} {\n${stmts(s.body, d + 1)}${I}}\n`;
      case 'for': {
        const n = mangle(lang, s.name);
        if (s.range) {
          const a = expr(s.over.from), b = expr(s.over.to);
          if (lang === 'js') return `${I}for (let ${n} = ${a}; ${n} < ${b}; ${n}++) {\n${stmts(s.body, d + 1)}${I}}\n`;
          if (lang === 'swift') return `${I}for ${n} in stride(from: ${a}, to: ${b}, by: 1.0) {\n${stmts(s.body, d + 1)}${I}}\n`;
          return `${I}for (float ${n} = ${a}; ${n} < ${b}; ${n} += 1.0) {\n${stmts(s.body, d + 1)}${I}}\n`;
        }
        const o = expr(s.over);
        if (lang === 'js') {
          if (s.key) return `${I}for (const [${mangle(lang, s.key)}, ${n}] of P.pairs(${o})) {\n${stmts(s.body, d + 1)}${I}}\n`;
          return `${I}for (const ${n} of ${o}) {\n${stmts(s.body, d + 1)}${I}}\n`;
        }
        if (s.key) return `${I}for (${mangle(lang, s.key)}, ${n}) in ${o}.enumerated() {\n${stmts(s.body, d + 1)}${I}}\n`;
        return `${I}for ${n} in ${o} {\n${stmts(s.body, d + 1)}${I}}\n`;
      }
      case 'return': return `${I}return${s.value ? ' ' + expr(s.value) : ''}${lang === 'swift' ? '' : ';'}\n`;
      case 'break': return `${I}break${lang === 'swift' ? '' : ';'}\n`;
      case 'continue': return `${I}continue${lang === 'swift' ? '' : ';'}\n`;
      case 'expr': {
        const v = expr(s.expr);
        if (lang === 'swift' && s.expr.ty && s.expr.ty.name !== 'void' && s.expr.n === 'call') return `${I}_ = ${v}\n`;
        return `${I}${v}${lang === 'swift' ? '' : ';'}\n`;
      }
    }
    throw new Error('printer: statement ' + s.n);
  }
  const paren = (x) => lang === 'swift' ? x : `(${x})`;
  const zero = (t) => {
    if (lang === 'swift') return t && isVec(t) ? `SIMD${t.n}<Double>(repeating: 0)` : t && t.name === 'bool' ? 'false' : t && t.name === 'text' ? '""' : '0.0';
    return t && isVec(t) ? `${TYPE[lang](t)}(0.0)` : t && t.name === 'bool' ? 'false' : '0.0';
  };

  // precedence, to print only the parentheses that are needed
  const PREC = { '||': 1, '&&': 2, '==': 3, '!=': 3, '<': 4, '<=': 4, '>': 4, '>=': 4, '+': 5, '-': 5, '*': 6, '/': 6, '%': 6 };
  function expr(e, outer = 0) {
    switch (e.n) {
      case 'num': return num(lang, e.v);
      case 'bool': return String(e.v);
      case 'none': return lang === 'swift' ? 'nil' : lang === 'js' ? 'null' : '0.0';
      case 'str': return JSON.stringify(e.v);
      case 'color': {
        const c = e.v.map(x => num(lang, +x.toFixed(4)));
        if (lang === 'js') return `[${c.join(', ')}]`;
        if (lang === 'swift') return `SIMD4<Double>(${c.join(', ')})`;
        return `${TYPE[lang]({ name: 'vec4' })}(${c.join(', ')})`;
      }
      case 'tmpl': {
        if (lang === 'js') return '`' + e.parts.map(p => typeof p === 'string' ? p.replace(/[`\\$]/g, '\\$&') : '${' + expr(p) + '}').join('') + '`';
        return '"' + e.parts.map(p => typeof p === 'string' ? JSON.stringify(p).slice(1, -1) : `\\(ph_text(${expr(p)}))`).join('') + '"';
      }
      case 'list': {
        const items = e.items.map(x => expr(x));
        if (e.vec && lang !== 'js') return lang === 'swift' ? `SIMD${items.length}<Double>(${items.join(', ')})` : `${TYPE[lang](e.ty)}(${items.join(', ')})`;
        return `[${items.join(', ')}]`;
      }
      case 'record': {
        if (lang === 'js') return `{ ${e.fields.map(f => `${JSON.stringify(f.name)}: ${expr(f.value)}`).join(', ')} }`;
        return `[${e.fields.map(f => `${JSON.stringify(f.name)}: ${expr(f.value)}`).join(', ')}] as [String: Any]`;
      }
      case 'id': return name(e);
      case 'member': {
        if (e.swizzle) {
          const o = expr(e.obj, 9);
          if (lang === 'js') return e.swizzle.length === 1 ? `${o}[${e.swizzle[0]}]` : `[${e.swizzle.map(i => `${o}[${i}]`).join(', ')}]`;
          if (lang === 'swift') return e.swizzle.length === 1 ? `${o}[${e.swizzle[0]}]` : `SIMD${e.swizzle.length}<Double>(${e.swizzle.map(i => `${o}[${i}]`).join(', ')})`;
          return `${o}.${e.name}`;
        }
        if (e.declMember) { const em = e.declMember.member.emit; if (em) return typeof em === 'function' ? em(lang) : em[lang]; }
        if (ctx.member) { const m = ctx.member(e, lang, expr); if (m !== undefined) return m; }
        const o = expr(e.obj, 9);
        if (e.name === 'length' && lang === 'swift') return `${o}.count`;
        return `${o}.${e.name}`;
      }
      case 'index': {
        const o = expr(e.obj, 9), i = expr(e.index);
        if (lang === 'swift') return `${o}[Int(${i})]`;
        if (lang === 'glsl' || lang === 'msl') return `${o}[int(${i})]`;
        return `${o}[${i}]`;
      }
      case 'un': {
        const v = expr(e.e, 7);
        if (lang === 'js' && e.op === '-' && isVec(e.ty)) return `P.neg(${v})`;
        return `${e.op}${v}`;
      }
      case 'bin': {
        const p = PREC[e.op];
        if (lang === 'js' && (isVec(e.l.ty) || isVec(e.r.ty)) && '+-*/'.includes(e.op)) {
          const f = { '+': 'add', '-': 'sub', '*': 'mul', '/': 'div' }[e.op];
          return `P.${f}(${expr(e.l)}, ${expr(e.r)})`;
        }
        if (e.op === '%' && lang !== 'js') return `ph_mod(${expr(e.l)}, ${expr(e.r)})`;
        let op = e.op;
        if (lang === 'js' && op === '==') op = '===';
        if (lang === 'js' && op === '!=') op = '!==';
        // Swift: a number times a vector needs the vector second or first, both work with SIMD; GLSL/MSL the same
        const s = `${expr(e.l, p)} ${op} ${expr(e.r, p + 1)}`;
        return p < outer ? `(${s})` : s;
      }
      case 'cond': {
        const s = `${expr(e.cond, 1)} ? ${expr(e.then, 1)} : ${expr(e.else, 1)}`;
        return outer > 0 ? `(${s})` : s;
      }
      case 'range': return lang === 'js' ? `P.range(${expr(e.from)}, ${expr(e.to)})` : `Array(stride(from: ${expr(e.from)}, to: ${expr(e.to)}, by: 1.0))`;
      case 'lambda': {
        const ps = e.params.map(p => mangle(lang, p.name));
        if (lang === 'js') return e.short ? `((${ps.join(', ')}) => ${expr(e.body[0].value)})` : `((${ps.join(', ')}) => {\n${stmts(e.body, 2)}})`;
        return `{ ${ps.length ? ps.join(', ') + ' in ' : ''}${e.short ? expr(e.body[0].value) : '\n' + stmts(e.body, 2)} }`;
      }
      case 'call': {
        const args = e.args.map(a => expr(a.value));
        if (e.builtin) return builtin(e, args);
        if (ctx.call) { const c = ctx.call(e, args, lang, expr); if (c !== undefined) return c; }
        return `${expr(e.fn, 9)}(${args.join(', ')})`;
      }
    }
    throw new Error('printer: expression ' + e.n);
  }

  function builtin(e, args) {
    const name = e.builtin, sp = BUILTIN[name] && BUILTIN[name][lang];
    const vec = e.args.some(a => isVec(a.value.ty));
    if (lang === 'js' && sp == null) {
      if (name === 'atan2') return `Math.atan2(${args.join(', ')})`;
      if (!vec && JS_MATH.has(name)) return `Math.${name}(${args.join(', ')})`;
      return `P.${name}(${args.join(', ')})`;
    }
    if (sp == null) throw new Error(`${name} has no ${lang} spelling`);
    if (typeof sp === 'function') return sp(args);
    return `${sp}(${args.join(', ')})`;
  }

  function name(e) {
    const r = e.ref || {};
    if (ctx.names) { const n = ctx.names(e, lang); if (n !== undefined) return n; }
    if (r.emit) return typeof r.emit === 'function' ? r.emit(lang) : r.emit[lang];
    if (r.constValue !== undefined) return constText(r.constValue);
    if (r.state) return `self.${mangle(lang, e.name)}`;
    if (r.fn && r.own && ctx.fnName) return ctx.fnName(e.name);
    if (r.decl) return r.decl.name;
    return mangle(lang, e.name);
  }
  function constText(v) {
    if (typeof v === 'number') return num(lang, v);
    if (typeof v === 'string') return JSON.stringify(v);
    if (typeof v === 'boolean') return String(v);
    if (Array.isArray(v) && v.every(x => typeof x === 'number') && v.length >= 2 && v.length <= 4) {
      const c = v.map(x => num(lang, x));
      if (lang === 'js') return `[${c.join(', ')}]`;
      if (lang === 'swift') return `SIMD${v.length}<Double>(${c.join(', ')})`;
      return `${TYPE[lang]({ name: 'vec' + v.length })}(${c.join(', ')})`;
    }
    return lang === 'js' ? JSON.stringify(v) : `ph_json(${JSON.stringify(JSON.stringify(v))})`;
  }

  return { fn, stmts, stmt, expr, constText };
}

module.exports = { printer, num, TYPE, mangle, BUILTIN };
