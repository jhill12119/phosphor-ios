// Phos types, and the typing of code (fn and on bodies). Every expression gets .ty; the backends print from it
// (a vec3 + vec3 is an add call in JS, a + in GLSL, Metal and Swift).
//
// Types: num, bool, text, vec2, vec3, vec4, color (a vec4: r g b a), list<T>, record, any, void, fn.
'use strict';
const { PhosError } = require('./lex');

const T = {
  num: { name: 'num' }, bool: { name: 'bool' }, text: { name: 'text' }, any: { name: 'any' }, void: { name: 'void' },
  vec2: { name: 'vec2', n: 2 }, vec3: { name: 'vec3', n: 3 }, vec4: { name: 'vec4', n: 4 }, color: { name: 'color', n: 4 },
  record: { name: 'record' },
  list: (of) => ({ name: 'list', of: of || T.any }),
  fn: (params, ret) => ({ name: 'fn', params, ret }),
  ref: (kind, decl) => ({ name: 'ref', kind, decl }),          // a declaration (Isle, Rowboat), its members reachable
  obj: (fields, label) => ({ name: 'obj', fields, label }),    // a set of named fields a kind provides (input, physics)
};
const VEC = [null, null, T.vec2, T.vec3, T.vec4];
const isVec = (t) => t && t.n >= 2;
const isNum = (t) => t && t.name === 'num';
const isAny = (t) => !t || t.name === 'any';
const show = (t) => !t ? 'any' : t.name === 'list' ? `list<${show(t.of)}>` : t.name === 'ref' ? `${t.kind} ${t.decl.name}` : t.name === 'obj' ? (t.label || 'record') : t.name;
const same = (a, b) => isAny(a) || isAny(b) || a.name === b.name || (isVec(a) && isVec(b) && a.n === b.n) || (a.name === 'list' && b.name === 'list');

function fromAst(t) {
  if (!t) return null;
  switch (t.name) {
    case 'num': case 'int': case 'float': return T.num;
    case 'bool': return T.bool;
    case 'text': case 'string': return T.text;
    case 'vec2': return T.vec2; case 'vec3': return T.vec3; case 'vec4': return T.vec4;
    case 'color': return T.color;
    case 'list': return T.list(fromAst(t.args[0]));
    case 'any': return T.any;
    case 'void': return T.void;
    case 'record': return T.record;
  }
  throw new PhosError(`no type ${t.name} (num, bool, text, vec2, vec3, vec4, color, list<T>, record, any)`, t.loc);
}

// ---- the builtins: name -> (arg types) -> return type. Every backend spells each one (backends/*).
const numOrVec = (a) => a[0] || T.num;
const BUILTINS = {
  // scalar math (and per component on a vector, as GLSL does)
  sin: numOrVec, cos: numOrVec, tan: numOrVec, asin: numOrVec, acos: numOrVec, atan: numOrVec, sqrt: numOrVec,
  exp: numOrVec, log: numOrVec, abs: numOrVec, floor: numOrVec, ceil: numOrVec, round: numOrVec, sign: numOrVec, fract: numOrVec,
  atan2: () => T.num, pow: numOrVec, mod: numOrVec,
  min: numOrVec, max: numOrVec, clamp: numOrVec,
  mix: (a) => isVec(a[0]) ? a[0] : isVec(a[1]) ? a[1] : T.num, step: (a) => a[1] || T.num, smoothstep: (a) => a[2] || T.num,
  // vectors
  length: () => T.num, distance: () => T.num, dot: () => T.num, cross: () => T.vec3, normalize: (a) => a[0] || T.vec3,
  vec2: () => T.vec2, vec3: () => T.vec3, vec4: () => T.vec4, rgb: () => T.color, rgba: () => T.color,
  // noise, from a seed (the same numbers on every target)
  noise: () => T.num, fbm: () => T.num, hash: () => T.num,
  // lists and text
  len: () => T.num, text: () => T.text, num: () => T.num, print: () => T.void,
};
const SHADER_ONLY = new Set([]);
const NOT_IN_SHADER = new Set(['len', 'text', 'num', 'print', 'hash']);

// ---- typing one body of code.
// ctx: { scope: Map(name -> type), fns: Map(name -> fn type) (the declaration's own), decls (all, by name),
//        shader: bool, ret: type of the function's return (or null: inferred), where: 'the fn height' }
function typeBody(body, ctx) {
  const scopes = [new Map()];
  const look = (name) => {
    for (let i = scopes.length - 1; i >= 0; i--) if (scopes[i].has(name)) return scopes[i].get(name);
    if (ctx.scope.has(name)) return ctx.scope.get(name);
    return null;
  };
  const err = (m, node) => new PhosError(m, node.loc);
  let retSeen = null;

  function stmts(list) { scopes.push(new Map()); for (const s of list) stmt(s); scopes.pop(); }
  function stmt(s) {
    switch (s.n) {
      case 'let': {
        if (scopes[scopes.length - 1].has(s.name)) throw err(`${s.name} is already declared here`, s);
        let t = s.type ? fromAst(s.type) : null;
        if (s.value) { const vt = expr(s.value, t); if (t && !same(t, vt)) throw err(`${s.name} is a ${show(t)}, given a ${show(vt)}`, s); t = t || vt; }
        s.ty = t || T.any;
        scopes[scopes.length - 1].set(s.name, { ty: s.ty, mutable: s.mutable, local: true });
        return;
      }
      case 'assign': {
        const tt = expr(s.target);
        const root = rootName(s.target), v = root && look(root);
        if (s.target.n === 'id' && v && v.mutable === false) throw err(`${root} can't be changed (it's a let)`, s);
        const vt = expr(s.value, tt);
        if (s.op === '=' && !same(tt, vt)) throw err(`can't set a ${show(tt)} to a ${show(vt)}`, s);
        if (s.op !== '=' && !(isNum(tt) || isVec(tt) || isAny(tt) || (s.op === '+=' && tt.name === 'text'))) throw err(`${s.op} needs a number or vector`, s);
        return;
      }
      case 'if': cond(s.cond); stmts(s.then); if (s.else) stmts(s.else); return;
      case 'while': cond(s.cond); stmts(s.body); return;
      case 'for': {
        let it, kt = T.num;
        if (s.over.n === 'range') { expr(s.over.from, T.num); expr(s.over.to, T.num); it = T.num; s.range = true; }
        else {
          const ot = expr(s.over);
          if (ot.name === 'list') it = ot.of; else if (isAny(ot) || ot.name === 'obj' || ot.name === 'record') { it = T.any; kt = T.any; } else throw err(`can't go through a ${show(ot)}`, s);
        }
        if (ctx.shader && !s.range) throw err('a shader can only loop over a range (for i in 0..8)', s);
        scopes.push(new Map([[s.name, { ty: it, mutable: false, local: true }]]));
        if (s.key) scopes[scopes.length - 1].set(s.key, { ty: kt, mutable: false, local: true });
        s.itemTy = it;
        stmts(s.body); scopes.pop(); return;
      }
      case 'return': {
        const t = s.value ? expr(s.value, ctx.ret) : T.void;
        if (ctx.ret && s.value && !same(ctx.ret, t) && !(ctx.ret.name === 'color' && isVec(t))) throw err(`returns a ${show(t)}; the function returns a ${show(ctx.ret)}`, s);
        retSeen = retSeen || t; return;
      }
      case 'break': case 'continue': return;
      case 'expr': expr(s.expr); return;
    }
    throw err(`unknown statement ${s.n}`, s);
  }
  function cond(e) { const t = expr(e); if (!isAny(t) && t.name !== 'bool') throw err(`a condition is true or false, not a ${show(t)}`, e); }
  function rootName(e) { while (e.n === 'member' || e.n === 'index') e = e.obj; return e.n === 'id' ? e.name : null; }

  function expr(e, want) { const t = expr1(e, want); e.ty = t; return t; }
  function expr1(e, want) {
    switch (e.n) {
      case 'num': return T.num;
      case 'str': if (ctx.shader) throw err('no text in a shader', e); return T.text;
      case 'bool': return T.bool;
      case 'none': return T.any;
      case 'color': return T.color;
      case 'tmpl': for (const p of e.parts) if (typeof p !== 'string') expr(p); if (ctx.shader) throw err('no text in a shader', e); return T.text;
      case 'list': {
        const ts = e.items.map(x => expr(x));
        if (ts.length >= 2 && ts.length <= 4 && ts.every(isNum) && !(want && want.name === 'list')) { e.vec = true; return VEC[ts.length]; }
        if (ctx.shader) throw err('a shader has no lists; use vec2(...), vec3(...) or vec4(...)', e);
        return T.list(ts[0] || T.any);
      }
      case 'record': {
        if (ctx.shader) throw err('a shader has no records', e);
        const f = {}; for (const x of e.fields) f[x.name] = expr(x.value); return T.obj(f);
      }
      case 'id': {
        const v = look(e.name);
        if (v) { e.ref = v; return v.ty; }
        if (ctx.fns && ctx.fns.has(e.name)) { e.ref = { fn: true, own: true }; return ctx.fns.get(e.name); }
        if (ctx.decls && ctx.decls.has(e.name)) { const d = ctx.decls.get(e.name); e.ref = { decl: d }; return T.ref(d.kind, d); }
        if (BUILTINS[e.name]) { e.ref = { builtin: true }; return T.fn(null, T.any); }
        throw err(`no ${e.name} here${ctx.where ? ' (in ' + ctx.where + ')' : ''}`, e);
      }
      case 'member': {
        const ot = expr(e.obj);
        if (isVec(ot)) {
          const sw = e.name;
          if (!/^[xyzw]{1,4}$|^[rgba]{1,4}$/.test(sw)) throw err(`a ${show(ot)} has x, y, z${ot.n > 3 ? ', w' : ''} (or r, g, b, a)`, e);
          const idx = [...sw].map(c => 'xyzwrgba'.indexOf(c) % 4);
          if (idx.some(i => i >= ot.n)) throw err(`a ${show(ot)} has no .${sw}`, e);
          e.swizzle = idx;
          return idx.length === 1 ? T.num : VEC[idx.length];
        }
        if (ot.name === 'ref') {
          const m = ot.decl.members && ot.decl.members.get(e.name);
          if (!m) throw err(`${ot.decl.name} has no ${e.name}`, e);
          e.declMember = { decl: ot.decl, member: m };
          return m.ty;
        }
        if (ot.name === 'obj') {
          if (!(e.name in ot.fields)) { if (ot.open) return T.any; throw err(`${ot.label || 'this'} has no ${e.name} (it has ${Object.keys(ot.fields).join(', ')})`, e); }
          return ot.fields[e.name];
        }
        if (ot.name === 'list' && e.name === 'length') return T.num;
        if (ot.name === 'text' && e.name === 'length') return T.num;
        if (ctx.shader) throw err(`a ${show(ot)} has no .${e.name}`, e);
        return T.any;
      }
      case 'index': {
        const ot = expr(e.obj); expr(e.index);
        if (isVec(ot)) return T.num;
        if (ot.name === 'list') return ot.of;
        return T.any;
      }
      case 'un': {
        const t = expr(e.e);
        if (e.op === '!') { if (!isAny(t) && t.name !== 'bool') throw err(`! needs true or false, not a ${show(t)}`, e); return T.bool; }
        if (!(isNum(t) || isVec(t) || isAny(t))) throw err(`- needs a number or vector, not a ${show(t)}`, e);
        return t;
      }
      case 'bin': {
        if (e.op === '|') {
          // alternatives: only in an interactions map (checked by its kind), never in code
          throw err('| joins the inputs of an action (in interact { }); in code use ||', e);
        }
        const a = expr(e.l), b = expr(e.r);
        if (['&&', '||'].includes(e.op)) { for (const [t, x] of [[a, e.l], [b, e.r]]) if (!isAny(t) && t.name !== 'bool') throw err(`${e.op} needs true or false, not a ${show(t)}`, x); return T.bool; }
        if (['==', '!='].includes(e.op)) { if (!same(a, b) && !(isNum(a) && isNum(b))) throw err(`comparing a ${show(a)} to a ${show(b)}`, e); return T.bool; }
        if (['<', '<=', '>', '>='].includes(e.op)) { for (const [t, x] of [[a, e.l], [b, e.r]]) if (!isAny(t) && !isNum(t)) throw err(`${e.op} compares numbers, not a ${show(t)}`, x); return T.bool; }
        if (e.op === '+' && (a.name === 'text' || b.name === 'text')) { if (ctx.shader) throw err('no text in a shader', e); return T.text; }
        if (isAny(a) || isAny(b)) return isAny(a) ? (isVec(b) ? b : T.any) : (isVec(a) ? a : T.any);
        if (isNum(a) && isNum(b)) return T.num;
        if (isVec(a) && isVec(b)) { if (a.n !== b.n) throw err(`${e.op} on a ${show(a)} and a ${show(b)}`, e); return a.name === 'color' ? a : b; }
        if (isVec(a) && isNum(b)) return a;
        if (isNum(a) && isVec(b)) { if (e.op === '-' || e.op === '/') e.numVec = true; return b; }
        throw err(`${e.op} on a ${show(a)} and a ${show(b)}`, e);
      }
      case 'cond': { cond(e.cond); const a = expr(e.then, want), b = expr(e.else, want); if (!same(a, b)) throw err(`the two sides of ? : are a ${show(a)} and a ${show(b)}`, e); return isAny(a) ? b : a; }
      case 'range': expr(e.from); expr(e.to); return T.list(T.num);
      case 'lambda': {
        if (ctx.shader) throw err('a shader has no functions as values', e);
        const inner = new Map(); for (const p of e.params) inner.set(p.name, { ty: p.type ? fromAst(p.type) : T.any, mutable: false, local: true });
        scopes.push(inner); const saveRet = retSeen; retSeen = null;
        for (const s of e.body) stmt(s);
        const r = retSeen || T.void; retSeen = saveRet; scopes.pop();
        return T.fn(e.params, r);
      }
      case 'call': {
        const args = e.args.map(a => expr(a.value));
        // a builtin, by name, unless something closer has that name
        if (e.fn.n === 'id' && !look(e.fn.name) && !(ctx.fns && ctx.fns.has(e.fn.name)) && BUILTINS[e.fn.name]) {
          if (ctx.shader && NOT_IN_SHADER.has(e.fn.name)) throw err(`${e.fn.name} is not available in a shader`, e);
          e.builtin = e.fn.name; e.fn.ty = T.any;
          return BUILTINS[e.fn.name](args);
        }
        const ft = expr(e.fn);
        if (ft.name === 'fn') {
          if (ft.params && ft.params.length && !ft.variadic) {
            const need = ft.params.filter(p => p.def === undefined && !p.optional).length;
            if (args.length < need || args.length > ft.params.length) throw err(`${calleeName(e.fn)} takes ${ft.params.length} argument${ft.params.length === 1 ? '' : 's'}, given ${args.length}`, e);
            ft.params.forEach((p, i) => { if (i < args.length && p.ty && !same(p.ty, args[i]) && !(p.ty.name === 'color' && isVec(args[i]))) throw err(`${calleeName(e.fn)}: ${p.name} is a ${show(p.ty)}, given a ${show(args[i])}`, e.args[i].value); });
          }
          return ft.ret || T.any;
        }
        if (isAny(ft)) return T.any;
        throw err(`a ${show(ft)} can't be called`, e);
      }
    }
    throw err(`unknown expression ${e.n}`, e);
  }
  const calleeName = (f) => f.n === 'id' ? f.name : f.n === 'member' ? f.name : 'this';

  for (const s of body) stmt(s);
  return retSeen || T.void;
}

module.exports = { T, VEC, isVec, isNum, isAny, show, same, fromAst, typeBody, BUILTINS, NOT_IN_SHADER };
