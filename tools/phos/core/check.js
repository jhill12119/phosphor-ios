// Phos checking: each declaration against its kind's schema (kinds/*.js), then every body of code typed.
//
// A kind's schema says what may appear in its block:
//   props:  { name: spec }           name: value          spec: { ty, required, const, enum, default, about }
//   named:  { tag: spec }            tag name: value      (seat driver: [...], part hull: box(...)); many allowed
//   blocks: { tag: schema | fn }     tag [name] { ... }   a nested schema, or a function(block, decl, prog) the kind checks
//   vars, fns: true                  var x = ..., fn f(...) { }
//   events: { name: [[param, type]] }  on name(...) { }   (a kind may add more: an interact block's actions)
// A spec's ty is a type name (num, vec3, color, text, bool, any), 'ref:<kind>' (another declaration by name),
// 'list' or 'expr' (any value; the kind reads it).
'use strict';
const { PhosError } = require('./lex');
const { T, fromAst, typeBody, show, same, isVec, isNum } = require('./types');

// the value of an expression made only of constants (numbers, texts, colors, lists, records, - + * /), or undefined
function constValue(e) {
  switch (e.n) {
    case 'num': case 'str': case 'bool': return e.v;
    case 'color': return e.v.slice();
    case 'none': return null;
    case 'list': { const a = e.items.map(constValue); return a.includes(undefined) ? undefined : a; }
    case 'record': { const o = {}; for (const f of e.fields) { const v = constValue(f.value); if (v === undefined) return undefined; o[f.name] = v; } return o; }
    case 'un': { const v = constValue(e.e); if (typeof v === 'number') return e.op === '-' ? -v : undefined; if (typeof v === 'boolean' && e.op === '!') return !v; return undefined; }
    case 'bin': {
      const a = constValue(e.l), b = constValue(e.r);
      if (typeof a !== 'number' || typeof b !== 'number') return undefined;
      return { '+': a + b, '-': a - b, '*': a * b, '/': a / b, '%': a % b }[e.op];
    }
  }
  return undefined;
}
const constType = (v) => typeof v === 'number' ? T.num : typeof v === 'string' ? T.text : typeof v === 'boolean' ? T.bool
  : Array.isArray(v) && v.length >= 2 && v.length <= 4 && v.every(x => typeof x === 'number') ? [null, null, T.vec2, T.vec3, T.vec4][v.length] : T.any;

function checkProgram(files, kinds) {
  const decls = new Map();               // name -> decl (a name is one declaration, whatever its kind)
  for (const f of files) for (const d of f.decls) {
    const k = kinds[d.kind];
    if (!k) throw new PhosError(`no kind of declaration called ${d.kind} (there are: ${Object.keys(kinds).sort().join(', ')})`, d.loc);
    const prev = decls.get(d.name);
    // a model and the vehicle that uses it may share a name; anything else may not
    if (prev && !(k.sharesName || kinds[prev.kind].sharesName)) throw new PhosError(`${d.name} is already a ${prev.kind} (${prev.loc.file}:${prev.loc.line})`, d.loc);
    d.def = k;
    d.file = f.file;
    if (prev && kinds[prev.kind].sharesName) { d.shadows = prev; decls.set(d.name, d); prev.shadowedBy = d; }
    else decls.set(d.name, d);
  }
  const prog = { files, decls, kinds, all: files.flatMap(f => f.decls) };
  prog.byKind = (kind) => prog.all.filter(d => d.kind === kind);
  prog.find = (name, kind) => { let d = decls.get(name); while (d && kind && d.kind !== kind) d = d.shadows; return d; };
  // 1. members against the schemas
  for (const d of prog.all) gather(d, d.def.schema, d.body, d, prog);
  // 2. what each declaration shows to others (Isle.height, Isle.sea), then the kind's own checks
  for (const d of prog.all) { d.members = new Map(); if (d.def.members) d.def.members(d, prog); }
  for (const d of prog.all) if (d.def.check) d.def.check(d, prog);
  // 3. code
  for (const d of prog.all) typeCode(d, prog);
  for (const d of prog.all) if (d.def.typeExtra) d.def.typeExtra(d, prog);
  return prog;
}

// read a block's members into the declaration (or nested block) object `into`
function gather(into, schema, body, decl, prog) {
  into.props = {}; into.named = {}; into.blocks = {}; into.vars = []; into.fns = []; into.ons = [];
  const err = (m, n) => new PhosError(m, n.loc);
  const where = into === decl ? `a ${decl.kind}` : `${into.tag}`;
  for (const m of body) {
    if (m.n === 'prop' && !m.tag) {
      const spec = (schema.props && schema.props[m.name]) || schema.open;
      if (!spec) throw err(`${where} has no ${m.name}${schema.props ? ' (it has: ' + Object.keys(schema.props).join(', ') + ')' : ''}`, m);
      if (m.name in into.props) throw err(`${m.name} is set twice`, m);
      into.props[m.name] = checkValue(m.value, spec, m.name, decl, prog);
      continue;
    }
    if (m.n === 'prop') {
      const spec = schema.named && schema.named[m.tag];
      if (!spec) throw err(`${where} has no ${m.tag}s${schema.named ? ' (it has: ' + Object.keys(schema.named).join(', ') + ')' : ''}`, m);
      (into.named[m.tag] = into.named[m.tag] || []);
      if (into.named[m.tag].some(x => x.name === m.name)) throw err(`two ${m.tag}s called ${m.name}`, m);
      into.named[m.tag].push({ name: m.name, value: checkValue(m.value, spec, `${m.tag} ${m.name}`, decl, prog), node: m });
      continue;
    }
    if (m.n === 'block') {
      const sub = schema.blocks && schema.blocks[m.tag];
      if (!sub) throw err(`${where} has no ${m.tag} block${schema.blocks ? ' (it has: ' + Object.keys(schema.blocks).join(', ') + ')' : ''}`, m);
      const b = { tag: m.tag, name: m.name, args: m.args, loc: m.loc, node: m };
      if (typeof sub === 'function') sub(b, m, decl, prog);
      else gather(b, sub, m.body, decl, prog);
      const many = typeof sub === 'object' && sub.many;
      if (many) (into.blocks[m.tag] = into.blocks[m.tag] || []).push(b);
      else { if (into.blocks[m.tag]) throw err(`${m.tag} is given twice`, m); into.blocks[m.tag] = b; }
      continue;
    }
    if (m.n === 'var') {
      if (!schema.vars) throw err(`${where} has no state (var)`, m);
      into.vars.push(m); continue;
    }
    if (m.n === 'fn') {
      if (!schema.fns) throw err(`${where} has no functions`, m);
      into.fns.push(m); continue;
    }
    if (m.n === 'on') { into.ons.push(m); continue; }
    throw err(`unexpected ${m.n}`, m);
  }
  for (const [k, spec] of Object.entries(schema.props || {})) {
    if (!(k in into.props)) {
      if (spec.required) throw new PhosError(`${where} ${decl.name} needs ${k}${spec.about ? ' (' + spec.about + ')' : ''}`, (into.loc || decl.loc));
      if (spec.default !== undefined) into.props[k] = { value: spec.default, ty: constType(spec.default), dflt: true };
    }
  }
}

// a property's value: { expr, value (when constant), ty, ref (a declaration) }
function checkValue(e, spec, name, decl, prog) {
  const err = (m) => new PhosError(`${name}: ${m}`, e.loc);
  const out = { expr: e, loc: e.loc };
  const ty = spec.ty || 'any';
  if (ty.startsWith('ref:')) {
    const kind = ty.slice(4);
    if (e.n !== 'id') throw err(`the name of a ${kind}`);
    const d = prog.find(e.name, kind);
    if (!d) throw err(`no ${kind} called ${e.name}`);
    out.ref = d; out.ty = T.ref(kind, d); return out;
  }
  if (ty === 'expr') { out.value = constValue(e); if (spec.check) spec.check(out, err); return out; }
  const v = constValue(e);
  if (spec.enum) {
    const w = e.n === 'id' ? e.name : v;
    if (!spec.enum.includes(w)) throw err(`one of ${spec.enum.join(', ')}`);
    out.value = w; out.ty = T.text; return out;
  }
  if (spec.const !== false && v === undefined && ty !== 'any') throw err(`a fixed value (a number, text, color or list of them)`);
  out.value = v;
  out.ty = constType(v);
  const want = ty === 'color' ? T.color : ty === 'vec2' ? T.vec2 : ty === 'vec3' ? T.vec3 : ty === 'vec4' ? T.vec4 : ty === 'num' ? T.num : ty === 'text' ? T.text : ty === 'bool' ? T.bool : null;
  if (want && v !== undefined) {
    if (want === T.color && e.n === 'color') { out.ty = T.color; return out; }
    if (!same(want, out.ty) || (isVec(want) && (!Array.isArray(v) || v.length !== want.n))) throw err(`a ${show(want)}, given ${JSON.stringify(v)}`);
    out.ty = want;
  }
  if (spec.check) spec.check(out, err);
  return out;
}

// every fn and on body of a declaration (and of its nested blocks), typed in the scope its kind gives
function typeCode(d, prog) {
  const k = d.def;
  const scope = new Map();
  // the declaration's own fixed properties are in scope by name (size, seed in a world)
  for (const [name, p] of Object.entries(d.props || {})) if (p.value !== undefined && !(k.hideProps || []).includes(name)) scope.set(name, { ty: p.ty || constType(p.value), mutable: false, constValue: p.value, prop: true });
  for (const v of d.vars) {
    const vt = v.type ? fromAst(v.type) : null;
    let t = vt;
    if (v.value) {
      const cv = constValue(v.value);
      t = t || (cv !== undefined ? constType(cv) : T.any);
      v.init = cv;
    }
    v.ty = t || T.any;
    scope.set(v.name, { ty: v.ty, mutable: v.mutable, state: true });
  }
  if (k.scope) k.scope(d, prog, scope);
  // the declaration's own functions, by name
  const fns = new Map();
  for (const f of d.fns) {
    f.ptys = f.params.map(p => ({ name: p.name, ty: p.type ? fromAst(p.type) : T.any, def: p.def }));
    f.rty = f.ret ? fromAst(f.ret) : null;
    fns.set(f.name, T.fn(f.ptys, f.rty || T.any));
  }
  const shader = !!k.shader;
  for (const f of d.fns) {
    const pure = f.annos.some(a => a.name === 'pure') || shader || k.pureFns;
    const sc = new Map(pure ? [...scope].filter(([, v]) => !v.state && !v.impure) : scope);
    for (const p of f.ptys) sc.set(p.name, { ty: p.ty, mutable: false, local: true, param: true });
    const r = typeBody(f.body, { scope: sc, fns, decls: prog.decls, shader, ret: f.rty, where: `${d.name}.${f.name}` });
    if (!f.rty) { f.rty = r; fns.get(f.name).ret = r; }
    f.pure = pure;
    if (shader) for (const p of f.ptys) if (p.ty.name === 'any') throw new PhosError(`a shader's parameters need types (${p.name})`, f.loc);
  }
  const events = Object.assign({}, k.schema.events || {}, d.extraEvents || {});
  for (const o of d.ons) {
    const ev = events[o.event];
    if (!ev) throw new PhosError(`a ${d.kind} has no event ${o.event}${Object.keys(events).length ? ' (it has: ' + Object.keys(events).join(', ') + ')' : ''}`, o.loc);
    if (o.params.length > ev.length) throw new PhosError(`on ${o.event} gives ${ev.length} value${ev.length === 1 ? '' : 's'} (${ev.map(x => x[0]).join(', ')})`, o.loc);
    const sc = new Map(scope);
    o.params.forEach((p, i) => sc.set(p.name, { ty: p.type ? fromAst(p.type) : fromAst({ name: ev[i][1], args: [] }), mutable: false, local: true, param: true }));
    typeBody(o.body, { scope: sc, fns, decls: prog.decls, shader, ret: null, where: `on ${o.event}` });
  }
  d.scope = scope; d.fnTypes = fns;
}

module.exports = { checkProgram, constValue, constType, gather, checkValue };
