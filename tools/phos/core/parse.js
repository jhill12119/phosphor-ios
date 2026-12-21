// Phos parser: tokens -> AST. One grammar for every kind of declaration, so a new kind (in kinds/) never needs
// a parser change: what a kind accepts is checked later, against its schema (core/check.js).
//
//   file    := decl*
//   decl    := anno* KIND Name ['(' params ')'] '{' member* '}'
//   member  := anno* ( name ':' expr                       a property
//                    | tag name ':' expr                   a named property (part hull: box(...))
//                    | tag [name] ['(' args ')'] '{' member* '}'   a nested block (seats { ... })
//                    | 'fn' name '(' params ')' ['->' type] '{' stmt* '}'
//                    | 'on' event ['(' params ')'] '{' stmt* '}'
//                    | ('var' | 'let') name [':' type] ['=' expr] )
//   stmt    := let | var | assign | if | for | while | return | break | continue | expr
//   anno    := '@' name ['(' args ')']
'use strict';
const { lex, PhosError } = require('./lex');

const BIN = [                                  // lowest first
  ['|'],
  ['||'],
  ['&&'],
  ['==', '!='],
  ['<', '<=', '>', '>='],
  ['..'],
  ['+', '-'],
  ['*', '/', '%'],
];

function parse(src, file = '<input>') {
  const toks = lex(src, file);
  let p = 0;
  const peek = (k = 0) => toks[p + k];
  const is = (t, v, k = 0) => { const x = toks[p + k]; return x.t === t && (v === undefined || x.v === v); };
  const isP = (v, k = 0) => is('p', v, k);
  const err = (m, tok = peek()) => new PhosError(m, tok.loc);
  const next = () => toks[p++];
  const eat = (v) => { if (isP(v)) { p++; return true; } return false; };
  const want = (v, what) => { if (!isP(v)) throw err(`expected ${JSON.stringify(v)}${what ? ' ' + what : ''}, found ${show(peek())}`); return next(); };
  const ident = (what) => { if (!is('id')) throw err(`expected ${what || 'a name'}, found ${show(peek())}`); return next().v; };
  const show = (t) => t.t === 'eof' ? 'the end of the file' : t.t === 'str' ? JSON.stringify(t.v) : JSON.stringify(t.text || t.v);
  const sep = () => { while (eat(';')); };
  // members and statements on one line need a ';' between them
  const endOfItem = (start) => {
    if (isP('}') || is('eof') || peek().nl || isP(';')) { sep(); return; }
    throw err(`expected a new line or ';' after this, found ${show(peek())}`, peek());
  };

  function annos() {
    const out = [];
    while (isP('@')) { next(); const a = { name: ident('an annotation'), args: [] }; if (isP('(') && !peek().nl) a.args = callArgs(); out.push(a); }
    return out;
  }
  function type() {
    const loc = peek().loc;
    let name = ident('a type'), args = [];
    if (isP('<')) { next(); do { args.push(type()); } while (eat(',')); want('>', 'closing the type'); }
    const t = { name, args, loc };
    if (eat('?')) t.optional = true;
    return t;
  }
  function params() {
    want('(');
    const out = [];
    while (!isP(')')) {
      const loc = peek().loc, name = ident('a parameter');
      const prm = { name, loc };
      if (eat(':')) prm.type = type();
      if (eat('=')) prm.def = expr();
      out.push(prm);
      if (!eat(',')) break;
    }
    want(')', 'closing the parameters');
    return out;
  }

  function parseFile() {
    const decls = [];
    sep();
    while (!is('eof')) { decls.push(decl()); sep(); }
    return { n: 'file', file, decls };
  }
  function decl() {
    const an = annos(), loc = peek().loc;
    const kind = ident('a kind of declaration (vehicle, model, ui, shader, world, map, thread, object, ...)');
    const name = ident(`the ${kind}'s name`);
    const d = { n: 'decl', kind, name, params: [], annos: an, loc };
    if (isP('(')) d.params = params();
    d.body = members();
    return d;
  }
  function members() {
    want('{', 'opening a block');
    const out = [];
    sep();
    while (!isP('}')) {
      if (is('eof')) throw err('a block that never closes');
      out.push(member());
      endOfItem();
    }
    want('}');
    return out;
  }
  function member() {
    const an = annos(), loc = peek().loc;
    const word = ident('a member');
    if (word === 'fn' && !isP(':')) {
      const name = ident('the function\'s name'), ps = params();
      let ret = null; if (eat('->')) ret = type();
      return { n: 'fn', name, params: ps, ret, body: block(), annos: an, loc };
    }
    if (word === 'on' && !isP(':')) {
      const event = ident('an event'); const ps = isP('(') ? params() : [];
      return { n: 'on', event, params: ps, body: block(), annos: an, loc };
    }
    if ((word === 'var' || word === 'let') && is('id')) {
      const name = ident(); const v = { n: 'var', name, mutable: word === 'var', annos: an, loc };
      if (eat(':')) v.type = type();
      if (eat('=')) v.value = expr();
      return v;
    }
    if (eat(':')) return { n: 'prop', name: word, value: expr(), annos: an, loc };
    let name = null;
    if (is('id')) {
      if (isP(':', 1)) { name = next().v; next(); return { n: 'prop', tag: word, name, value: expr(), annos: an, loc }; }
      name = next().v;
    }
    const b = { n: 'block', tag: word, name, args: [], annos: an, loc };
    if (isP('(')) b.args = callArgs();
    if (!isP('{')) throw err(`expected ':' or '{' after ${word}${name ? ' ' + name : ''}`);
    b.body = members();
    return b;
  }

  // ---- statements
  function block() {
    want('{', 'opening a block of code');
    const out = []; sep();
    while (!isP('}')) {
      if (is('eof')) throw err('a block of code that never closes');
      out.push(stmt()); endOfItem();
    }
    want('}');
    return out;
  }
  function stmt() {
    const loc = peek().loc;
    if (is('id', 'let') || is('id', 'var')) {
      const mutable = next().v === 'var', name = ident();
      const s = { n: 'let', name, mutable, loc };
      if (eat(':')) s.type = type();
      if (eat('=')) s.value = expr(); else if (!mutable) throw err('a let needs a value');
      return s;
    }
    if (is('id', 'if')) return ifStmt();
    if (is('id', 'for')) {
      next();
      let a = ident(), b = null;
      if (eat(',')) b = ident();
      if (!is('id', 'in')) throw err('expected in'); next();
      const over = expr(true);
      return { n: 'for', key: b ? a : null, name: b || a, over, body: block(), loc };
    }
    if (is('id', 'while')) { next(); const cond = expr(true); return { n: 'while', cond, body: block(), loc }; }
    if (is('id', 'return')) {
      next();
      const v = (isP('}') || isP(';') || peek().nl) ? null : expr();
      return { n: 'return', value: v, loc };
    }
    if (is('id', 'break')) { next(); return { n: 'break', loc }; }
    if (is('id', 'continue')) { next(); return { n: 'continue', loc }; }
    const e = expr();
    for (const op of ['=', '+=', '-=', '*=', '/=']) if (isP(op)) {
      next();
      if (!['id', 'member', 'index'].includes(e.n)) throw err('only a name, a field or an element can be set', toks[p - 1]);
      return { n: 'assign', op, target: e, value: expr(), loc };
    }
    return { n: 'expr', expr: e, loc };
  }
  function ifStmt() {
    const loc = next().loc;
    const cond = expr(true), then = block();
    let els = null;
    if (is('id', 'else')) {
      next();
      els = is('id', 'if') ? [ifStmt()] : block();
    }
    return { n: 'if', cond, then, else: els, loc };
  }

  // ---- expressions. noBrace: a '{' ends the expression (the condition of if, for, while)
  function expr(noBrace = false) {
    const loc = peek().loc;
    const c = binary(0, noBrace);
    if (isP('?') && !peek().nl) {
      next(); const a = expr(noBrace); want(':', 'in a ? :'); const b = expr(noBrace);
      return { n: 'cond', cond: c, then: a, else: b, loc };
    }
    return c;
  }
  function binary(level, noBrace) {
    if (level >= BIN.length) return unary(noBrace);
    let l = binary(level + 1, noBrace);
    while (isP() && !peek().nl && BIN[level].includes(peek().v)) {
      const loc = peek().loc, op = next().v;
      const r = binary(level + 1, noBrace);
      l = op === '..' ? { n: 'range', from: l, to: r, loc } : { n: 'bin', op, l, r, loc };
    }
    return l;
  }
  function unary(noBrace) {
    const loc = peek().loc;
    if (isP('-') || isP('!')) { const op = next().v; return { n: 'un', op, e: unary(noBrace), loc }; }
    return postfix(noBrace);
  }
  function callArgs() {
    want('(');
    const out = [];
    while (!isP(')')) {
      if (is('id') && isP(':', 1)) { const name = next().v; next(); out.push({ name, value: expr() }); }
      else out.push({ name: null, value: expr() });
      if (!eat(',')) break;
    }
    want(')', 'closing the arguments');
    return out;
  }
  function postfix(noBrace) {
    let e = primary(noBrace);
    for (;;) {
      const loc = peek().loc;
      if (isP('(') && !peek().nl) { e = { n: 'call', fn: e, args: callArgs(), loc }; continue; }
      if (isP('[') && !peek().nl) { next(); const i = expr(); want(']'); e = { n: 'index', obj: e, index: i, loc }; continue; }
      if (isP('.')) { next(); e = { n: 'member', obj: e, name: ident('a field'), loc }; continue; }
      return e;
    }
  }
  // (a, b) => ...: a '(' whose match is followed by '=>'
  function arrowAhead() {
    if (!isP('(')) return false;
    let d = 0, k = 0;
    for (;; k++) {
      const t = peek(k);
      if (t.t === 'eof') return false;
      if (t.t === 'p' && t.v === '(') d++;
      if (t.t === 'p' && t.v === ')' && --d === 0) return isP('=>', k + 1);
    }
  }
  function lambda(ps, loc) {
    want('=>');
    if (isP('{')) return { n: 'lambda', params: ps, body: block(), loc };
    return { n: 'lambda', params: ps, body: [{ n: 'return', value: expr(), loc }], loc, short: true };
  }
  function primary(noBrace) {
    const t = peek(), loc = t.loc;
    if (t.t === 'num') { next(); return { n: 'num', v: t.v, int: t.int, unit: t.unit, loc }; }
    if (t.t === 'str') { next(); return { n: 'str', v: t.v, loc }; }
    if (t.t === 'color') { next(); return { n: 'color', v: t.v, loc }; }
    if (t.t === 'tmpl') {
      next();
      return { n: 'tmpl', parts: t.parts.map(x => typeof x === 'string' ? x : parseExpr(x.src, x.loc)), loc };
    }
    if (t.t === 'id') {
      if (isP('=>', 1)) { next(); return lambda([{ name: t.v, loc }], loc); }
      next();
      if (t.v === 'true' || t.v === 'false') return { n: 'bool', v: t.v === 'true', loc };
      if (t.v === 'none') return { n: 'none', loc };
      return { n: 'id', name: t.v, loc };
    }
    if (isP('(')) {
      if (arrowAhead()) return lambda(params(), loc);
      next(); const e = expr(); want(')'); return e;
    }
    if (isP('[')) {
      next(); const items = [];
      while (!isP(']')) { items.push(expr()); if (!eat(',')) break; }
      want(']', 'closing the list');
      return { n: 'list', items, loc };
    }
    if (isP('{') && !noBrace) {
      next(); const fields = [];
      while (!isP('}')) {
        const k = is('str') ? next().v : ident('a field');
        want(':'); fields.push({ name: k, value: expr() });
        if (!eat(',') && !eat(';') && !peek().nl) break;
      }
      want('}', 'closing the record');
      return { n: 'record', fields, loc };
    }
    throw err(`expected a value, found ${show(t)}`);
  }

  function parseExpr(src2, at) {
    // an interpolated {expr}: parsed on its own, its errors at the text's place
    try { return parse.expr(src2, at.file); }
    catch (e) { throw new PhosError(`in {${src2}}: ${e.message.replace(/^[^:]*:\d+:\d+: /, '')}`, at); }
  }

  return parseFile();
}

parse.expr = function (src, file) {
  // a single expression (used by text interpolation)
  const ast = parse(`__e __e { v: ${src} }`, file);
  return ast.decls[0].body[0].value;
};

module.exports = { parse };
