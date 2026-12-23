#!/usr/bin/env node
// js2swift: turns the game's JavaScript (Islander and the Phosphor engine) into Swift for the iOS app.
//
//   node tools/js2swift/js2swift.js <units.json> <out dir> [--report report.txt]
//
// units.json lists what to translate: a JS file and the factory function in it ("core" in terrain.js), and the
// Swift class name to give it. Every top-level declaration inside the factory becomes a member of that class.
//
// How it works:
//   1. acorn parses the JS; every identifier is resolved to its declaration (block scope, hoisting, closures).
//   2. Type inference runs to a fixed point over all units together: a variable, parameter or return value that
//      only ever holds numbers becomes a Swift Double; arrays that only hold numbers (and typed arrays) become
//      JSNums; functions called only with numbers get typed parameters. Anything else is a JS value
//      (Phosphor/JSPort/JSRuntime.swift) that follows JavaScript's own rules, so nothing is guessed.
//   3. Swift is written out. Calls into the browser and the language (Math, typed arrays, Map, strings) come from
//      the mapping table in mappings.js, which is where new library functions and classes get their Swift form.
// Anything the translator cannot express is written as a fatalError naming the JS line, and listed in the report,
// so an update to the game never fails silently.

'use strict';
const fs = require('fs'), path = require('path');
const acorn = require('./vendor/acorn.js');
const MAP = require('./mappings.js');

// ------------------------------------------------------------------ types
// k: num | bool | js | nums | void | any | earr (an empty array literal, decided by what is pushed into it) | unit
const T = {
    num: { k: 'num' }, bool: { k: 'bool' }, js: { k: 'js' }, nums: { k: 'nums' }, void: { k: 'void' }, any: { k: 'any' }, earr: { k: 'earr' },
};
const unitT = name => ({ k: 'unit', name });
function join(a, b) {
    if (!a || a.k === 'any') return b;
    if (!b || b.k === 'any') return a;
    if (a.k === b.k && (a.k !== 'unit' || a.name === b.name)) return a;
    if (a.k === 'earr' && b.k === 'nums' || a.k === 'nums' && b.k === 'earr') return T.nums;
    if (a.k === 'void' || b.k === 'void') return T.js;     // returns a value on some paths only: undefined elsewhere
    return T.js;
}
class TV {                                  // a type variable
    constructor(why) { this.t = T.any; this.why = why; }
    add(t) { const n = join(this.t, t); if (n !== this.t && n.k !== this.t.k) { this.t = n; changed = true; } else if (n !== this.t) this.t = n; }
    get k() { return this.t.k; }
}
let changed = false;
const fin = t => t.k === 'any' ? T.js : t.k === 'earr' ? T.nums : t;   // what an undecided type becomes
const swiftType = t => ({ num: 'Double', bool: 'Bool', js: 'JS', nums: 'JSNums', void: 'Void', any: 'JS', earr: 'JSNums', unit: t.name })[t.k];

// ------------------------------------------------------------------ names
const SWIFT_KEYWORDS = new Set(('associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private ' +
    'precedencegroup protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough ' +
    'for guard if in repeat return throw switch where while Any as await false is nil self Self super throws true try Type Protocol').split(' '));
// names the emitted code calls: a JS variable with one of these names is renamed so it cannot shadow them
const RESERVED = new Set(('floor ceil round abs sqrt exp log log2 log10 sin cos tan asin acos atan atan2 pow fmod min max hypot sinh cosh tanh ' +
    'JS JSNums JSObject JSArray JSMap Double Bool Int String print fatalError Float stride').split(' ').concat(Object.keys(globalThis)));
function swiftName(n) {
    if (RESERVED.has(n) || n === '_') return n + '_';
    if (SWIFT_KEYWORDS.has(n)) return '`' + n + '`';
    return n.replace(/\$/g, '_S');
}

// ------------------------------------------------------------------ diagnostics
const report = { unsupported: [], units: [], hostGlobals: new Map() };
// a name no script declares: in JS it is a property of the global object (window), so it is here too (jsGlobal).
// The host (Phosphor/JSPort) puts the browser's objects there: document, localStorage, setTimeout ...
function hostGlobal(n) {
    report.hostGlobals.set(n.name, (report.hostGlobals.get(n.name) || 0) + 1);
    return `jsGlobal[${swiftStrLit(n.name)}]`;
}
let curFile = '';
function unsupported(node, what) {
    const line = node && node.loc ? node.loc.start.line : 0, file = node && node.loc && node.loc.source || curFile;
    report.unsupported.push(`${file}:${line}: ${what}`);
    return { code: `{ () -> JS in fatalError("js2swift: ${what.replace(/"/g, "'")} (${path.basename(file)}:${line})") }()`, t: T.js };
}

// ------------------------------------------------------------------ scopes and bindings
let bindingId = 0;
class Binding {
    constructor(name, kind, node, scope) {
        this.id = ++bindingId; this.name = name; this.kind = kind; this.node = node; this.scope = scope;
        this.tv = new TV(name); this.fn = null; this.assigns = 0; this.escapes = false; this.propSet = false; this.swift = null;
        this.unit = null;       // a binding that holds another unit's instance (a factory parameter)
        this.member = false;    // a top-level binding of a unit: a member of the Swift class
    }
}
class Scope {
    constructor(parent, fnScope, node) {
        this.parent = parent; this.vars = new Map(); this.fnScope = fnScope || this; this.node = node; this.all = parent ? null : [];
        this.inLoop = !!(parent && parent.fnScope === this.fnScope && parent.inLoop);   // inside a loop of its own function
    }
    declare(name, kind, node) {
        const target = kind === 'var' || kind === 'function' && this.fnScope === this ? this.fnScope : this;
        let b = target.vars.get(name);
        if (!b) { b = new Binding(name, kind, node, target); target.vars.set(name, b); }
        return b;
    }
    lookup(name) { for (let s = this; s; s = s.parent) { const b = s.vars.get(name); if (b) return b; } return null; }
}

// walk a node's children
function children(n) {
    const out = [];
    for (const k in n) {
        if (k === 'loc' || k === 'start' || k === 'end' || k === '_scope' || k === '_fn' || k === '_b' || k === 'range') continue;
        const v = n[k];
        if (Array.isArray(v)) { for (const x of v) if (x && typeof x.type === 'string') out.push(x); }
        else if (v && typeof v.type === 'string') out.push(v);
    }
    return out;
}

// function info: params, return type, the bindings it owns
class Fn {
    constructor(node, scope, name) {
        this.node = node; this.scope = scope; this.name = name; this.params = []; this.ret = new TV('ret ' + name);
        this.hasReturnValue = false; this.hasBareReturn = false; this.bindings = [];
        this.dynamic = false;   // called through a JS value somewhere: parameters arrive as JS
        this.isArrowExpr = node.type === 'ArrowFunctionExpression' && node.expression;
    }
}

function patternNames(p, out) {
    if (!p) return out;
    if (p.type === 'Identifier') out.push(p);
    else if (p.type === 'ArrayPattern') p.elements.forEach(e => patternNames(e, out));
    else if (p.type === 'ObjectPattern') p.properties.forEach(q => patternNames(q.type === 'RestElement' ? q.argument : q.value, out));
    else if (p.type === 'AssignmentPattern') patternNames(p.left, out);
    else if (p.type === 'RestElement') patternNames(p.argument, out);
    return out;
}

// A named function expression's name is bound inside it alone: (function tick() { requestAnimationFrame(tick); })().
// When the body uses the name, the expression becomes (() => { const tick = function () { ... }; return tick; })(),
// which binds it the same way (a const function is a local function here; one with its own this stays a JS value,
// with let); the node is changed in place.
function mentions(n, name) {
    if (!n || typeof n !== 'object') return false;
    if (n.type === 'Identifier' && n.name === name) return true;
    return children(n).some(c => mentions(c, name));
}
function selfNamed(n) {
    const loc = n.loc, inner = Object.assign({}, n), id = n.id;
    inner.id = null; inner._selfName = id.name;
    for (const k of Object.keys(n)) delete n[k];
    const ref = () => ({ type: 'Identifier', name: id.name, loc });
    Object.assign(n, { type: 'CallExpression', optional: false, arguments: [], loc, callee: {
        type: 'ArrowFunctionExpression', id: null, params: [], async: false, generator: false, expression: false, loc,
        body: { type: 'BlockStatement', loc, body: [
            { type: 'VariableDeclaration', kind: usesOwnThis(inner) ? 'let' : 'const', loc, declarations: [{ type: 'VariableDeclarator', loc, id: ref(), init: inner }] },
            { type: 'ReturnStatement', loc, argument: ref() }] } } });
}

// pass 1: declare everything, attach scopes and function infos, resolve identifiers
function analyse(root, rootScope) {
    const fns = [];
    function declareBlock(stmts, scope) {         // hoisting: function declarations and vars first
        for (const s of stmts) {
            if (s.type === 'FunctionDeclaration') { const b = scope.declare(s.id.name, 'function', s); b.fnNode = s; }
            if (s.type === 'ClassDeclaration') scope.declare(s.id.name, 'class', s);
            if (s.type === 'VariableDeclaration') for (const d of s.declarations) for (const id of patternNames(d.id, [])) {
                const b = scope.declare(id.name, s.kind, d);
                if (s.kind === 'const' && d.id.type === 'Identifier' && d.init && /FunctionExpression|ArrowFunctionExpression/.test(d.init.type)) { b.fnNode = d.init; d.init._hoisted = true; }
            }
        }
        // var declarations nested in blocks are function-scoped
        if (scope.fnScope === scope) (function deep(ns) {
            for (const n of ns) {
                if (!n || /Function/.test(n.type)) continue;
                if (n.type === 'VariableDeclaration' && n.kind === 'var') for (const d of n.declarations) for (const id of patternNames(d.id, [])) scope.declare(id.name, 'var', d);
                deep(children(n));
            }
        })(stmts.flatMap(children));
    }
    function fnOf(node, scope, name) {
        const fs_ = new Scope(scope, null, node); fs_.fnScope = fs_;
        const F = new Fn(node, fs_, name); node._fn = F; fns.push(F);
        for (const p of node.params) {
            const ids = patternNames(p, []);
            if (p.type === 'Identifier' || p.type === 'AssignmentPattern' && p.left.type === 'Identifier') {
                const id = p.type === 'Identifier' ? p : p.left;
                const b = fs_.declare(id.name, 'param', p); F.params.push(b);
            } else { for (const id of ids) fs_.declare(id.name, 'let', p); F.params.push(null); F.destructured = true; }
        }
        for (const p of node.params) { for (const id of patternNames(p, [])) id._b = fs_.lookup(id.name); visitPatternDefaults(p, fs_); }
        if (node.body.type === 'BlockStatement') { declareBlock(node.body.body, fs_); node.body._scope = fs_; visitAll(node.body.body, fs_); }
        else visit(node.body, fs_);
        return F;
    }
    function visitAll(ns, scope) { for (const n of ns) visit(n, scope); }
    function visit(n, scope) {
        if (!n) return;
        switch (n.type) {
            case 'FunctionDeclaration': fnOf(n, scope, n.id.name); return;
            case 'FunctionExpression': case 'ArrowFunctionExpression':
                if (n.type === 'FunctionExpression' && n.id && !n._classMethod && mentions(n.body, n.id.name)) { selfNamed(n); visit(n, scope); return; }
                fnOf(n, scope, n.id ? n.id.name : '(anon)'); return;
            case 'BlockStatement': {
                if (n._scope) { visitAll(n.body, n._scope); return; }
                const s = new Scope(scope, scope.fnScope, n); n._scope = s; if (n._loopBody) s.inLoop = true; declareBlock(n.body, s); visitAll(n.body, s); return;
            }
            case 'WhileStatement': case 'DoWhileStatement': n.body._loopBody = true; children(n).forEach(c => visit(c, scope)); return;
            case 'ForStatement': case 'ForOfStatement': case 'ForInStatement': {
                const s = new Scope(scope, scope.fnScope, n); n._scope = s; s.inLoop = true;
                const init = n.init || n.left;
                if (init && init.type === 'VariableDeclaration') declareBlock([init], s);
                children(n).forEach(c => visit(c, s)); return;
            }
            case 'CatchClause': { const s = new Scope(scope, scope.fnScope, n); n._scope = s; if (n.param) { for (const id of patternNames(n.param, [])) id._b = s.declare(id.name, 'let', n); if (n.param.type !== 'Identifier') visit(n.param, s); } visit(n.body, s); return; }
            case 'Identifier': n._b = scope.lookup(n.name);
                if (n._b && n._b.scope.fnScope !== scope.fnScope) {
                    n._b.captured = true;
                    // a function declaration (or const f = () => ...) is a Swift func at the top of its function, out of any loop
                    for (let f = scope.fnScope; f && f !== n._b.scope.fnScope; f = f.parent && f.parent.fnScope)
                        if (f.node && (f.node.type === 'FunctionDeclaration' || f.node._hoisted)) { n._b.capturedByDecl = true; break; }
                }
                return;
            case 'MemberExpression': visit(n.object, scope); if (n.computed) visit(n.property, scope); return;
            case 'Property': if (n.computed) visit(n.key, scope); visit(n.value, scope); return;
            case 'MethodDefinition': visit(n.value, scope); return;
            case 'LabeledStatement': visit(n.body, scope); return;
            case 'BreakStatement': case 'ContinueStatement': return;
            case 'VariableDeclarator': {
                for (const id of patternNames(n.id, [])) id._b = scope.lookup(id.name);
                visitPatternDefaults(n.id, scope); visit(n.init, scope); return;
            }
            default: children(n).forEach(c => visit(c, scope));
        }
    }
    function visitPatternDefaults(p, scope) {
        if (!p) return;
        if (p.type === 'AssignmentPattern') { visit(p.right, scope); visitPatternDefaults(p.left, scope); }
        else if (p.type === 'ArrayPattern') p.elements.forEach(e => visitPatternDefaults(e, scope));
        else if (p.type === 'ObjectPattern') p.properties.forEach(q => visitPatternDefaults(q.value || q.argument, scope));
        else if (p.type === 'Identifier') p._b = scope.lookup(p.name);
    }
    if (root.type === 'BlockStatement') { declareBlock(root.body, rootScope); root._scope = rootScope; visitAll(root.body, rootScope); }
    return fns;
}

// ------------------------------------------------------------------ inference
// Expression types are computed from the current type variables; constraints are added as we go. The whole
// program is walked again until nothing changes.
let UNITS = [];                     // { name, F (the factory Fn), scope, members: Map name -> Binding }
const unitByName = n => UNITS.find(u => u.name === n);

// const g = { v(..) { ... }, box(..) { g.v(..) } } in a function: the object holds its functions and they hold g, a
// loop Swift's reference counting never frees (JS's collector does). The 747's model builder kept every number it
// gathered that way, about 200 MB a plane (Van: 5 GB and ended, on taking a KLM 747). Its functions reach g through
// a weak reference (g_wk.v) instead: whoever calls g.v(..) holds g. Only where nothing takes one of its functions off
// it without calling it (const f = g.v), which could outlive g; and not for a unit's own top-level constants.
function markWeakSelf(root, unitScope) {
    const isFn = (v) => v && (v.type === 'FunctionExpression' || v.type === 'ArrowFunctionExpression');
    const cands = [];
    (function walk(n) {
        if (!n || typeof n !== 'object') return;
        if (n.type === 'VariableDeclaration' && n.kind === 'const') for (const d of n.declarations) {
            const b = d.id.type === 'Identifier' && d.id._b;
            if (!b || !d.init || d.init.type !== 'ObjectExpression' || b.scope.fnScope === unitScope || b.assigns > 0) continue;
            const keys = new Set(d.init.properties.filter(p => p.type === 'Property' && !p.computed && isFn(p.value)).map(p => p.key.name || p.key.value));
            if (keys.size) cands.push({ b, d, keys });
        }
        children(n).forEach(walk);
    })(root);
    for (const { b, d, keys } of cands) {
        const inner = [];
        (function walk(n, inFn) {
            if (!n || typeof n !== 'object') return;
            if (n.type === 'Identifier' && n._b === b && inFn) inner.push(n);
            children(n).forEach(c => walk(c, inFn || isFn(n)));
        })(d.init, false);
        if (!inner.length) continue;
        // every use of g in its function: g.f for one of its functions only as a call's callee
        let safe = true;
        (function walk(n, parent, gp) {
            if (!safe || !n || typeof n !== 'object') return;
            if (n.type === 'Identifier' && n._b === b && parent && parent.type === 'MemberExpression' && parent.object === n) {
                const k = parent.computed ? null : parent.property.name;
                if ((k === null || keys.has(k)) && !(gp && gp.type === 'CallExpression' && gp.callee === parent)) safe = false;
            }
            children(n).forEach(c => walk(c, n, parent));
        })(b.scope.fnScope.node, null, null);
        if (process.env.WEAK_DEBUG) console.error('weakself', safe ? 'yes' : 'NO', b.name, b.scope.fnScope.node.id ? b.scope.fnScope.node.id.name : '(anon)', d.loc && d.loc.start.line);
        if (!safe) continue;
        b.weakSelf = true; for (const id of inner) id._weakOf = b;
    }
}
function bindingFn(b) { return b && b.fnNode && b.assigns === 0 ? b.fnNode._fn : null; }
// the function a callee expression names: a local function, or a member of another unit (C.hash)
function calleeFn(c) {
    if (c.type === 'Identifier') return bindingFn(c._b);
    if (c.type === 'MemberExpression' && !c.computed && c.object.type === 'Identifier' && c.object._b && c.object._b.unit) {
        const u = unitByName(c.object._b.unit), b = u && u.scope.vars.get(c.property.name);
        return bindingFn(b);
    }
    return null;
}

function markEscape(F) {                       // the function is used as a value: it can be called with anything
    if (!F || F.dynamic) return;
    F.dynamic = true; changed = true;
    for (const p of F.params) if (p) addArg(p, T.js);
}

function infer(n) {                          // returns a type
    if (!n) return T.js;
    switch (n.type) {
        case 'Literal':
            if (typeof n.value === 'number') return T.num;
            if (typeof n.value === 'boolean') return T.bool;
            return T.js;
        case 'TemplateLiteral': n.expressions.forEach(infer); return T.js;
        case 'Identifier': {
            const b = n._b;
            if (!b) { if (n.name === 'undefined') return T.js; if (n.name === 'NaN' || n.name === 'Infinity') return T.num; return T.js; }
            if (b.unit) return unitT(b.unit);
            const F = bindingFn(b);
            if (F) { markEscape(F); b.escapes = true; return T.js; }   // a function used as a value
            return b.tv.t;
        }
        case 'ThisExpression': return T.js;
        case 'ArrayExpression': {
            if (n.elements.length === 0) return T.earr;
            let allNum = true;
            for (const e of n.elements) {
                if (!e) { allNum = false; continue; }
                if (e.type === 'SpreadElement') { const t = infer(e.argument); const m = spreadRange(e.argument); if (!(t.k === 'nums' || m)) allNum = false; continue; }
                const t = infer(e); if (t.k !== 'num') allNum = false;
            }
            return allNum ? T.nums : T.js;
        }
        case 'ObjectExpression': n.properties.forEach(p => p.type === 'SpreadElement' ? infer(p.argument) : (p.computed && infer(p.key), infer(p.value))); return T.js;
        case 'FunctionExpression': case 'ArrowFunctionExpression': inferFn(n._fn); markEscape(n._fn); return T.js;
        case 'UnaryExpression': {
            const t = infer(n.argument);
            if (n.operator === '!') return T.bool;
            if (n.operator === 'typeof') return T.js;
            if (n.operator === 'void') return T.js;
            if (n.operator === 'delete') return T.bool;
            return T.num;                           // - + ~
        }
        case 'UpdateExpression': assignTo(n.argument, T.num); return T.num;
        case 'BinaryExpression': {
            const a = infer(n.left), b = infer(n.right);
            if (/^(==|!=|===|!==|<|>|<=|>=|instanceof|in)$/.test(n.operator)) return T.bool;
            if (n.operator === '+' && (a.k === 'any' || b.k === 'any')) return T.any;   // not known yet
            if (n.operator === '+') return a.k === 'num' && b.k === 'num' || a.k === 'num' && b.k === 'bool' || a.k === 'bool' && b.k === 'num' ? T.num
                : (a.k === 'bool' && b.k === 'bool' ? T.num : T.js);
            return T.num;
        }
        case 'LogicalExpression': {
            const a = infer(n.left), b = infer(n.right);
            if (n.operator === '??') return a.k === 'num' ? T.num : join(a.k === 'any' ? T.js : a, b) && (a.k === b.k ? a : T.js);
            if (a.k === b.k && (a.k === 'num' || a.k === 'bool')) return a;
            return T.js;
        }
        case 'ConditionalExpression': { infer(n.test); const a = infer(n.consequent), b = infer(n.alternate); return a.k === b.k && a.k !== 'any' ? a : (a.k === 'any' ? b : b.k === 'any' ? a : (a.k === 'earr' && b.k === 'nums' || b.k === 'earr' && a.k === 'nums' ? T.nums : T.js)); }
        case 'AssignmentExpression': {
            const r = infer(n.right);
            if (n.operator === '=') { assignTo(n.left, r); return r; }
            if (n.operator === '+=' ) { const l = infer(n.left); const t = l.k === 'num' && r.k === 'num' ? T.num : T.js; assignTo(n.left, t); return t; }
            if (n.operator === '||=' || n.operator === '&&=' || n.operator === '??=') { const l = infer(n.left); assignTo(n.left, l.k === r.k ? r : T.js); return T.js; }
            assignTo(n.left, T.num); return T.num;
        }
        case 'SequenceExpression': { let t = T.js; for (const e of n.expressions) t = infer(e); return t; }
        case 'MemberExpression': {
            if (n._constNum !== undefined) return T.num;
            const o = infer(n.object);
            if (n.computed) infer(n.property);
            const prop = !n.computed ? n.property.name : null;
            if (o.k === 'unit') { const u = unitByName(o.name), b = u && u.scope.vars.get(prop); if (!b) return T.js; const F = bindingFn(b); if (F) { markEscape(F); return T.js; } return b.tv.t; }
            const m = MAP.member(n.object, prop, o, n);
            if (m) return m.t;
            if (o.k === 'nums') return prop === 'length' ? T.num : (n.computed ? T.num : T.js);
            return T.js;
        }
        case 'CallExpression': return inferCall(n);
        case 'NewExpression': { n.arguments.forEach(infer); const m = MAP.construct(n, n.arguments.map(a => a.type === 'SpreadElement' ? T.js : typeOfCached(a))); return m ? m.t : T.js; }
        case 'SpreadElement': infer(n.argument); return T.js;
        case 'AwaitExpression': infer(n.argument); return T.js;
        case '_Code': return n.t;
        case 'ChainExpression': return infer(n.expression) && T.js;
        default: children(n).forEach(infer); return T.js;
    }
}
const typeOfCached = n => infer(n);
function spreadRange(a) {     // [...Array(n).keys()]
    return a.type === 'CallExpression' && a.callee.type === 'MemberExpression' && a.callee.property.name === 'keys' && a.arguments.length === 0
        && a.callee.object.type === 'CallExpression' && a.callee.object.callee.type === 'Identifier' && a.callee.object.callee.name === 'Array';
}

function assignTo(target, t) {
    if (target.type === 'Identifier') {
        const b = target._b; if (!b) return;
        b.tv.add(t);
        return;
    }
    if (target.type === 'MemberExpression') {
        const o = infer(target.object);
        if (target.computed) infer(target.property);
        if (target.object.type === 'Identifier' && target.object._b) {
            const b = target.object._b;
            if (bindingFn(b)) { b.propSet = true; markEscape(bindingFn(b)); }
            else if ((o.k === 'earr' || o.k === 'nums') && !b.typedArr) { if (target.computed && (t.k === 'num' || t.k === 'bool')) b.tv.add(T.nums); else b.tv.add(T.js); }
        }
        return;
    }
    if (target.type === 'ArrayPattern' || target.type === 'ObjectPattern') for (const id of patternNames(target, [])) if (id._b) id._b.tv.add(T.js);
}

function inferCall(n) {
    const c = n.callee;
    const argT = n.arguments.map(a => a.type === 'SpreadElement' ? (infer(a.argument), T.js) : infer(a));
    // a known function: typed call
    const F = calleeFn(c);
    if (F) {
        if (c.type === 'Identifier' && c._b) c._b.called = true;
        F.params.forEach((p, i) => { if (!p) return; addArg(p, i < argT.length ? argT[i] : paramDefaultT(F, i)); });
        if (n.arguments.some(a => a.type === 'SpreadElement')) markEscape(F);
        inferFn(F);
        return F.hasReturnValue ? F.ret.t : T.void;
    }
    // the mapping table: Math.floor, arr.push, ...
    if (c.type === 'MemberExpression') {
        const o = infer(c.object);
        if (c.computed) infer(c.property);
        const m = MAP.call(c.object, c.computed ? null : c.property.name, o, argT, n);
        if (m) {
            if (m.pushInto && c.object.type === 'Identifier' && c.object._b) c.object._b.tv.add(m.pushInto);
            return m.t;
        }
        n.arguments.forEach(a => { const f = a._fn || (a.type === 'Identifier' && bindingFn(a._b)); if (f) markEscape(f); });
        return T.js;
    }
    const g = c.type === 'Identifier' && !c._b ? MAP.global(c.name, argT, n) : null;
    if (g) return g.t;
    infer(c);
    return T.js;
}
// A parameter handed JS values (by Swift callers of the API, by JS callers of an escaping function, or by a call
// that passes a JS value) is still a Double when every use of it in its function would turn it into a number
// anyway, and at least one use is plainly arithmetic. The JS value is converted once, at the call. These are
// decided after the other types settle (numericUses), since a use like a + b depends on b's type.
function addArg(p, t) {
    if (t.k === 'js') { if (!p.weakJs) { p.weakJs = true; changed = true; } return; }
    p.tv.add(t);
}
function collectRefs(root) {
    (function walk(n, parent) {
        if (!n || typeof n !== 'object') return;
        if (n.type === 'Identifier' && n._b && n._b.kind === 'param' && parent && !(parent.type === 'VariableDeclarator' && parent.id === n) && !(/Function/.test(parent.type) && parent.params.includes(n)) && !(parent.type === 'AssignmentPattern' && parent.left === n)) (n._b.refs || (n._b.refs = [])).push([n, parent]);
        for (const c of children(n)) walk(c, n);
    })(root, null);
}
const MATH_FN = n => n.type === 'MemberExpression' && n.object.type === 'Identifier' && n.object.name === 'Math' && !n.object._b;
function numericUses(b) {
    let strict = 0;
    const tk = x => fin(infer(x)).k;
    for (const [n, P] of b.refs || []) {
        const u = useKind(n, P, tk);
        if (u === 'block') return false;
        if (u === 'strict') strict++;
    }
    return strict > 0 || b.tv.t.k === 'num';
}
// one use of a parameter: 'strict' (it is plainly a number here), 'neutral' (a number works the same here),
// 'block' (it may be something else here)
function useKind(n, P, tk) {
    const other = P.left === n ? P.right : P.left;
    const strLit = x => x && (x.type === 'Literal' && typeof x.value === 'string' || x.type === 'TemplateLiteral');
    switch (P.type) {
        case 'BinaryExpression':
            if (/^(-|\*|\/|%|\*\*|\||&|\^|<<|>>|>>>)$/.test(P.operator)) return 'strict';
            if (P.operator === '+') return tk(other) === 'num' || tk(other) === 'bool' ? 'strict' : 'block';     // 'x' + undefined is not 'x' + NaN
            if (/^(<|>|<=|>=)$/.test(P.operator)) return tk(other) === 'num' ? 'strict' : 'neutral';
            if (/^(===|!==)$/.test(P.operator)) return tk(other) === 'num' ? 'neutral' : 'block';   // x === undefined
            if (/^(==|!=)$/.test(P.operator)) return tk(other) === 'num' ? 'neutral' : 'block';
            return 'block';
        case 'UnaryExpression': return P.operator === '!' ? 'neutral' : /^[-+~]$/.test(P.operator) ? 'strict' : 'block';
        case 'UpdateExpression': return 'strict';
        case 'AssignmentExpression':
            if (P.left === n) return P.operator === '=' ? (tk(P.right) === 'num' ? 'neutral' : 'block') : (P.operator !== '+=' || tk(P.right) === 'num' ? 'strict' : 'block');
            if (P.left.type === 'MemberExpression') return 'block';             // stored: undefined would become NaN
            return P.left.type === 'Identifier' && P.left._b && /num|any/.test(P.left._b.tv.t.k) ? 'neutral' : 'block';
        case 'VariableDeclarator': return /num|any/.test(P.id._b ? P.id._b.tv.t.k : 'js') ? 'neutral' : 'block';
        case 'IfStatement': case 'WhileStatement': case 'DoWhileStatement': return 'neutral';
        case 'ForStatement': return P.test === n ? 'neutral' : 'block';
        case 'ConditionalExpression': return P.test === n ? 'neutral' : 'block';
        case 'LogicalExpression': return P.operator !== '??' && P.left === n ? 'neutral' : 'block';
        case 'Property': case 'ArrayExpression': return 'block';            // stored: undefined would become NaN
        case 'MemberExpression': return P.computed && P.property === n ? (/nums|earr/.test(infer(P.object).k) ? 'strict' : 'neutral') : 'block';
        case 'CallExpression': {
            if (P.callee === n) return 'block';
            if (MATH_FN(P.callee)) return 'strict';
            const F = calleeFn(P.callee), k = P.arguments.indexOf(n), q = F && F.params[k];
            if (q && fin(q.tv.t).k === 'num') return 'neutral';
            if (q && q.weakJs && q.tv.t.k === 'any') return 'neutral';              // decided with that one
            return 'block';
        }
        default: return 'block';
    }
}
function paramDefaultT(F, i) {
    const p = F.node.params[i];
    if (p && p.type === 'AssignmentPattern') return infer(p.right);
    return T.js;                // missing argument: undefined
}

const inferring = new Set();
// Each function is walked once per pass (a call site reads the callee's types as they stand; the passes repeat until
// nothing changes). Walking the callee again at every call made the work grow with the call graph's paths.
let inferPass = 0;
function inferFn(F) {
    if (!F || inferring.has(F) || F._pass === inferPass) return;
    F._pass = inferPass;
    inferring.add(F);
    // a parameter with a default is a JS value: JS applies the default for undefined, passed or left out, and a
    // number could not tell undefined from NaN
    F.node.params.forEach((p, i) => { if (p.type === 'AssignmentPattern' && F.params[i]) { infer(p.right); F.params[i].tv.add(T.js); } });
    if (F.isArrowExpr) { const t = infer(F.node.body); F.hasReturnValue = true; F.ret.add(t); }
    else inferStmts(F.node.body.body, F);
    if (F.hasReturnValue && F.hasBareReturn) F.ret.add(T.js);
    if (F.node.async) { F.hasReturnValue = true; F.ret.add(T.js); }        // an async function returns a promise
    inferring.delete(F);
}
function inferStmts(ss, F) { for (const s of ss) inferStmt(s, F); }
function inferStmt(s, F) {
    if (!s) return;
    switch (s.type) {
        case 'VariableDeclaration':
            for (const d of s.declarations) {
                if (d.id.type === 'Identifier') {
                    const b = d.id._b;
                    if (b && b.fnNode === d.init) { inferFn(d.init._fn); continue; }
                    if (d.init && d.init.type === 'NewExpression' && /^(Float|Int|Uint)\w*Array$/.test(d.init.callee.name || '')) b.typedArr = true;   // stores always become numbers
                    if (d.init) b.tv.add(infer(d.init)); else b.tv.add(s.kind === 'var' ? T.any : T.any);
                } else { if (d.init) infer(d.init); for (const id of patternNames(d.id, [])) if (id._b) id._b.tv.add(destructT(d.id, id, d.init)); }
            }
            return;
        case 'FunctionDeclaration': inferFn(s._fn); return;
        case 'ReturnStatement': if (F.isUnit) { return; } if (s.argument) { F.hasReturnValue = true; F.ret.add(infer(s.argument)); } else F.hasBareReturn = true; return;
        case 'ExpressionStatement': infer(s.expression); return;
        case 'IfStatement': infer(s.test); inferStmt(s.consequent, F); inferStmt(s.alternate, F); return;
        case 'BlockStatement': inferStmts(s.body, F); return;
        case 'ForStatement': inferStmt(s.init && s.init.type === 'VariableDeclaration' ? s.init : null, F); if (s.init && s.init.type !== 'VariableDeclaration') infer(s.init);
            infer(s.test); infer(s.update); inferStmt(s.body, F); return;
        case 'ForOfStatement': case 'ForInStatement': {
            const o = infer(s.right);
            const elT = s.type === 'ForInStatement' ? T.js : o.k === 'nums' ? T.num : T.js;
            const left = s.left.type === 'VariableDeclaration' ? s.left.declarations[0].id : s.left;
            if (left.type === 'Identifier') assignTo(left, elT); else for (const id of patternNames(left, [])) if (id._b) id._b.tv.add(T.js);
            inferStmt(s.body, F); return;
        }
        case 'WhileStatement': case 'DoWhileStatement': infer(s.test); inferStmt(s.body, F); return;
        case 'LabeledStatement': inferStmt(s.body, F); return;
        case 'TryStatement': inferStmt(s.block, F); if (s.handler) { for (const id of patternNames(s.handler.param, [])) if (id._b) id._b.tv.add(T.js); inferStmt(s.handler.body, F); } inferStmt(s.finalizer, F); return;
        case 'SwitchStatement': infer(s.discriminant); for (const c of s.cases) { if (c.test) infer(c.test); inferStmts(c.consequent, F); } return;
        case 'ThrowStatement': infer(s.argument); return;
        case 'ClassDeclaration': {           // a class is a JS value; its methods are called with anything
            if (s.id._b) s.id._b.tv.add(T.js);
            for (const m of s.body.body) if (m.type === 'MethodDefinition' && m.value._fn) { markEscape(m.value._fn); inferFn(m.value._fn); }
            return;
        }
        default: return;
    }
}
function destructT(pattern, id, init) {
    if (!init) return T.js;
    const t = infer(init);
    if (pattern.type === 'ArrayPattern' && t.k === 'nums' && pattern.elements.every(e => e && e.type === 'Identifier')) return T.num;
    return T.js;
}

// ------------------------------------------------------------------ emission
const IND = '    ';
let tmpN = 0;
const tmp = p => `${p || '_t'}${++tmpN}`;
function num(v) {
    if (Number.isNaN(v)) return 'Double.nan';
    if (!Number.isFinite(v)) return v > 0 ? 'Double.infinity' : '-Double.infinity';
    let s = String(v);
    if (!/[.e]/.test(s)) s += '.0';
    return s.startsWith('-') ? `(${s})` : s;
}
function str(s) { return 'JS.str(' + JSON.stringify(s).replace(/\\u([0-9a-fA-F]{4})/g, '\\u{$1}') + ')'; }
// a literal property name as a JSName (JSRuntime.swift): jn_ plus the name, other than letters and digits written
// _<hex>_ (so _ too, and the spelling reads back); nameDecls declares each one a file uses, once
function jsName(s) { return 'jn_' + [...s].map(c => /[A-Za-z0-9]/.test(c) ? c : '_' + c.codePointAt(0).toString(16) + '_').join(''); }
function nameDecls(code) {
    const seen = new Set(code.match(/\bjn_[A-Za-z0-9_]+/g) || []);
    if (!seen.size) return code;
    const decl = [...seen].sort().map(m => `fileprivate let ${m} = JSName(${swiftStrLit(m.slice(3).replace(/_([0-9a-f]+)_/g, (_, h) => String.fromCodePoint(parseInt(h, 16))))})`);
    return code + '\n// the property names this file reads by id (JSRuntime.swift JSName)\n' + decl.join('\n') + '\n';
}
function swiftStrLit(s) { return JSON.stringify(s).replace(/\\u([0-9a-fA-F]{4})/g, '\\u{$1}'); }

// convert code of type `from` to type `to`
function conv(e, to) {
    const from = fin(e.t), t = fin(to);
    if (from.k === t.k && (from.k !== 'unit' || from.name === t.name)) return e.code;
    const c = e.code;
    switch (t.k) {
        case 'num': return from.k === 'js' ? `${paren(c)}.n` : from.k === 'bool' ? `(${c} ? 1.0 : 0.0)` : from.k === 'void' ? `{ ${c}; return Double.nan }()` : `${paren(c)}.length`;
        case 'bool': return from.k === 'num' ? `jsTruthy(${c})` : from.k === 'js' ? `${paren(c)}.truthy` : from.k === 'nums' ? 'true' : `{ ${c}; return false }()`;
        case 'js': if (from.k === 'nums' && c === 'JSNums()') return 'JS.array([])';   // an empty [] held as a JS value may get objects pushed into it
            return from.k === 'num' ? `JS.num(${c})` : from.k === 'bool' ? `JS.bool(${c})` : from.k === 'nums' ? `JS.nums(${c})` : from.k === 'void' ? `{ ${c}; return JS.undefined }()` : `JS.undefined /* ${from.k} */`;
        case 'nums': return from.k === 'js' ? `${paren(c)}.asNums` : `JSNums()`;
        case 'void': return c;
    }
    return c;
}
const paren = c => /^[\w.]+$|^\(.*\)$|^\w+\(.*\)$/.test(c) && balanced(c) ? c : `(${c})`;
function balanced(c) { let d = 0; for (const ch of c) { if (ch === '(') d++; else if (ch === ')') { d--; if (d < 0) return false; } } return d === 0 && !(c.startsWith('(') && !wrapsWhole(c)); }
function wrapsWhole(c) { let d = 0; for (let i = 0; i < c.length; i++) { if (c[i] === '(') d++; else if (c[i] === ')') { d--; if (d === 0 && i < c.length - 1) return false; } } return true; }

function cond(n) {                          // an expression as a Swift Bool
    if (n.type === 'LogicalExpression' && n.operator !== '??') { const rc = cond(n.right); return tryAround(`(${cond(n.left)} ${n.operator} ${rc})`, rc); }
    if (n.type === 'UnaryExpression' && n.operator === '!') return `!${paren(cond(n.argument))}`;
    const c = conv(ex(n), T.bool);
    return c.startsWith('{') ? `(${c})` : c;            // if { ... }() { would read the closure as the if's body
}

// a let or const of a loop that a closure captures: JS makes a new one each iteration, so it is a Swift variable
// declared where the JS one is (inside the loop) and not with the function's other variables
function perIter(b) {
    return !!(b && b.captured && !b.capturedByDecl && b.scope.inLoop && (b.kind === 'let' || b.kind === 'const') && !bindingFn(b) && b.scope !== b.scope.fnScope);
}
function bindingName(b) {
    if (!b.swift) b.swift = swiftName(b.name);
    return b.swift;
}
function fnValue(F, b) {                     // a typed function as a JS value
    if (b && b.propSet) return bindingName(b) + '_v';
    return wrapFn(F, b ? bindingName(b) : null);
}
function wrapFn(F, callName) {
    // JS.fn { a in ... }: arguments arrive as JS, the typed function is called
    const args = F.params.map((p, i) => p ? conv({ code: `(jsA.count > ${i} ? jsA[${i}] : JS.undefined)`, t: T.js }, fin(p.tv.t)) : `(jsA.count > ${i} ? jsA[${i}] : JS.undefined)`);
    const call = (F.mayThrow ? 'try ' : '') + `${callName}(${args.join(', ')})`;
    const rt = F.hasReturnValue ? fin(F.ret.t) : T.void;
    const head = F.mayThrow ? 'jsFnT { [self] (jsA: [JS]) throws -> JS in' : 'JS.fn { [self] (jsA: [JS]) -> JS in';
    return `${head} ${rt.k === 'void' ? call + '; return JS.undefined' : 'return ' + conv({ code: call, t: rt }, T.js)} }`;
}

function ex(n) {                             // -> { code, t }
    switch (n.type) {
        case 'Literal':
            if (typeof n.value === 'number') return { code: num(n.value), t: T.num };
            if (typeof n.value === 'boolean') return { code: String(n.value), t: T.bool };
            if (n.value === null) return { code: 'JS.null', t: T.js };
            if (typeof n.value === 'string') return { code: str(n.value), t: T.js };
            if (n.regex) return { code: `jsRegExp(${swiftStrLit(n.regex.pattern)}, ${swiftStrLit(n.regex.flags)})`, t: T.js };
            return unsupported(n, 'literal');
        case 'TemplateLiteral': {
            let parts = [];
            n.quasis.forEach((q, i) => { if (q.value.cooked) parts.push(str(q.value.cooked)); if (i < n.expressions.length) parts.push(conv(ex(n.expressions[i]), T.js)); });
            if (!parts.length) return { code: str(''), t: T.js };
            if (!n.quasis[0].value.cooked) parts.unshift(str(''));
            return { code: parts.reduce((a, b) => `jsAddJ(${a}, ${b})`), t: T.js };
        }
        case 'Identifier': {
            const b = n._b;
            if (n._weakOf) return { code: `${bindingName(n._weakOf)}_wk.v`, t: T.js };     // markWeakSelf
            if (!b) {
                if (n.name === 'undefined') return { code: 'JS.undefined', t: T.js };
                if (n.name === 'NaN') return { code: 'Double.nan', t: T.num };
                if (n.name === 'Infinity') return { code: 'Double.infinity', t: T.num };
                const g = MAP.globalValue(n.name);
                if (g) return g;
                return { code: hostGlobal(n), t: T.js };
            }
            if (b.unit) return { code: bindingName(b), t: unitT(b.unit) };
            const F = bindingFn(b);
            if (F) return { code: fnValue(F, b), t: T.js };
            return { code: bindingName(b), t: fin(b.tv.t) };
        }
        case 'ArrayExpression': {
            const t = infer(n);
            if (t.k === 'earr') return { code: 'JSNums()', t: T.nums };
            if (t.k === 'nums') {
                if (n.elements.length === 1 && n.elements[0].type === 'SpreadElement') {
                    const a = n.elements[0].argument;
                    if (spreadRange(a)) return { code: `jsNumsRange(${conv(ex(a.callee.object.arguments[0]), T.num)})`, t: T.nums };
                    return { code: `JSNums(${paren(conv(ex(a), T.nums))}.a)`, t: T.nums };
                }
                if (n.elements.some(e => e.type === 'SpreadElement')) {
                    const parts = n.elements.map(e => e.type === 'SpreadElement' ? (spreadRange(e.argument) ? `jsNumsRange(${conv(ex(e.argument.callee.object.arguments[0]), T.num)}).a` : `${paren(conv(ex(e.argument), T.nums))}.a`) : `[${conv(ex(e), T.num)}]`);
                    return { code: `JSNums(jsCatD(${parts.join(', ')}))`, t: T.nums };
                }
                return { code: `JSNums([${n.elements.map(e => conv(ex(e), T.num)).join(', ')}])`, t: T.nums };
            }
            if (n.elements.some(e => e && e.type === 'SpreadElement')) {
                const parts = n.elements.map(e => e && e.type === 'SpreadElement' ? `jsIter(${conv(ex(e.argument), T.js)})` : `[${e ? conv(ex(e), T.js) : 'JS.undefined'}]`);
                return { code: `JS.array(jsCat(${parts.join(', ')}))`, t: T.js };
            }
            const els = n.elements.map(e => e ? conv(ex(e), T.js) : 'JS.undefined');
            if (heavyLiteral(els)) return { code: `{ () -> JS in var jsL = [JS](); jsL.reserveCapacity(${els.length}); ${els.map(e => `jsL.append(${e})`).join('; ')}; return JS.array(jsL) }()`, t: T.js };
            return { code: `JS.array([${els.join(', ')}])`, t: T.js };
        }
        case 'ObjectExpression': {
            const ps = [];
            if (n.properties.some(p => p.type === 'SpreadElement' || p.computed)) {
                // {...a, [k]: v}: built in order, as JS does
                const st = n.properties.map(p => p.type === 'SpreadElement' ? `jsCopyProps(jsO, ${conv(ex(p.argument), T.js)})`
                    : `jsO[${p.computed ? paren(conv(ex(p.key), T.js)) + '.s' : swiftStrLit(p.key.type === 'Identifier' ? p.key.name : String(p.key.value))}] = ${conv(ex(p.value), T.js)}`);
                return { code: `{ () -> JS in let jsO = JSObject(); ${st.join('; ')}; return JS.obj(jsO) }()`, t: T.js };
            }
            // keys by interned name (jn_, as property reads are), unless one is an array index (JS orders those first)
            const keyOf = p => p.key.type === 'Identifier' ? p.key.name : String(p.key.value);
            const named = n.properties.every(p => !/^(0|[1-9][0-9]*)$/.test(keyOf(p)));
            for (const p of n.properties) {
                const k = keyOf(p);
                ps.push([named ? jsName(k) : swiftStrLit(k), conv(ex(p.value), T.js)]);
            }
            if (heavyLiteral(ps.map(x => x[1]))) return { code: `{ () -> JS in let jsO = JSObject(); ${ps.map(([k, v]) => `jsO[${k}] = ${v}`).join('; ')}; return JS.obj(jsO) }()`, t: T.js };
            if (named && ps.length) return { code: `JS.object(names: [${ps.map(([k, v]) => `(${k}, ${v})`).join(', ')}])`, t: T.js };
            return { code: `JS.object([${ps.map(([k, v]) => `(${k}, ${v})`).join(', ')}])`, t: T.js };
        }
        case 'FunctionExpression': case 'ArrowFunctionExpression': {
            const F = n._fn;
            return { code: closureValue(F), t: T.js };
        }
        case 'UnaryExpression': {
            const op = n.operator;
            if (op === '!') return { code: `!${paren(cond(n.argument))}`, t: T.bool };
            if (op === 'typeof') return { code: `JS.str(${paren(conv(ex(n.argument), T.js))}.typeOf)`, t: T.js };
            if (op === 'void') return { code: `{ _ = ${conv(ex(n.argument), T.js)}; return JS.undefined }()`, t: T.js };
            if (op === 'delete') {
                const m = n.argument; if (m.type !== 'MemberExpression') return unsupported(n, 'delete');
                const o = ex(m.object); if (fin(o.t).k !== 'js') return unsupported(n, 'delete on a non-object');
                return { code: `{ ${paren(o.code)}.asObj?.delete(${memberKey(m)}.s); return true }()`, t: T.bool };
            }
            const a = conv(ex(n.argument), T.num);
            if (op === '-') return { code: `jsNeg(${a})`, t: T.num };
            if (op === '+') return { code: a, t: T.num };
            if (op === '~') return { code: `jsBitNot(${a})`, t: T.num };
            return unsupported(n, 'unary ' + op);
        }
        case 'UpdateExpression': {
            const pre = n.prefix, inc = n.operator === '++';
            const lv = lvalue(n.argument);
            if (!lv) return unsupported(n, 'update target');
            if (lv.t.k === 'num' && lv.inout) return { code: `${pre ? (inc ? 'jsPreInc' : 'jsPreDec') : (inc ? 'jsPostInc' : 'jsPostDec')}(&${lv.code})`, t: T.num, stmt: `${lv.code} ${inc ? '+=' : '-='} 1` };
            // a JS slot: read, write back
            const t = tmp();
            const read = conv({ code: lv.code, t: lv.t }, T.num);
            return { code: `{ let ${t} = ${read}; ${lv.code} = ${conv({ code: `${t} ${inc ? '+' : '-'} 1`, t: T.num }, lv.t)}; return ${pre ? `${t} ${inc ? '+' : '-'} 1` : t} }()`, t: T.num };
        }
        case 'BinaryExpression': return binary(n);
        case 'LogicalExpression': {
            const a = ex(n.left), b = ex(n.right), t = infer(n);
            if (n.operator === '??') { if (fin(a.t).k === 'num') return a; const bc = conv(b, T.js); return { code: tryAround(`jsNullish(${conv(a, T.js)}, ${bc})`, bc), t: T.js }; }
            if (t.k === 'bool') return { code: tryAround(`(${a.code} ${n.operator} ${b.code})`, b.code), t: T.bool };
            if (t.k === 'num') return { code: tryAround(`${n.operator === '||' ? 'jsOrN' : 'jsAndN'}(${a.code}, ${b.code})`, b.code), t: T.num };
            { const bc = conv(b, T.js); return { code: tryAround(`${n.operator === '||' ? 'jsOr' : 'jsAnd'}(${conv(a, T.js)}, ${bc})`, bc), t: T.js }; }
        }
        case 'ConditionalExpression': {
            const t = fin(infer(n));
            return { code: `(${cond(n.test)} ? ${conv(ex(n.consequent), t)} : ${conv(ex(n.alternate), t)})`, t };
        }
        case 'AssignmentExpression': {
            const s = assignment(n);
            return { code: `{ ${s.stmt}; return ${s.value} }()`, t: s.t, stmt: s.stmt };
        }
        case 'SequenceExpression': {
            const parts = n.expressions.map(ex);
            const last = parts.pop();
            return { code: `{ ${parts.map(p => p.stmt || `_ = ${p.code}`).join('; ')}; return ${last.code} }()`, t: last.t };
        }
        case 'MemberExpression': return member(n);
        case 'CallExpression': return call(n);
        case 'NewExpression': {
            const args = n.arguments.map(a => a.type === 'SpreadElement' ? null : ex(a));
            if (args.includes(null)) return unsupported(n, 'spread in new');
            const m = MAP.construct(n, args.map(a => fin(a.t)), args);
            if (m && m.code) return m;
            // anything else is constructed by its value: the host's constructors (Image, WebSocket, Promise ...) are
            // functions on jsGlobal that return the new object
            if (n.callee.type === 'Identifier' && n.callee._b && bindingFn(n.callee._b)) return unsupported(n, 'new ' + n.callee.name + ' (a constructor function)');
            if (n.callee.type === 'Identifier' && /^(BigInt|BigUint)\w*Array$/.test(n.callee.name)) return unsupported(n, 'new ' + n.callee.name);
            return tryDyn({ code: `jsConstruct(${conv(ex(n.callee), T.js)}, [${args.map(a => conv(a, T.js)).join(', ')}])`, t: T.js });
        }
        case '_Code': return { code: n.code, t: n.t };
        case 'AwaitExpression': return { code: `(try await jsAwait(${conv(ex(n.argument), T.js)}))`, t: T.js };
        case 'ChainExpression': return ex(n.expression);       // each o?.p link below gives undefined when o is nullish
        case 'ThisExpression':
            if (thisDyn) return { code: 'jsThisD', t: T.js };
            return thisDepth ? { code: 'JS.obj(jsThis)', t: T.js } : unsupported(n, 'this outside a class');
        default: return unsupported(n, n.type);
    }
}

// Swift type-checks a literal as one expression; with closures or nested literals inside, a big one takes it too
// long. Those are built one statement at a time instead.
function heavyLiteral(parts) {
    const fns = parts.filter(p => p.includes('JS.fn {')).length, nested = parts.filter(p => /JS\.(object|array)\(/.test(p)).length;
    return fns > 0 && parts.length > 1 || nested > 3 || parts.length > 24;
}

// the language's namespaces (Math.floor, Object.keys): not values of their own, the mapping table writes them
const NAMESPACES = new Set(['Math', 'Object', 'Array', 'Number', 'String', 'JSON', 'Date', 'performance', 'console']);
// what the table does not map is read from the runtime's object of that name (jsNS_Object ..., JSStd.swift)
function nsObj(n) { return n.type === 'Identifier' && !n._b && NAMESPACES.has(n.name) ? { code: 'jsNS_' + n.name, t: T.js } : null; }
function memberKey(m) { return m.computed ? conv(ex(m.property), T.js) : str(m.property.name); }

function member(n) {
    if (n._constNum !== undefined) return { code: num(n._constNum), t: T.num };
    if (n.optional) {
        const o = conv(ex(n.object), T.js), t = tmp();
        const rest = member({ ...n, optional: false, object: { type: '_Code', code: t, t: T.js } });
        return { code: `{ () -> JS in let ${t} = ${o}; return ${t}.isNullish ? JS.undefined : ${conv(rest, T.js)} }()`, t: T.js };
    }
    const prop = n.computed ? null : n.property.name;
    const o = nsObj(n.object) || ex(n.object), ot = fin(o.t);
    if (ot.k === 'unit') {
        const u = unitByName(ot.name), b = u && u.scope.vars.get(prop);
        if (!b) return unsupported(n, `${ot.name} has no ${prop}`);
        const F = bindingFn(b);
        if (F) return { code: wrapFn(F, `${o.code}.${bindingName(b)}`), t: T.js };
        return { code: `${o.code}.${bindingName(b)}`, t: fin(b.tv.t) };
    }
    const m = MAP.member(n.object, prop, ot, n, o, n.computed ? ex(n.property) : null);
    if (m && m.code) return m;
    if (ot.k === 'nums') {
        if (prop === 'length') return { code: `${paren(o.code)}.length`, t: T.num };
        if (n.computed) return { code: `${paren(o.code)}[${conv(ex(n.property), T.num)}]`, t: T.num };
        return { code: `${paren(conv(o, T.js))}[${swiftStrLit(prop)}]`, t: T.js };      // .buffer, .byteLength: the runtime's
    }
    if (ot.k === 'num' || ot.k === 'bool') return { code: `${conv(o, T.js)}[${memberKey(n)}]`, t: T.js };
    return { code: `${paren(o.code)}[${n.computed ? numberKey(n.property) : jsName(prop)}]`, t: T.js };
}
// a computed key: numbers index natively (subscript Double), anything else is a JS key
function numberKey(p) { const e = ex(p); return fin(e.t).k === 'num' ? e.code : conv(e, T.js); }

// an assignable place: { code, t, inout }
function lvalue(n) {
    if (n.type === 'Identifier') {
        const b = n._b; if (!b) return { code: hostGlobal(n), t: T.js, inout: false };
        return { code: bindingName(b), t: fin(b.tv.t), inout: true };
    }
    if (n.type === 'MemberExpression') {
        const o = ex(n.object), ot = fin(o.t);
        if (ot.k === 'unit') { const u = unitByName(ot.name), b = u && u.scope.vars.get(n.property.name); return b ? { code: `${o.code}.${bindingName(b)}`, t: fin(b.tv.t), inout: true } : null; }
        // a typed array's named property (M.col = c): kept by the runtime with the array (JSNums.props)
        if (ot.k === 'nums') { if (!n.computed) return { code: `JS.nums(${o.code})[${jsName(n.property.name)}]`, t: T.js, inout: false }; return { code: `${paren(o.code)}[${conv(ex(n.property), T.num)}]`, t: T.num, inout: true }; }
        if (ot.k === 'js') return { code: `${paren(o.code)}[${n.computed ? numberKey(n.property) : jsName(n.property.name)}]`, t: T.js, inout: false };
        if (n.object.type === 'Identifier' && n.object._b && bindingFn(n.object._b)) return { code: `${bindingName(n.object._b)}_v[${memberKey(n)}]`, t: T.js, inout: false };
        return null;
    }
    return null;
}

const NUM_OPS = { '-': 'jsSub', '*': 'jsMul', '/': 'jsDiv', '%': 'jsMod', '**': 'jsPow', '|': 'jsBitOr', '&': 'jsBitAnd', '^': 'jsBitXor', '<<': 'jsShl', '>>': 'jsShr', '>>>': 'jsUshr' };
function binary(n) {
    const op = n.operator;
    const a = ex(n.left), b = ex(n.right), at = fin(a.t), bt = fin(b.t);
    const numeric = t => t.k === 'num' || t.k === 'bool';
    if (op === '+') {
        if (numeric(at) && numeric(bt)) return { code: `jsAdd(${conv(a, T.num)}, ${conv(b, T.num)})`, t: T.num };
        return { code: `jsAddJ(${conv(a, T.js)}, ${conv(b, T.js)})`, t: T.js };
    }
    if (NUM_OPS[op]) return { code: `${NUM_OPS[op]}(${conv(a, T.num)}, ${conv(b, T.num)})`, t: T.num };
    if (/^(<|>|<=|>=)$/.test(op)) {
        if (at.k === 'js' && bt.k === 'js') { const sw = op === '<' ? `jsLess(${a.code}, ${b.code})` : op === '>' ? `jsLess(${b.code}, ${a.code})` : op === '<=' ? `jsLessEq(${a.code}, ${b.code})` : `jsLessEq(${b.code}, ${a.code})`; return { code: sw, t: T.bool }; }
        const lit = c => /^-?[0-9.]+(e[-+]?[0-9]+)?$/.test(c) ? `Double(${c})` : c;      // 10.0 < 9.0 alone is ambiguous to Swift
        return { code: `(${lit(conv(a, T.num))} ${op} ${conv(b, T.num)})`, t: T.bool };
    }
    if (/^(===|!==|==|!=)$/.test(op)) {
        const neg = op[0] === '!', strict = op.length === 3;
        const isNullLit = x => x.type === 'Literal' && x.value === null || x.type === 'Identifier' && x.name === 'undefined' && !x._b;
        if (!strict && (isNullLit(n.right) || isNullLit(n.left))) {
            const other = isNullLit(n.right) ? a : b;
            if (fin(other.t).k !== 'js') return { code: neg ? 'true' : 'false', t: T.bool };
            return { code: `${neg ? '!' : ''}${paren(other.code)}.isNullish`, t: T.bool };
        }
        if (at.k === bt.k && (at.k === 'num' || at.k === 'bool')) return { code: `(${a.code} ${neg ? '!=' : '=='} ${b.code})`, t: T.bool };
        if (at.k === 'nums' && bt.k === 'nums') return { code: `(${a.code} ${neg ? '!==' : '==='} ${b.code})`, t: T.bool };
        const f = strict ? 'jsStrictEq' : 'jsLooseEq';
        return { code: `${neg ? '!' : ''}${f}(${conv(a, T.js)}, ${conv(b, T.js)})`, t: T.bool };
    }
    if (op === 'instanceof') return { code: `jsInstanceOf(${conv(a, T.js)}, ${swiftStrLit(n.right.type === 'Identifier' ? n.right.name : '?')})`, t: T.bool };
    if (op === 'in') return { code: `(${paren(conv(b, T.js))}.asObj?.has(${paren(conv(a, T.js))}.s) == true)`, t: T.bool };
    return unsupported(n, 'operator ' + op);
}

function assignment(n) {
    const op = n.operator;
    if (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern') {
        const t = tmp(), r = ex(n.right);
        return { stmt: [`let ${t}: ${swiftType(fin(r.t))} = ${conv(r, fin(r.t))}`].concat(destructure(n.left, { code: t, t: fin(r.t) })).join('; '), value: t, t: fin(r.t) };
    }
    const lv = lvalue(n.left);
    if (!lv) { const u = unsupported(n, 'assignment target'); return { stmt: `_ = ${u.code}`, value: 'JS.undefined', t: T.js }; }
    if (op === '=') { const v = conv(ex(n.right), lv.t); return { stmt: `${lv.code} = ${v}`, value: lv.code, t: lv.t }; }
    if (op === '||=' || op === '&&=' || op === '??=') {
        const kind = op === '||=' ? `!${paren(conv({ code: lv.code, t: lv.t }, T.bool))}` : op === '&&=' ? conv({ code: lv.code, t: lv.t }, T.bool) : (lv.t.k === 'js' ? `${paren(lv.code)}.isNullish` : 'false');
        return { stmt: `if ${kind} { ${lv.code} = ${conv(ex(n.right), lv.t)} }`, value: lv.code, t: lv.t };
    }
    const bop = op.slice(0, -1);
    const fake = { type: 'BinaryExpression', operator: bop, left: n.left, right: n.right, loc: n.loc };
    const v = binary(fake);
    return { stmt: `${lv.code} = ${conv(v, lv.t)}`, value: lv.code, t: lv.t };
}

// a parameter that is a pattern, a rest (...more) or has a default: bound from the Swift value `src`
function paramPattern(p, src) {
    if (p.type === 'RestElement') return bindPattern(p.argument, { code: src, t: T.js });
    return bindPattern(p, { code: src, t: T.js });
}
function destructure(p, src) {
    const out = [];
    if (p.type === 'ArrayPattern') p.elements.forEach((e, i) => {
        if (!e) return;
        if (e.type === 'RestElement') {            // [a, ...rest] = list: the items from here on, as a new array
            out.push(...bindPattern(e.argument, { code: `JS.array(Array(jsIter(${conv(src, T.js)}).dropFirst(${i})))`, t: T.js }));
            return;
        }
        const item = src.t.k === 'nums' ? { code: `${src.code}[${i}.0]`, t: T.num } : { code: `${paren(conv(src, T.js))}[${i}.0]`, t: T.js };
        out.push(...bindPattern(e, item));
    });
    else if (p.type === 'ObjectPattern') for (const q of p.properties) {
        if (q.type === 'RestElement') {          // const { a, b, ...rest } = o: the other own properties
            const named = p.properties.filter(x => x.type !== 'RestElement').map(x => swiftStrLit(x.key.type === 'Identifier' ? x.key.name : String(x.key.value)));
            out.push(...bindPattern(q.argument, { code: `jsObjectRest(${conv(src, T.js)}, [${named.join(', ')}])`, t: T.js }));
            continue;
        }
        const k = q.key.type === 'Identifier' ? q.key.name : String(q.key.value);
        out.push(...bindPattern(q.value, { code: `${paren(conv(src, T.js))}[${str(k)}]`, t: T.js }));
    }
    return out;
}
function bindPattern(e, item) {
    if (e.type === 'Identifier') { const b = e._b; return [`${bindingName(b)} = ${conv(item, fin(b.tv.t))}`]; }
    if (e.type === 'AssignmentPattern') {           // a default: for undefined only (null stays null)
        const t = tmp();
        if (e.left.type !== 'Identifier') {
            return [`let ${t}: JS = { if case .undefined = $0 { return ${conv(ex(e.right), T.js)} }; return $0 }(${conv(item, T.js)})`, ...destructure(e.left, { code: t, t: T.js })];
        }
        const b = e.left._b;
        const dv = conv(ex(e.right), fin(b.tv.t));
        return [`let ${t} = ${conv(item, T.js)}`, `if case .undefined = ${t} { ${bindingName(b)} = ${dv} } else { ${bindingName(b)} = ${conv({ code: t, t: T.js }, fin(b.tv.t))} }`];
    }
    const t = tmp();
    return [`let ${t} = ${conv(item, T.js)}`, ...destructure(e, { code: t, t: T.js })];
}

// arguments with a spread (f(a, ...b)) as one Swift [JS]: [a] + jsIter(b)
function argList(args) {
    const parts = []; let run = [];
    const flush = () => { if (run.length) parts.push(`[${run.join(', ')}]`); run = []; };
    for (const a of args) {
        if (a.type === 'SpreadElement') { flush(); parts.push(`jsIter(${conv(ex(a.argument), T.js)})`); }
        else run.push(conv(ex(a), T.js));
    }
    flush();
    return parts.length > 1 ? `jsCat(${parts.join(', ')})` : parts.length ? parts[0] : '[JS]()';
}
function spreadCall(n) {
    const c = n.callee, list = () => argList(n.arguments);
    const m = c.type === 'MemberExpression' ? MAP.spreadCall(c, n) : null;
    if (m) return m;
    if (c.type === 'Identifier') {
        const b = c._b, F = b && bindingFn(b);
        if (F) return { code: `${paren(fnValue(F, b))}.callArgs(${list()})`, t: T.js };
        if (!b) return { code: `${hostGlobal(c)}.callArgs(${list()})`, t: T.js };
        return { code: `${paren(conv(ex(c), T.js))}.callArgs(${list()})`, t: T.js };
    }
    if (c.type === 'MemberExpression') {
        const o = nsObj(c.object) || ex(c.object), ot = fin(o.t);
        if (ot.k === 'js' || ot.k === 'nums') {
            const oc = conv(o, T.js);
            if (c.computed) return { code: `${paren(oc)}[${conv(ex(c.property), T.js)}].callArgs(${list()})`, t: T.js };
            return { code: `${paren(oc)}.methodArgs(${swiftStrLit(c.property.name)}, ${list()})`, t: T.js };
        }
    }
    return unsupported(n, 'spread in this call');
}

function call(n) {
    const r = call1(n);
    if (calleeFn(n.callee) && !n.arguments.some(a => a.type === 'SpreadElement')) return r;     // typed: tried by tryCall if it throws
    return tryDyn(r);
}
function call1(n) {
    const c = n.callee;
    if (n.arguments.some(a => a.type === 'SpreadElement')) return spreadCall(n);
    const F = calleeFn(c);
    if (F) {
        const restAt = F.node.params.findIndex(q => q.type === 'RestElement');
        const args = F.params.map((p, i) => {
            if (i === restAt) return `JS.array([${n.arguments.slice(i).map(a => conv(ex(a), T.js)).join(', ')}])`;   // ...rest: the others as an array
            const t = p ? fin(p.tv.t) : T.js;
            if (i < n.arguments.length) return conv(ex(n.arguments[i]), t);
            return t.k === 'num' ? 'Double.nan' : t.k === 'bool' ? 'false' : t.k === 'nums' ? 'JSNums()' : 'JS.undefined';
        });
        // arguments past the parameters are still evaluated
        const extra = restAt >= 0 ? [] : n.arguments.slice(F.params.length).map(a => ex(a));
        let fname;
        if (c.type === 'Identifier') fname = bindingName(c._b);
        else fname = `${ex(c.object).code}.${bindingName(unitByName(fin(ex(c.object).t).name).scope.vars.get(c.property.name))}`;
        const labels = args.join(', ');
        const rt = F.hasReturnValue ? fin(F.ret.t) : T.void;
        const code = tryCall(`${fname}(${labels})`, F, rt);
        if (extra.length) return { code: `{ ${extra.map(e => `_ = ${e.code}`).join('; ')}; return ${code} }()`, t: rt };
        return { code, t: rt };
    }
    if (c.type === 'MemberExpression') {
        const o = nsObj(c.object) || ex(c.object), ot = fin(o.t);
        const args = n.arguments.map(a => ex(a));
        const m = MAP.call(c.object, c.computed ? null : c.property.name, ot, args.map(a => fin(a.t)), n, o, args);
        if (m && m.code) return m;
        if (ot.k === 'js') {
            if (c.computed) return { code: `${paren(o.code)}[${conv(ex(c.property), T.js)}].callArgs([${args.map(a => conv(a, T.js)).join(', ')}])`, t: T.js };
            return { code: `${paren(o.code)}.method(${jsName(c.property.name)}${args.map(a => ', ' + conv(a, T.js)).join('')})`, t: T.js };
        }
        if ((ot.k === 'num' || ot.k === 'bool') && !c.computed) return { code: `${paren(conv(o, T.js))}.method(${swiftStrLit(c.property.name)}${args.map(a => ', ' + conv(a, T.js)).join('')})`, t: T.js };
        return unsupported(n, `method .${c.computed ? '[]' : c.property.name} on a ${ot.k} value`);
    }
    if (c.type === 'Identifier' && !c._b) {
        const args = n.arguments.map(a => ex(a));
        const g = MAP.global(c.name, args.map(a => fin(a.t)), n, args);
        if (g && g.code) return g;
        return { code: `${hostGlobal(c)}.call(${args.map(a => conv(a, T.js)).join(', ')})`, t: T.js };
    }
    const f = ex(c);
    const args = n.arguments.map(a => conv(ex(a), T.js));
    return { code: `${paren(conv(f, T.js))}.call(${args.join(', ')})`, t: T.js };
}

// ------------------------------------------------------------------ exceptions
// Which functions can throw: one with a throw, or a call that can (a typed function that can, or anything called
// through a JS value: a callback, a host method). Those are Swift throws functions; calls to them are tried.
const PURE_GLOBALS = new Set(['Number', 'String', 'Boolean', 'isNaN', 'isFinite', 'parseInt', 'parseFloat']);
const PURE_NEW = new Set(['Map', 'Set', 'WeakMap', 'WeakSet', 'Array', 'Object', 'Error', 'TypeError', 'RangeError', 'SyntaxError', 'Date',
    'Float32Array', 'Float64Array', 'Int8Array', 'Int16Array', 'Int32Array', 'Uint8Array', 'Uint8ClampedArray', 'Uint16Array', 'Uint32Array']);
function computeThrows(fns) {
    const isFnNode = n => /^(FunctionExpression|ArrowFunctionExpression|FunctionDeclaration|ClassDeclaration|ClassExpression)$/.test(n.type);
    const fnArg = a => /FunctionExpression|ArrowFunctionExpression/.test(a.type) || (a.type === 'Identifier' && a._b && bindingFn(a._b));
    for (const F of fns) {
        F.mayThrow = false; F.calls = [];
        let direct = false;
        const walk = n => {
            if (!n || typeof n.type !== 'string' || direct) return;
            if (isFnNode(n) && n !== F.node) return;
            if (n.type === 'ThrowStatement' || n.type === 'TaggedTemplateExpression') direct = true;
            else if (n.type === 'CallExpression') {
                const c = n.callee, G = calleeFn(c);
                if (G) { if (!G.node.async) F.calls.push(G); }
                else if (MATH_FN(c)) {}
                else if (c.type === 'Identifier' && !c._b && PURE_GLOBALS.has(c.name)) {}
                else if (c.type === 'MemberExpression' && c.object.type === 'Identifier' && !c.object._b && c.object.name === 'console') {}
                else if (c.type === 'MemberExpression' && /^(num|nums|bool|earr)$/.test(fin(infer(c.object)).k) && !n.arguments.some(fnArg)) {}
                else direct = true;
            } else if (n.type === 'NewExpression') {
                if (!(n.callee.type === 'Identifier' && !n.callee._b && PURE_NEW.has(n.callee.name))) direct = true;
            }
            for (const c of children(n)) walk(c);
        };
        for (const p of F.node.params) walk(p);
        walk(F.node.body);
        if (direct && !F.node.async) F.mayThrow = true;
    }
    for (let again = true; again;) {
        again = false;
        for (const F of fns) if (!F.mayThrow && !F.node.async && F.calls.some(G => G.mayThrow)) { F.mayThrow = true; again = true; }
    }
}
// whether the Swift code being written can throw (a throws function, an async body, the init's guarded statements)
let EMIT_THROWS = false;
function withThrows(v, f) { const o = EMIT_THROWS; EMIT_THROWS = v; try { return f(); } finally { EMIT_THROWS = o; } }
const DYN_CALL = /\.(method|methodArgs|callArgs|call)\(|jsConstruct\(|JSON|jsNS_/;
// a call through a JS value: an exception it held (jsPending) is raised here
function tryDyn(r) {
    if (!EMIT_THROWS || !r || !r.code || !DYN_CALL.test(r.code)) return r;
    return { ...r, code: `(try jsR(${r.code}))` };
}
// a call of a typed function that throws
function tryCall(code, F, rt) {
    if (!F.mayThrow) return code;
    if (EMIT_THROWS) return `(try ${code})`;
    const d = { num: 'Double.nan', bool: 'false', js: 'JS.undefined', void: '()', nums: 'JSNums()' }[rt.k];
    return d ? `jsPend(${d}, { try ${code} })` : `(try! ${code})`;
}
// Swift's && and || and the jsOr family take their right side as an autoclosure: a try inside needs one outside
const tryAround = (code, ...parts) => parts.some(p => /\btry\b/.test(p)) ? `(try ${code})` : code;

// ------------------------------------------------------------------ statements
function declaredBindings(F) {            // every binding a function owns (hoisted to its top), not nested functions'
    const out = [];
    (function walk(s) {
        for (const b of s.vars.values()) if (!out.includes(b)) out.push(b);
        for (const c of scopeKids.get(s) || []) if (c.fnScope === F.scope) walk(c);
    })(F.scope);
    return out;
}
const scopeKids = new Map();
function indexScopes(n, parentScope) {
    if (!n || typeof n !== 'object') return;
    let s = parentScope;
    if (n._scope && n._scope !== parentScope) { s = n._scope; if (!scopeKids.has(s.parent)) scopeKids.set(s.parent, []); if (!scopeKids.get(s.parent).includes(s)) scopeKids.get(s.parent).push(s); }
    if (n._fn) { const fs_ = n._fn.scope; if (!scopeKids.has(fs_.parent)) scopeKids.set(fs_.parent, []); if (!scopeKids.get(fs_.parent).includes(fs_)) scopeKids.get(fs_.parent).push(fs_); s = fs_; }
    for (const c of children(n)) indexScopes(c, s);
}

// unique Swift names inside one function: a nested block may reuse a JS name with another type
function nameBindings(list, taken) {
    for (const b of list) {
        let nm = swiftName(b.name), k = 2;
        while (taken.has(nm)) nm = swiftName(b.name).replace(/`/g, '') + '_' + k++;
        taken.add(nm); b.swift = nm;
    }
}

function defaultFor(t) { return { num: '0.0', bool: 'false', js: 'JS.undefined', nums: 'JSNums()', unit: null }[fin(t).k]; }
function varDecl(b) {
    const t = fin(b.tv.t);
    if (t.k === 'nums') return `var ${bindingName(b)}: JSNums! = nil`;
    if (t.k === 'unit') return `var ${bindingName(b)}: ${t.name}! = nil`;
    return `var ${bindingName(b)}: ${swiftType(t)} = ${defaultFor(t)}`;
}

function signature(F, name, taken) {
    const ps = F.params.map((p, i) => {
        if (!p) return `_ p${i}: JS`;
        const t = fin(p.tv.t);
        const d = F.node.params[i];
        return `_ ${bindingName(p)}: ${swiftType(t)}`;
    });
    const rt = F.hasReturnValue ? fin(F.ret.t) : T.void;
    return `func ${name}(${ps.join(', ')})${F.mayThrow ? ' throws' : ''}${rt.k === 'void' ? '' : ' -> ' + swiftType(rt)}`;
}

// a function declaration the code assigns to elsewhere is a JS variable; like any function declaration it holds its
// function from the top of its scope (hoisting), so the scope starts by storing it
function hoistedFnInits(bs, ind) {
    const out = bs.filter(b => b.fnNode && b.fnNode.type === 'FunctionDeclaration' && b.assigns > 0 && b.fnNode._fn)
        .map(b => `${ind}${bindingName(b)} = ${closureValue(b.fnNode._fn)}`);
    // one that also carries properties (frame.last = ...) is a function object too, made at the same time
    for (const b of bs) {
        const Fb = bindingFn(b);
        if (Fb && b.propSet && b.fnNode && b.fnNode.type === 'FunctionDeclaration') out.push(`${ind}${bindingName(b)}_v = ${wrapFn(Fb, bindingName(b))}`);
    }
    return out;
}
// a function body: hoisted variables, nested functions, then the statements
function body(F, ind, isUnitTop) {
    const lines = [];
    const own = declaredBindings(F).filter(b => !F.params.includes(b));
    const taken = new Set(F.params.filter(Boolean).map(bindingName));
    nameBindings(own, taken);
    // parameters are constants in Swift: shadow the ones that are assigned or have a default
    F.params.forEach((p, i) => {
        if (!p) return;
        const d = F.node.params[i], dflt = d && d.type === 'AssignmentPattern';
        if (p.assigns > 0 || dflt) lines.push(`${ind}var ${bindingName(p)} = ${bindingName(p)}`);
        if (dflt) lines.push(`${ind}if case .undefined = ${bindingName(p)} { ${bindingName(p)} = ${conv(ex(d.right), T.js)} }`);
    });
    // destructured parameters
    for (const b of own) {
        const Fb = bindingFn(b);
        if (Fb) { if (b.propSet) lines.push(`${ind}var ${bindingName(b)}_v: JS = JS.undefined`); continue; }
        if (!perIter(b)) lines.push(ind + varDecl(b));
    }
    F.node.params.forEach((p, i) => { if (!F.params[i]) lines.push(...paramPattern(p, `p${i}`).map(s => ind + s)); });
    for (const b of own) { const Fb = bindingFn(b); if (Fb) lines.push(...funcDecl(Fb, bindingName(b), ind)); }
    lines.push(...hoistedFnInits(own, ind));
    if (F.isArrowExpr) {
        const rt = fin(F.ret.t);
        lines.push(`${ind}return ${conv(ex(F.node.body), rt)}`);
    } else for (const s of F.node.body.body) lines.push(...stmt(s, ind, F));
    return lines;
}
function funcDecl(F, name, ind) {
    return withThrows(!!(F.mayThrow || F.node.async), () => funcDecl1(F, name, ind));
}
// functions the host may serve itself or follow (JSPort's jsHostHook): before the body, a host hook that returns
// true has done the function's work (the livery textures, from the disk: JSLiveryCache); after it, one sees the result
const HOST_HOOKS = new Set(['lvTexPaint']);
function hostHookLines(F, ind) {
    const nm = F.node.id && F.node.id.name;
    if (!nm || !HOST_HOOKS.has(nm)) return [];
    if (F.hasReturnValue || F.node.async) throw new Error('js2swift: a host hook needs a function that returns nothing: ' + nm);
    const args = F.params.map(p => p ? conv({ code: bindingName(p), t: fin(p.tv.t) }, T.js) : 'JS.undefined').join(', ');
    return [`${ind}if jsHostHook("${nm}", [${args}]) { return }`, `${ind}defer { jsHostHookAfter("${nm}", [${args}]) }`];
}
// a plane's skin and fin painters (apSkinTex, akTailTex, ...): what each paints is the same for a build and the
// livery it paints (lvId of its kind, the one lvGet it reads), so the host may hand back a canvas it kept (on the
// disk, JSLiveryCache) instead of painting. Emitted as the function, which asks the host first and tells it what
// the body painted, around the body (name_hostBody)
// (and hqCabBuild: a plane's high graphics cabin, the same for a build, its kind and its livery)
const HOST_VALUE_HOOK = /^([a-z]{2}(Skin|Tail)Tex|hqCabBuild)$/;
function hostValueHookKind(F) {
    const kinds = new Set(), seen = new Set();
    (function walk(n) {
        if (!n || typeof n !== 'object' || seen.has(n)) return;
        seen.add(n);
        if (Array.isArray(n)) { n.forEach(walk); return; }
        if (typeof n.type !== 'string') return;
        if (n.type === 'CallExpression' && n.callee && n.callee.type === 'Identifier' && n.callee.name === 'lvGet' && n.arguments.length === 1 && n.arguments[0].type === 'Literal' && typeof n.arguments[0].value === 'string') kinds.add(n.arguments[0].value);
        for (const k in n) if (k !== 'parent' && k !== 'tv' && n[k] && typeof n[k] === 'object') walk(n[k]);
    })(F.node.body);
    return kinds.size === 1 ? [...kinds][0] : null;
}
function hostValueHook(F, name, ind) {
    const nm = F.node.id && F.node.id.name;
    if (!nm || name !== nm || !HOST_VALUE_HOOK.test(nm) || F.node.async || !F.hasReturnValue || swiftType(fin(F.ret.t)) !== 'JS') return null;
    const kind = nm === 'hqCabBuild' ? null : hostValueHookKind(F);    // (hqCabBuild is given its livery: its arguments say it all)
    if (!kind && nm !== 'hqCabBuild') throw new Error('js2swift: a skin or fin painter that reads no one livery kind: ' + nm);
    const args = F.params.map(p => p ? conv({ code: bindingName(p), t: fin(p.tv.t) }, T.js) : 'JS.undefined').join(', ');
    const call = F.params.map((p, i) => p ? bindingName(p) : `p${i}`).join(', '), t = F.mayThrow ? 'try ' : '', I2 = ind + IND;
    return [`${ind}${signature(F, name)} {`,
        `${I2}let hk: [JS] = [${args}${kind ? `${args ? ', ' : ''}lvId(.str(${JSON.stringify(kind)}))` : ''}]`,
        `${I2}if let r = jsHostHookValue("${nm}", hk) { return r }`,
        `${I2}let r = ${t}${nm}_hostBody(${call})`,
        `${I2}jsHostHookResult("${nm}", hk, r)`,
        `${I2}return r`,
        `${ind}}`,
        ...funcDecl1(F, nm + '_hostBody', ind)];
}
function funcDecl1(F, name, ind) {
    const hv = hostValueHook(F, name, ind);
    if (hv) return hv;
    const out = [`${ind}${signature(F, name)} {`, ...hostHookLines(F, ind + IND)];
    if (F.node.async) {
        // the body runs as a task on the main actor; the caller gets its promise at once
        const b = body(F, ind + IND + IND);
        out.push(`${ind}${IND}return jsAsync { [self] () async throws -> JS in`, ...asyncIifes(b.join('\n')).split('\n'), `${ind}${IND}${IND}return JS.undefined`, `${ind}${IND}}`);
    } else {
        out.push(...body(F, ind + IND));
        const rt = F.hasReturnValue ? fin(F.ret.t) : T.void, last = !F.isArrowExpr && F.node.body.body[F.node.body.body.length - 1];
        if (rt.k !== 'void' && !F.isArrowExpr && !(last && /ReturnStatement|ThrowStatement/.test(last.type)))
            out.push(`${ind}${IND}return ${conv({ code: 'JS.undefined', t: T.js }, rt)}`);
    }
    out.push(`${ind}}`);
    return out;
}
// The translator writes some expressions as closures called at once ({ () -> JS in ... }()). In an async body, one
// that holds an await must itself be async and awaited. Closures that are values (JS.fn, jsAsync) start a new context.
function asyncIifes(code) {
    const open = [];                // stack of { start, awaits, boundary }
    const edits = [];               // [position, text to insert]
    for (let i = 0; i < code.length; i++) {
        const ch = code[i];
        if (ch === '"') { i++; while (i < code.length && code[i] !== '"') { if (code[i] === '\\') i++; i++; } continue; }
        if (ch === '{') {
            const before = code.slice(Math.max(0, i - 12), i);
            open.push({ start: i, awaits: false, boundary: /(JS\.fn|jsAsync) $/.test(before) });
        } else if (ch === '}') {
            const b = open.pop(); if (!b) continue;
            const iife = code.startsWith('()', i + 1);
            if (iife && b.awaits) {
                edits.push([b.start, 'try await ']);
                const sig = /^\{ \(\) -> /.exec(code.slice(b.start, b.start + 8));
                if (sig) edits.push([b.start + 5, 'async throws ']);
            }
            const up = open[open.length - 1];
            if (up && b.awaits && !b.boundary) up.awaits = true;
        } else if (ch === 'a' && code.startsWith('await ', i) && !/\w/.test(code[i - 1] || '')) {
            if (open.length) open[open.length - 1].awaits = true;
        }
    }
    edits.sort((x, y) => y[0] - x[0]);
    for (const [p, t] of edits) code = code.slice(0, p) + t + code.slice(p);
    return code;
}
// A closure called at once ({ () -> JS in ... }(), { ... }(x)) that holds a try throws: it is marked so and called with
// try. (One that holds an await was made async by asyncIifes.) JS.fn, jsFnT and jsAsync closures are values, not called here.
// The runtime's one-line helpers (jsImul, jsBitXor, jsR, ...) are @inline(__always), but Swift only inlines a
// function from another file when the module is compiled whole. So each generated file gets its own copies of the
// ones it uses, under file-local names (name_l), and calls those: file-by-file builds inline them too. The copies
// are read from JSRuntime.swift, so they never differ from it.
let HELPERS = null;
function localHelpers(code) {
    if (!HELPERS) {
        const src = fs.readFileSync(path.join(__dirname, '../../Phosphor/JSPort/JSRuntime.swift'), 'utf8').split('\n');
        HELPERS = new Map();
        for (let i = 0; i < src.length; i++) {
            const m = /^@inline\(__always\) func (\w+)/.exec(src[i]);
            if (!m || /^(jsTakeThis|jsReadBytes|arg|jsIndexKey|jsSameValueZero)$/.test(m[1])) continue;
            let text = src[i], depth = (text.match(/{/g) || []).length - (text.match(/}/g) || []).length;
            while (depth > 0 && i + 1 < src.length) { text += '\n' + src[++i]; depth += (src[i].match(/{/g) || []).length - (src[i].match(/}/g) || []).length; }
            if (!HELPERS.has(m[1])) HELPERS.set(m[1], []);
            HELPERS.get(m[1]).push(text);
        }
    }
    const call = n => new RegExp(`(?<![.\\w])${n}(?=[(<])`, 'g');
    const used = new Set(), todo = [...HELPERS.keys()].filter(n => call(n).test(code));
    while (todo.length) {                     // and the helpers those use (jsBitOr uses jsToInt32)
        const n = todo.pop(); if (used.has(n)) continue; used.add(n);
        for (const t of HELPERS.get(n)) for (const k of HELPERS.keys()) if (!used.has(k) && call(k).test(t.replace(/^@inline\(__always\) func \w+/, ''))) todo.push(k);
    }
    if (!used.size) return code;
    const rename = t => { for (const n of used) t = t.replace(call(n), `${n}_l`); return t; };
    const copies = [...used].flatMap(n => HELPERS.get(n)).map(t => rename(t).replace(/^@inline\(__always\) func (\w+_l)\b/, '@inline(__always) fileprivate func $1'));
    return rename(code) + '\n// this file\'s copies of the runtime helpers it calls (see localHelpers in js2swift.js)\n' + copies.join('\n') + '\n';
}

function tryIifes(code) {
    const open = [], edits = [];
    const closeParen = (i) => {               // code[i] is '(': the index of its ')'
        let d = 0;
        for (let j = i; j < code.length; j++) {
            const ch = code[j];
            if (ch === '"') { j++; while (j < code.length && code[j] !== '"') { if (code[j] === '\\') j++; j++; } continue; }
            if (ch === '(') d++; else if (ch === ')' && --d === 0) return j;
        }
        return -1;
    };
    for (let i = 0; i < code.length; i++) {
        const ch = code[i];
        if (ch === '"') { i++; while (i < code.length && code[i] !== '"') { if (code[i] === '\\') i++; i++; } continue; }
        if (ch === '/' && code[i + 1] === '/') { while (i < code.length && code[i] !== '\n') i++; continue; }
        if (ch === '{') {
            const before = code.slice(Math.max(0, i - 12), i);
            open.push({ start: i, tries: false, awaits: false, boundary: /(JS\.fn|jsFnT|jsAsync) $/.test(before) });
        } else if (ch === '}') {
            const b = open.pop(); if (!b) continue;
            if (b.tries && !b.awaits && code[i + 1] === '(' && !b.boundary) {
                const end = closeParen(i + 1);
                if (end > 0) {
                    edits.push([b.start, '(try '], [end + 1, ')']);
                    const sig = /^\{ \(\) -> /.exec(code.slice(b.start, b.start + 8));
                    if (sig) edits.push([b.start + 5, 'throws ']);
                }
            }
            const up = open[open.length - 1];
            if (up && !b.boundary) { if (b.tries) up.tries = true; if (b.awaits) up.awaits = true; }
        } else if (ch === 't' && code.startsWith('try', i) && !/\w/.test(code[i - 1] || '') && !/\w/.test(code[i + 3] || '')) {
            if (open.length) open[open.length - 1].tries = true;
        } else if (ch === 'a' && code.startsWith('await ', i) && !/\w/.test(code[i - 1] || '')) {
            if (open.length) open[open.length - 1].awaits = true;
        }
    }
    edits.sort((x, y) => y[0] - x[0]);
    for (const [p, t] of edits) code = code.slice(0, p) + t + code.slice(p);
    return code;
}
function closureValue(F) {                      // an anonymous function as a JS value: parameters arrive as JS
    return withThrows(!!(F.mayThrow || F.node.async), () => closureValue1(F));
}
// does a function's own body use this (not counting nested non-arrow functions and classes, which have their own)
function usesOwnThis(node) {
    let found = false;
    const walk = (x, top) => {
        if (found || !x || typeof x.type !== 'string') return;
        if (x.type === 'ThisExpression') { found = true; return; }
        if (!top && (x.type === 'FunctionExpression' || x.type === 'FunctionDeclaration' || x.type === 'ClassDeclaration' || x.type === 'ClassExpression')) return;
        for (const k in x) {
            if (k[0] === '_' || k === 'loc' || k === 'range') continue;
            const v = x[k];
            if (Array.isArray(v)) v.forEach(y => walk(y, false)); else if (v && typeof v.type === 'string') walk(v, false);
        }
    };
    walk(node, true);
    return found;
}
let thisDyn = false;
function closureValue1(F) {
    // a function expression (not a class's method) that uses this: this is the object it was called on (o.f(), f.call(o))
    const dyn = F.node.type === 'FunctionExpression' && !F.node._classMethod && usesOwnThis(F.node);
    const saveDyn = thisDyn;
    if (F.node.type === 'FunctionExpression' && !F.node._classMethod) thisDyn = dyn;
    try { const code = closureValue2(F, dyn); return dyn ? `jsUsesThis(${code})` : code; } finally { thisDyn = saveDyn; }
}
function closureValue2(F, dyn) {
    const lines = [];
    if (dyn) lines.push(`${IND}let jsThisD = jsTakeThis()`);
    // a class's method holds its object weakly (the object holds the method: held strongly, neither is ever freed;
    // the leak check found every Mesh kept so). Called after the object is gone it does nothing.
    if (F.node._classInst) lines.push(`${IND}guard let jsThis = jsThisWk else { return JS.undefined }`);
    const own = declaredBindings(F).filter(b => !F.params.includes(b));
    const taken = new Set();
    F.params.forEach((p, i) => { if (p) { let nm = swiftName(p.name); let k = 2; while (taken.has(nm)) nm = swiftName(p.name).replace(/`/g, '') + '_' + k++; taken.add(nm); p.swift = nm; } });
    nameBindings(own, taken);
    const ind = IND;
    F.params.forEach((p, i) => {
        if (!p) return;
        const d = F.node.params[i], mut = p.assigns > 0 || (d && d.type === 'AssignmentPattern');
        lines.push(`${ind}${mut ? 'var' : 'let'} ${bindingName(p)}: ${swiftType(fin(p.tv.t))} = ${conv({ code: `(jsA.count > ${i} ? jsA[${i}] : JS.undefined)`, t: T.js }, fin(p.tv.t))}`);
        if (d && d.type === 'AssignmentPattern') lines.push(`${ind}if case .undefined = ${bindingName(p)} { ${bindingName(p)} = ${conv(ex(d.right), T.js)} }`);
    });
    for (const b of own) { const Fb = bindingFn(b); if (Fb) { if (b.propSet) lines.push(`${ind}var ${bindingName(b)}_v: JS = JS.undefined`); continue; } if (!perIter(b)) lines.push(ind + varDecl(b)); }
    F.node.params.forEach((p, i) => { if (!F.params[i]) lines.push(...paramPattern(p, p.type === 'RestElement' ? `JS.array(Array(jsA.dropFirst(${i})))` : `(jsA.count > ${i} ? jsA[${i}] : JS.undefined)`).map(s => ind + s)); });
    for (const b of own) { const Fb = bindingFn(b); if (Fb) lines.push(...funcDecl(Fb, bindingName(b), ind)); }
    lines.push(...hoistedFnInits(own, ind));
    const rt = F.hasReturnValue ? fin(F.ret.t) : T.void;
    F._closureRet = true;
    if (F.isArrowExpr) lines.push(`${ind}return ${conv(ex(F.node.body), T.js)}`);
    else {
        for (const s of F.node.body.body) lines.push(...stmt(s, ind, F));
        const last = F.node.body.body[F.node.body.body.length - 1];
        if (!(last && /ReturnStatement|ThrowStatement/.test(last.type))) lines.push(`${ind}return JS.undefined`);    // none after a last return
    }
    F._closureRet = false;
    if (F.node.async) return `JS.fn { [self] (jsA: [JS]) -> JS in jsAsync { [self] () async throws -> JS in\n${asyncIifes(lines.map(l => '    ' + l).join('\n'))}\n    } }`;
    if (F.mayThrow) return `jsFnT { [self] (jsA: [JS]) throws -> JS in\n${lines.map(l => '    ' + l).join('\n')}\n    }`;
    return `JS.fn { [self] (jsA: [JS]) -> JS in\n${lines.map(l => '    ' + l).join('\n')}\n    }`;
}

// A class as a constructor value: new C(...) (jsConstruct) makes an object, puts the methods on it as closures over
// it (this is jsThis), its getters and setters as accessors, and runs the constructor. Static methods are properties
// of the constructor value. No extends yet.
let thisDepth = 0;
function classValue(c) {
    const unsup = c.superClass ? 'extends' : c.body.body.find(m => m.type !== 'MethodDefinition' || m.computed || m.static && m.kind !== 'method');
    if (unsup) return unsupported(c, `class ${c.id.name}: ${unsup === 'extends' ? 'extends' : (unsup.static ? 'static ' : '') + (unsup.kind || unsup.type)}`).code;
    thisDepth++;
    const saveDyn = thisDyn; thisDyn = false;
    for (const m of c.body.body) if (m.value) { m.value._classMethod = true; if (!m.static && m.kind !== 'constructor') m.value._classInst = true; }
    const lines = [`${IND}let jsThis = JSObject()`, `${IND}jsThis.cls = ${swiftStrLit(c.id.name)}`];
    if (c.body.body.some(m => !m.static && m.kind !== 'constructor')) lines.push(`${IND}weak var jsThisWk: JSObject? = jsThis`);
    let ctor = null;
    for (const m of c.body.body) {
        if (m.static) continue;
        if (m.kind === 'constructor') { ctor = m; continue; }
        const k = swiftStrLit(m.key.name);
        if (m.kind === 'get') lines.push(`${IND}jsThis.defineGetter(${k}, ${closureValue(m.value._fn)})`);
        else if (m.kind === 'set') lines.push(`${IND}jsThis.defineSetter(${k}, ${closureValue(m.value._fn)})`);
        else lines.push(`${IND}jsThis[${k}] = ${closureValue(m.value._fn)}`);
    }
    if (ctor) lines.push(`${IND}_ = ${paren(closureValue(ctor.value._fn))}.callArgs(jsA)`);
    thisDepth--; thisDyn = saveDyn;
    lines.push(`${IND}return JS.obj(jsThis)`);
    const ctorV = `JS.fn { [self] (jsA: [JS]) -> JS in\n${lines.join('\n')}\n    }`;
    const statics = c.body.body.filter(m => m.static);
    if (!statics.length) return ctorV;
    return `{ () -> JS in let jsC = ${ctorV}; ${statics.map(m => `jsC[${swiftStrLit(m.key.name)}] = ${closureValue(m.value._fn)}`).join('; ')}; return jsC }()`;
}

let loopN = 0;
function stmt(s, ind, F) {
    if (!s) return [];
    switch (s.type) {
        case 'EmptyStatement': return [];
        case 'ExpressionStatement': {
            const e = s.expression;
            if (e.type === 'AssignmentExpression') return [ind + assignment(e).stmt];
            if (e.type === 'UpdateExpression') { const r = ex(e); return [ind + (r.stmt || `_ = ${r.code}`)]; }
            if (e.type === 'Literal' && e.value === 'use strict') return [];
            const r = ex(e);
            if (r.t.k === 'void' && !r.code.startsWith('{')) return [ind + r.code];
            return [ind + `_ = ${r.code}`];
        }
        case 'VariableDeclaration': {
            const out = [];
            for (const d of s.declarations) for (const id of patternNames(d.id, [])) if (perIter(id._b)) out.push(ind + varDecl(id._b));
            for (const d of s.declarations) {
                if (d.id.type === 'Identifier') {
                    const b = d.id._b;
                    const Fb = bindingFn(b);
                    if (Fb) { if (b.propSet) out.push(`${ind}${bindingName(b)}_v = ${wrapFn(Fb, bindingName(b))}`); continue; }
                    if (d.init && b.weakSelf) {                                                 // markWeakSelf
                        out.push(`${ind}let ${bindingName(b)}_wk = JSWeakBox()`, `${ind}${bindingName(b)} = ${conv(ex(d.init), fin(b.tv.t))}`,
                                 `${ind}${bindingName(b)}_wk.set(${conv({ code: bindingName(b), t: fin(b.tv.t) }, T.js)})`);
                    } else if (d.init) out.push(`${ind}${bindingName(b)} = ${conv(ex(d.init), fin(b.tv.t))}`);
                    else if (s.kind !== 'var') out.push(`${ind}${bindingName(b)} = ${defaultFor(b.tv.t) === null ? 'nil' : (fin(b.tv.t).k === 'num' ? 'Double.nan' : defaultFor(b.tv.t))}`);
                } else if (d.init) {
                    const t = tmp(), r = ex(d.init);
                    out.push(`${ind}let ${t}: ${swiftType(fin(r.t))} = ${r.code}`, ...destructure(d.id, { code: t, t: fin(r.t) }).map(x => ind + x));
                }
            }
            return out;
        }
        case 'FunctionDeclaration': return [];                 // hoisted
        case 'ReturnStatement': {
            if (F._closureRet) return [ind + `return ${s.argument ? conv(ex(s.argument), T.js) : 'JS.undefined'}`];
            if (!s.argument) return [ind + (F.hasReturnValue ? `return ${conv({ code: 'JS.undefined', t: T.js }, fin(F.ret.t))}` : 'return')];
            return [ind + `return ${conv(ex(s.argument), fin(F.ret.t))}`];
        }
        case 'IfStatement': {
            const out = [`${ind}if ${cond(s.test)} {`, ...stmt(s.consequent, ind + IND, F)];
            let alt = s.alternate;
            while (alt && alt.type === 'IfStatement') { out.push(`${ind}} else if ${cond(alt.test)} {`, ...stmt(alt.consequent, ind + IND, F)); alt = alt.alternate; }
            if (alt) out.push(`${ind}} else {`, ...stmt(alt, ind + IND, F));
            out.push(`${ind}}`);
            return out;
        }
        // a labeled block (calc: { ... break calc; }): a labeled do, which Swift lets break leave
        case 'BlockStatement': if (s._label) return [`${ind}${s._label}: do {`, ...s.body.flatMap(x => stmt(x, ind + IND, F)), `${ind}}`]; return s.body.flatMap(x => stmt(x, ind, F));
        case 'ForStatement': {
            const out = [];
            // for (let i ...) with i captured: the head works on i_loop, and each iteration's body on its own i,
            // copied in at the top and back out when the iteration ends (defer: also on continue)
            const heads = s.init && s.init.type === 'VariableDeclaration' ? s.init.declarations.flatMap(d => patternNames(d.id, [])).map(id => id._b).filter(perIter) : [];
            const saved = heads.map(b => [b, bindingName(b)]);
            for (const [b, nm] of saved) b.swift = nm.replace(/`/g, '') + '_loop';
            if (s.init) out.push(...(s.init.type === 'VariableDeclaration' ? stmt(s.init, ind, F) : stmt({ type: 'ExpressionStatement', expression: s.init }, ind, F)));
            const first = `_first${++loopN}`;
            const label = s._label ? `${s._label}: ` : '';
            out.push(`${ind}var ${first} = true`, `${ind}${label}while true {`);
            if (s.update) out.push(`${ind}${IND}if !${first} {`, ...stmt({ type: 'ExpressionStatement', expression: s.update }, ind + IND + IND, F), `${ind}${IND}}`);
            out.push(`${ind}${IND}${first} = false`);
            if (s.test) out.push(`${ind}${IND}if !${paren(cond(s.test))} { break }`);
            for (const [b, nm] of saved) { const lp = b.swift; b.swift = nm; out.push(`${ind}${IND}${varDecl(b).replace(/ = [^=]*$/, ` = ${lp}`)}`, `${ind}${IND}defer { ${lp} = ${nm} }`); b._loopName = lp; }
            out.push(...stmt(s.body, ind + IND, F), `${ind}}`);
            return out;
        }
        case 'ForOfStatement': case 'ForInStatement': {
            const left = s.left.type === 'VariableDeclaration' ? s.left.declarations[0].id : s.left;
            const r = ex(s.right), rt = fin(r.t);
            const it = `_it${++loopN}`;
            const label = s._label ? `${s._label}: ` : '';
            let head, item;
            if (s.type === 'ForInStatement') { head = `for ${it} in jsKeys(${conv(r, T.js)})`; item = { code: `JS.str(${it})`, t: T.js }; }
            else if (rt.k === 'nums') { head = `for ${it} in ${paren(r.code)}.a`; item = { code: it, t: T.num }; }
            else { head = `for ${it} in jsIter(${conv(r, T.js)})`; item = { code: it, t: T.js }; }
            const fresh = patternNames(left, []).map(id => id._b).filter(perIter).map(varDecl);
            const binds = [...fresh, ...(left.type === 'Identifier' ? [`${bindingName(left._b)} = ${conv(item, fin(left._b.tv.t))}`] : bindPattern(left, item))];
            return [`${ind}${label}${head} {`, ...binds.map(b => ind + IND + b), ...stmt(s.body, ind + IND, F), `${ind}}`];
        }
        case 'WhileStatement': return [`${ind}${s._label ? s._label + ': ' : ''}while ${cond(s.test)} {`, ...stmt(s.body, ind + IND, F), `${ind}}`];
        case 'DoWhileStatement': return [`${ind}${s._label ? s._label + ': ' : ''}repeat {`, ...stmt(s.body, ind + IND, F), `${ind}} while ${cond(s.test)}`];
        case 'BreakStatement': return [ind + 'break' + (s.label ? ' ' + s.label.name : '')];
        case 'ContinueStatement': return [ind + 'continue' + (s.label ? ' ' + s.label.name : '')];
        case 'LabeledStatement': s.body._label = s.label.name; return stmt(s.body, ind, F);
        case 'ThrowStatement': {
            // Swift functions here do not throw, so a JS throw is exact only where it is caught in the same function
            // (inside try { } with a catch) or ends an async function (its promise rejects). Elsewhere it is reported
            // and the function returns, as if the caller had caught it and gone on.
            const v = conv(ex(s.argument), T.js);
            if (EMIT_THROWS) return [ind + `throw JSThrown(${v})`];
            if (F.isUnit) return [ind + `jsThrowOut(${v})`];
            return [`${ind}jsThrowOut(${v})`, ...stmt({ type: 'ReturnStatement', argument: null }, ind, F)];
        }
        case 'TryStatement': {
            // finally: a Swift defer when it can be one (it runs however the block is left: return, break, a throw);
            // else the block's exception is held, the finally runs, and the exception goes on
            const fin_ = s.finalizer ? stmt(s.finalizer, ind + IND + IND, F) : null;
            const deferOK = fin_ && !fin_.some(l => /\b(try|return|break|continue|throw)\b/.test(l));
            const inner = (i2) => {
                const out = [`${i2}do {`];
                if (!s.handler && !EMIT_THROWS) return [...out, ...stmt(s.block, i2 + IND, F), `${i2}}`];
                out.push(...withThrows(true, () => stmt(s.block, i2 + IND, F)), `${i2}${IND}try jsR(())`);
                if (s.handler) {
                    const p = s.handler.param;
                    out.push(`${i2}} catch {`);
                    if (p && p.type === 'Identifier') {
                        const pb = p._b || (s.handler._scope && s.handler._scope.vars.get(p.name));
                        if (pb) out.push(`${i2}${IND}${bindingName(pb)} = jsCaught(error)`);
                    } else if (p) out.push(...bindPattern(p, { code: 'jsCaught(error)', t: T.js }).map(l => i2 + IND + l));
                    out.push(...stmt(s.handler.body, i2 + IND, F));
                } else out.push(`${i2}} catch {`, `${i2}${IND}throw error`);
                out.push(`${i2}}`);
                return out;
            };
            if (!fin_) return inner(ind);
            if (deferOK) return [`${ind}do {`, `${ind}${IND}defer {`, ...fin_, `${ind}${IND}}`, ...inner(ind + IND), `${ind}}`];
            const back = l => l.slice(2 * IND.length);
            if (!EMIT_THROWS) return [...inner(ind), ...fin_.map(back)];
            const e = `_fe${++loopN}`;
            return [`${ind}var ${e}: Error? = nil`, `${ind}do {`, ...inner(ind + IND), `${ind}} catch { ${e} = error }`,
                ...fin_.map(back), `${ind}if let e = ${e} { throw e }`];
        }
        case 'SwitchStatement': {
            const d = `_sw${++loopN}`, m = `_m${loopN}`;
            const out = [`${ind}let ${d} = ${conv(ex(s.discriminant), T.js)}`, `${ind}var ${m} = false`, `${ind}${s._label ? s._label + ': ' : ''}repeat {`];
            const def = s.cases.findIndex(c => !c.test);
            s.cases.forEach((c, i) => {
                if (c.test) out.push(`${ind}${IND}if ${m} || jsStrictEq(${d}, ${conv(ex(c.test), T.js)}) {`);
                else out.push(`${ind}${IND}if ${m} || ${s.cases.filter(x => x.test).map(x => `!jsStrictEq(${d}, ${conv(ex(x.test), T.js)})`).join(' && ') || 'true'} {`);
                out.push(`${ind}${IND}${IND}${m} = true`, ...c.consequent.flatMap(x => stmt(x, ind + IND + IND, F)), `${ind}${IND}}`);
            });
            void def;
            out.push(`${ind}} while false`);
            return out;
        }
        case 'ClassDeclaration': return [ind + `${bindingName(s.id._b)} = ${classValue(s)}`];
        default: return [ind + unsupported(s, s.type).code];
    }
}

// ------------------------------------------------------------------ units
function countAssigns(root) {
    (function walk(n) {
        if (!n || typeof n !== 'object') return;
        if (n.type === 'AssignmentExpression' && n.left.type === 'Identifier' && n.left._b) n.left._b.assigns++;
        if (n.type === 'UpdateExpression' && n.argument.type === 'Identifier' && n.argument._b) n.argument._b.assigns++;
        if ((n.type === 'ForOfStatement' || n.type === 'ForInStatement') && n.left.type === 'Identifier' && n.left._b) n.left._b.assigns++;
        if (n.type === 'AssignmentExpression' && (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern')) for (const id of patternNames(n.left, [])) if (id._b) id._b.assigns++;
        children(n).forEach(walk);
    })(root);
}

// A const table of numbers read only by name (const RWY = { A: 1030, B0: 538 }; ... RWY.A ...): each read is the number.
// Only when every use of the name is a plain read of one of its keys: not assigned, not passed, not read by a computed
// key, never written to, so the object cannot change or be seen whole.
function foldConstTables(root, top) {
    const tables = new Map(), uses = [];
    const numOf = v => v && v.type === 'Literal' && typeof v.value === 'number' ? v.value
        : v && v.type === 'UnaryExpression' && v.operator === '-' && v.argument.type === 'Literal' && typeof v.argument.value === 'number' ? -v.argument.value : null;
    (function walk(n, parent, key) {
        if (!n || typeof n !== 'object') return;
        if (n.type === 'VariableDeclaration' && n.kind === 'const') for (const d of n.declarations) {
            if (d.id.type !== 'Identifier' || !d.id._b || d.id._b.scope === top || !d.init || d.init.type !== 'ObjectExpression') continue;
            const vals = new Map(); let ok = d.init.properties.length > 0;
            for (const p of d.init.properties) {
                const k = p.type === 'Property' && !p.computed && !p.method && p.kind === 'init' ? (p.key.type === 'Identifier' ? p.key.name : typeof p.key.value === 'string' ? p.key.value : null) : null;
                const v = k != null ? numOf(p.value) : null;
                if (k == null || v == null || k === '__proto__') { ok = false; break; }
                vals.set(k, v);
            }
            if (ok) { tables.set(d.id._b, vals); d.id._tableDecl = true; }
        }
        if (n.type === 'Identifier' && n._b && !n._tableDecl) uses.push({ n, parent, key });
        for (const k in n) {
            if (k === 'loc' || k === 'start' || k === 'end' || k === '_scope' || k === '_fn' || k === '_b' || k === 'range') continue;
            const v = n[k];
            if (Array.isArray(v)) { for (const x of v) if (x && typeof x.type === 'string') walk(x, n, k); }
            else if (v && typeof v.type === 'string') walk(v, n, k);
        }
    })(root, null, null);
    const bad = new Set(), reads = [];
    for (const u of uses) {
        const vals = tables.get(u.n._b); if (!vals) continue;
        const m = u.parent;
        if (!m || m.type !== 'MemberExpression' || u.key !== 'object' || m.computed || !vals.has(m.property.name)) { bad.add(u.n._b); continue; }
        reads.push({ m, b: u.n._b });
    }
    // a read that is written to, updated, deleted or called is not a plain read
    (function walk(n) {
        if (!n || typeof n !== 'object') return;
        const hit = x => x && x.type === 'MemberExpression' && !x.computed && x.object.type === 'Identifier' && tables.has(x.object._b) ? x.object._b : null;
        let b = null;
        if (n.type === 'AssignmentExpression') b = hit(n.left);
        else if (n.type === 'UpdateExpression' || (n.type === 'UnaryExpression' && n.operator === 'delete')) b = hit(n.argument);
        else if (n.type === 'CallExpression' || n.type === 'NewExpression') b = hit(n.callee);
        else if (n.type === 'ForInStatement' || n.type === 'ForOfStatement') b = hit(n.left);
        if (b) bad.add(b);
        children(n).forEach(walk);
    })(root);
    let folded = 0;
    for (const r of reads) if (!bad.has(r.b)) { r.m._constNum = tables.get(r.b).get(r.m.property.name); folded++; }
    return folded;
}

function findFactory(ast, name) {
    let found = null;
    (function walk(n) {
        if (!n || found) return;
        if (n.type === 'FunctionDeclaration' && n.id && n.id.name === name) { found = n; return; }
        if (n.type === 'VariableDeclarator' && n.id.name === name && n.init && /Function/.test(n.init.type)) { found = n.init; return; }
        children(n).forEach(walk);
    })(ast);
    return found;
}

// A program's files, as one list of top-level statements. A file that is all one IIFE is unwrapped, so its functions
// become members like any script's. Its top-level names were private to it, so a name that another file also
// declares is renamed in that file (S in build.js becomes S_build); property names and object keys are kept.
// "host": { "phosphor.js": { "Engine": "PH_Engine" } }: those top-level declarations are not translated; the name is
// bound to the host's value on jsGlobal instead (the WebGL engine is the Metal one in Swift)
// Worker sources. A web game makes a worker from a template literal of JS text (`... onmessage = e => { ... } ...`)
// whose ${...} put values into the text: numbers, JSON, a function's source. A translated game has no JS to run, so
// such a template becomes the function its text is: function (__post, __wi0, ...) { var onmessage; const
// postMessage = __post; <the text, each ${...} a parameter>; return onmessage; }, handed with the values to the
// host's __workerSource (JSHost.swift), which returns the token a Blob and Worker then carry. A template whose
// ${...} are not all plain values in the text (code put in as text) stays a string, and the game's no-worker way runs,
// unless the code is a fixed text the program declares once (const BAY_MSG = `if (q.bt) ...`, read as BAY_MSG or
// PHTerrain.BAY_MSG): that text is put in, as the browser would.
function constTexts(asts) {
    const found = new Map();
    for (const a of asts) (function walk(n) {
        if (!n || typeof n.type !== 'string') return;
        if (n.type === 'VariableDeclaration' && n.kind === 'const') for (const d of n.declarations) {
            if (d.id.type !== 'Identifier' || !d.init) continue;
            const t = d.init.type === 'Literal' && typeof d.init.value === 'string' ? d.init.value
                : d.init.type === 'TemplateLiteral' && d.init.expressions.length === 0 ? d.init.quasis[0].value.cooked : null;
            found.set(d.id.name, found.has(d.id.name) ? null : t);      // declared twice: not one fixed text
        }
        for (const k of Object.keys(n)) { if (k === 'loc') continue; const v = n[k]; if (Array.isArray(v)) v.forEach(walk); else if (v && typeof v.type === 'string') walk(v); }
    })(a);
    return found;
}
function workerTemplates(ast, file, texts) {
    const walk = (n, fix) => {
        if (!n || typeof n.type !== 'string') return;
        for (const k of Object.keys(n)) {
            const v = n[k];
            if (Array.isArray(v)) v.forEach((c, i) => { if (c && typeof c.type === 'string') { const r = asWorker(c); if (r) v[i] = r; else walk(c); } });
            else if (v && typeof v.type === 'string' && k !== 'loc') { const r = asWorker(v); if (r) n[k] = r; else walk(v); }
        }
    };
    const asWorker = (t) => {
        if (t.type !== 'TemplateLiteral' || !t.quasis.some(q => /\bonmessage\s*=/.test(q.value.cooked || ''))) return null;
        // a fixed code text put in: its text, not a value
        const fixed = e => { const nm = e.type === 'Identifier' ? e.name : e.type === 'MemberExpression' && !e.computed ? e.property.name : null;
            const v = nm && texts ? texts.get(nm) : null; return typeof v === 'string' && /^[A-Z][A-Z0-9_]*$/.test(nm) ? v : null; };
        const keep = t.expressions.filter(e => fixed(e) == null);
        const ps = keep.map((_, i) => '__wi' + i);
        let pi = 0;
        const text = t.quasis.map((q, i) => (q.value.cooked || '') + (i < t.expressions.length ? (fixed(t.expressions[i]) != null ? fixed(t.expressions[i]) : ps[pi++]) : '')).join('');
        const src = `(function (__post${ps.map(p => ', ' + p).join('')}) { var onmessage; const postMessage = __post;\n${text}\n;return onmessage; })`;
        let fe;
        try { fe = acorn.parse(src, { ecmaVersion: 2022, sourceType: 'script', locations: true, sourceFile: file }).body[0].expression; } catch (_) { return null; }
        // every value must be read as a value (not inside a string, not code)
        let code = false;
        const seen = new Map(); const count = (n) => { if (!n || typeof n.type !== 'string') return; if (n.type === 'Identifier' && /^__wi\d+$/.test(n.name)) seen.set(n.name, (seen.get(n.name) || 0) + 1);
            if (n.type === 'ExpressionStatement' && n.expression.type === 'Identifier' && /^__wi\d+$/.test(n.expression.name)) code = true;   // code put in as text
            for (const k of Object.keys(n)) { const v = n[k]; if (k === 'loc') continue; if (Array.isArray(v)) v.forEach(count); else if (v && typeof v.type === 'string') count(v); } };
        count(fe.body);
        if (code || ps.some(p => !seen.get(p) || text.split(new RegExp(p + '(?!\\d)')).length - 1 !== seen.get(p))) return null;
        const fix = (n) => { if (!n || typeof n.type !== 'string') return; n.loc = t.loc; for (const k of Object.keys(n)) { const v = n[k]; if (k === 'loc') continue; if (Array.isArray(v)) v.forEach(fix); else if (v && typeof v.type === 'string') fix(v); } };
        fix(fe);
        return { type: 'CallExpression', optional: false, loc: t.loc, callee: { type: 'Identifier', name: '__workerSource', loc: t.loc },
            arguments: [fe, { type: 'ArrayExpression', elements: keep, loc: t.loc }] };
    };
    walk(ast);
    return ast;
}

function programBody(files, asts, host) {
    const declNames = s => s.type === 'FunctionDeclaration' || s.type === 'ClassDeclaration' ? [s.id.name]
        : s.type === 'VariableDeclaration' ? s.declarations.flatMap(d => d.id.type === 'Identifier' ? [d.id.name] : []) : [];
    const bodies = asts.map(a => {
        const meaningful = a.body.filter(s => !(s.type === 'ExpressionStatement' && s.directive));
        const f = meaningful.length === 1 ? findIife(a) : null;
        if (!f || f.body.type !== 'BlockStatement' || !f.params.every(p => p.type === 'Identifier')) return { body: a.body, iife: false };
        // the arguments become variables; a top-level this is the global object
        const call = meaningful[0].expression.type === 'UnaryExpression' ? meaningful[0].expression.argument : meaningful[0].expression;
        const glob = e => e && e.type === 'ThisExpression' ? { type: '_Code', code: 'jsGlobal', t: T.js, loc: e.loc }
            : e && e.type === 'ConditionalExpression' && e.alternate.type === 'ThisExpression' ? { type: '_Code', code: 'jsGlobal', t: T.js, loc: e.loc } : e;
        const pre = f.params.map((p, i) => ({ type: 'VariableDeclaration', kind: 'var', loc: p.loc,
            declarations: [{ type: 'VariableDeclarator', id: { ...p }, init: glob(call.arguments[i]) || null, loc: p.loc }] }));
        return { body: pre.concat(f.body.body), iife: true };
    });
    const count = new Map();
    for (const b of bodies) for (const s of b.body) for (const n of declNames(s)) count.set(n, (count.get(n) || 0) + 1);
    bodies.forEach((b, i) => {
        if (!b.iife) return;
        const tag = path.basename(files[i], '.js').replace(/[^A-Za-z0-9]/g, '');
        const ren = new Map(b.body.flatMap(declNames).filter(n => count.get(n) > 1).map(n => [n, `${n}_${tag}`]));
        if (ren.size) for (const s of b.body) renameIds(s, ren);
    });
    bodies.forEach((b, i) => {
        const h = host[path.basename(files[i])]; if (!h) return;
        b.body = b.body.map(s => {
            const n = (s.type === 'ClassDeclaration' || s.type === 'FunctionDeclaration') && s.id.name.replace(/_[A-Za-z0-9]+$/, '');
            const want = n && (h[s.id.name] || h[n]);
            if (!want) return s;
            return { type: 'VariableDeclaration', kind: 'var', loc: s.loc, declarations: [{ type: 'VariableDeclarator', loc: s.loc, id: { type: 'Identifier', name: s.id.name, loc: s.id.loc },
                init: { type: '_Code', code: `jsGlobal[${swiftStrLit(want)}]`, t: T.js, loc: s.loc } }] };
        });
    });
    bodies.forEach((b, i) => b.body.forEach(s => { s._script = i; }));
    return bodies.flatMap(b => b.body.filter(s => !(s.type === 'ExpressionStatement' && s.directive)));
}
// a top-level statement of the init: one that can throw runs only while its script has not thrown
function topStmt(s, ind, F) {
    const L = withThrows(true, () => stmt(s, ind + IND + IND, F));
    if (!L.some(l => /\btry\b|\bthrow\b/.test(l))) return L.map(l => l.slice(2 * IND.length));
    const k = s._script || 0;
    return [`${ind}if !jsAborted.contains(${k}) {`, `${ind}${IND}do {`, ...L, `${ind}${IND}} catch { jsUncaught(error); jsAborted.insert(${k}) }`, `${ind}}`];
}
function renameIds(node, ren) {
    if (!node || typeof node.type !== 'string') return;
    for (const k of Object.keys(node)) {
        if (k === 'loc') continue;
        const v = node[k];
        if ((node.type === 'MemberExpression' && k === 'property' && !node.computed) ||
            ((node.type === 'Property' || node.type === 'MethodDefinition' || node.type === 'PropertyDefinition') && k === 'key' && !node.computed)) {
            if (node.type === 'Property' && node.shorthand && v.type === 'Identifier' && ren.has(v.name)) { node.shorthand = false; node.value = { ...v, name: ren.get(v.name) }; }
            continue;
        }
        if (Array.isArray(v)) { for (const c of v) if (c && typeof c.type === 'string') { if (c.type === 'Identifier' && ren.has(c.name)) c.name = ren.get(c.name); else renameIds(c, ren); } }
        else if (v && typeof v.type === 'string') { if (v.type === 'Identifier' && ren.has(v.name)) v.name = ren.get(v.name); else renameIds(v, ren); }
    }
}
function findIife(ast) {
    for (const s of ast.body) {
        const e = s.type === 'ExpressionStatement' ? s.expression : null;
        const c = e && (e.type === 'CallExpression' ? e : e.type === 'UnaryExpression' && e.argument.type === 'CallExpression' ? e.argument : null);
        if (c && /FunctionExpression|ArrowFunctionExpression/.test(c.callee.type)) return c.callee;
    }
    return null;
}

function emitUnit(U) {
    const F = U.F, lines = [];
    const params = U.F.node.params.map((p, i) => U.params[i]);
    lines.push(`// Generated by tools/js2swift from ${U.file} (${U.factory}). Do not edit: change the JavaScript or the mappings and run the translator.`);
    lines.push('import Foundation', '');
    lines.push(`final class ${U.name} {`);
    // unit parameters: other units' instances
    const ctor = [];
    F.params.forEach((b, i) => { if (b && b.unit) { lines.push(`${IND}let ${bindingName(b)}: ${b.unit}`); ctor.push(`_ ${bindingName(b)}: ${b.unit}`); } });
    const own = [...F.scope.vars.values()].filter(b => !F.params.includes(b));
    nameBindings(own, new Set(F.params.filter(Boolean).map(bindingName)));
    lines.push(`${IND}var jsAborted = Set<Int>()                  // scripts that threw at the top level`);
    // members: functions become methods, everything else stored properties set by init
    for (const b of own) { const Fb = bindingFn(b); if (Fb) { if (b.propSet) lines.push(`${IND}var ${bindingName(b)}_v: JS = JS.undefined`); continue; } lines.push(IND + varDecl(b)); }
    // inner block scopes of the factory body (rare): hoisted too
    const inner = declaredBindings(F).filter(b => !own.includes(b) && !F.params.includes(b));
    nameBindings(inner, new Set(own.map(bindingName)));
    for (const b of inner) if (!perIter(b)) lines.push(IND + varDecl(b));
    lines.push('');
    lines.push(`${IND}init(${ctor.join(', ')}) {`);
    F.params.forEach(b => { if (b && b.unit) lines.push(`${IND}${IND}self.${bindingName(b)} = ${bindingName(b)}`); });
    lines.push(...hoistedFnInits([...own, ...inner], IND + IND));
    let script = 0;
    for (const s of F.node.body.body) {
        if (s.type === 'ReturnStatement') continue;
        if ((s._script || 0) !== script) { lines.push(`${IND}${IND}jsDrainMicrotasks()`); script = s._script || 0; }     // between scripts
        lines.push(...topStmt(s, IND + IND, F));
    }
    lines.push(`${IND}${IND}jsDrainMicrotasks()`);
    lines.push(`${IND}}`, '');
    for (const b of own) { const Fb = bindingFn(b); if (Fb) lines.push(...funcDecl(Fb, bindingName(b), IND), ''); }
    // what the JS factory returns, as a JS value: the API other code reaches by name (stable whatever types the members get)
    const ret = F.node.body.body.find(x => x.type === 'ReturnStatement' && x.argument);
    if (ret) {
        lines.push(`${IND}private var _exports: JS? = nil`);
        lines.push(`${IND}var exports: JS {`, `${IND}${IND}if let e = _exports { return e }`);
        lines.push(`${IND}${IND}let e = ${conv(ex(ret.argument), T.js)}`, `${IND}${IND}_exports = e`, `${IND}${IND}return e`, `${IND}}`);
    }
    lines.push('}');
    void params;
    return lines.join('\n') + '\n';
}

// A big unit in several files: the class with its stored properties and init in <Name>.swift; the methods, and the
// init's statements, in extensions <Name>+<group>.swift. Swift compiles files in parallel (one 200k-line file would
// not), and an incremental build compiles again only the files whose text changed, so the files follow the game's
// own sections and never its line count: a change in one section leaves every other section's file as it was.
//   A group is a section of a source file: from a major header (// ------------ name) to the next one; each airliner
// (// ---- the Airbus A350-1000 ...) is a group of its own. A section under SECTION_MIN lines joins the group before
// it (by its own size alone, so a change elsewhere never moves it). A group over U.split Swift lines is cut into
// parts (+<group>-2 ...) by size; those move only when that group changes.
const SECTIONS = new Map();          // source file -> [[first line, group key], ...]
const SECTION_MIN = 300;
const PLANE_HEAD = /^\/\/ ---- the (Airbus|Boeing|McDonnell Douglas|Ilyushin|Antonov|Bombardier) (\S+)/;
const MAJOR_HEAD = /^\/\/ -{10,} (.*)$/;
const slugOf = (t) => t.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').split('-').slice(0, 4).join('-').slice(0, 32).replace(/-$/, '');
function noteSections(file, src) {
    const lines = src.split('\n'), heads = [];
    lines.forEach((l, i) => { const p = PLANE_HEAD.exec(l); if (p) { heads.push([i + 1, 'plane-' + slugOf(p[1] + ' ' + p[2]), true]); return; }
        const m = MAJOR_HEAD.exec(l); if (m) heads.push([i + 1, slugOf(m[1]) || 'part', false]); });
    const base = file.replace(/\.js$/, ''), out = [[1, base]];
    heads.forEach(([ln, key, plane], i) => {
        const size = (i + 1 < heads.length ? heads[i + 1][0] : lines.length + 1) - ln;
        const prevPlane = i > 0 && heads[i - 1][2];
        // an airliner, the section after one, or a section big enough: a group of its own
        if (plane || prevPlane || size >= SECTION_MIN) out.push([ln, plane ? key : base + '-' + key]);
    });
    // two groups of one name (the 747's two headers) are one
    SECTIONS.set(file, out.filter((g, i) => i === 0 || g[1] !== out[i - 1][1]));
}
function groupOf(node) {
    const L = node && node.loc, file = L && L.source, G = file && SECTIONS.get(file);
    if (!G) return 'main';
    const ln = L.start.line; let k = G[0][1];
    for (const [l, key] of G) { if (l > ln) break; k = key; }
    return k;
}
function emitSplit(U) {
    const F = U.F, head = [];
    head.push(`// Generated by tools/js2swift from ${U.file}. Do not edit: change the JavaScript or the mappings and run the translator.`);
    head.push('import Foundation', '', `final class ${U.name} {`, `${IND}var jsAborted = Set<Int>()                  // scripts that threw at the top level`);
    const own = [...F.scope.vars.values()].filter(b => !F.params.includes(b));
    nameBindings(own, new Set());
    for (const b of own) { const Fb = bindingFn(b); if (Fb) { if (b.propSet) head.push(`${IND}var ${bindingName(b)}_v: JS = JS.undefined`); continue; } head.push(IND + varDecl(b)); }
    const inner = declaredBindings(F).filter(b => !own.includes(b));
    nameBindings(inner, new Set(own.map(bindingName)));
    for (const b of inner) if (!perIter(b)) head.push(IND + varDecl(b));
    // the groups, in the order they first come; each holds its blocks (an init chunk or a function)
    const groups = new Map(), add = (g, bl) => { if (!groups.has(g)) groups.set(g, []); groups.get(g).push(bl); };
    // the init's statements: a chunk is a run of statements of one group (cut at 1500 lines); run in source order
    const calls = [], nth = new Map();
    const chunk = (g, lines) => { const n = (nth.get(g) || 0) + 1; nth.set(g, n); const nm = `_init_${g.replace(/-/g, '_')}_${n}`;
        calls.push(`${IND}${IND}${nm}()`); add(g, [`${IND}func ${nm}() {`, ...lines, `${IND}}`, '']); };
    const hoisted = hoistedFnInits([...own, ...inner], IND + IND);
    if (hoisted.length) chunk('hoisted', hoisted);
    let script = 0, cur = [], curG = null;
    for (const s of F.node.body.body) {
        if (s.type === 'ReturnStatement' || s.type === 'FunctionDeclaration') continue;
        const pre = [];
        if ((s._script || 0) !== script) { pre.push(`${IND}${IND}jsDrainMicrotasks()`); script = s._script || 0; }     // between scripts
        const L = topStmt(s, IND + IND, F);
        if (!L.length && !pre.length) continue;
        const g = groupOf(s);
        if (cur.length && (g !== curG || cur.length > 1500)) { chunk(curG, cur); cur = []; }
        curG = g; cur.push(...pre, ...L);
    }
    cur.push(`${IND}${IND}jsDrainMicrotasks()`);
    chunk(curG || 'main', cur);
    head.push('', `${IND}init() {`, ...calls, `${IND}}`, '}');
    for (const b of own) { const Fb = bindingFn(b); if (Fb) add(groupOf(b.fnNode), [...funcDecl(Fb, bindingName(b), IND), '']); }
    const out = { [U.name + '.swift']: head.join('\n') + '\n' };
    const wrap = (g, p) => `// Generated by tools/js2swift (${U.name}, ${g}). Do not edit.\nimport Foundation\n\nextension ${U.name} {\n${p.join('\n')}\n}\n`;
    for (const [g, blocks] of groups) {
        let file = [], n = 0, part = 1;
        const flush = () => { if (!file.length) return; out[`${U.name}+${g}${part > 1 ? '-' + part : ''}.swift`] = wrap(g, file); file = []; n = 0; part++; };
        for (const bl of blocks) { file.push(...bl); n += bl.length; if (n >= U.split) flush(); }
        flush();
    }
    return out;
}

function main() {
    const argv = process.argv.slice(2);
    const cfgPath = argv[0], outDir = argv[1];
    const repIdx = argv.indexOf('--report');
    MAP.init({ ex, conv, T });
    const cfg = JSON.parse(fs.readFileSync(cfgPath, 'utf8'));
    const base = path.dirname(cfgPath);
    fs.mkdirSync(outDir, { recursive: true });
    // parse every unit; one inference over them all (a unit may use another's members)
    for (const u of cfg.units) {
        // "program": [files]: classic scripts loaded into one page share one global scope. Their top-level
        // statements run in order in the class's init; every top-level declaration is a member.
        let ast;
        if (u.program) {
            curFile = path.resolve(base, u.program[0]);
            // "workers": the files whose worker sources become functions (workerTemplates). A worker runs on the main
            // thread, a message at a time; a file that has its own time-sliced way without workers (flora.js) does
            // better with that, so only files that have none are listed
            const wk = new Set(u.workers || []);
            const asts = u.program.map(f => { const src = fs.readFileSync(path.resolve(base, f), 'utf8'); noteSections(path.basename(f), src);
                return acorn.parse(src, { ecmaVersion: 2022, sourceType: 'script', locations: true, sourceFile: path.basename(f) }); });
            const texts = constTexts(asts);
            asts.forEach((a, i) => { if (wk.has(path.basename(u.program[i]))) workerTemplates(a, path.basename(u.program[i]), texts); });
            ast = { type: 'Program', body: programBody(u.program, asts, u.host || {}), loc: asts[0].loc };
            u.factory = '(script)'; u.file = u.program.join(' ');
        } else {
            curFile = path.resolve(base, u.file);
            const src = fs.readFileSync(curFile, 'utf8');
            ast = acorn.parse(src, { ecmaVersion: 2022, sourceType: 'script', locations: true, sourceFile: path.basename(u.file) });
        }
        // "factory": a named function; "(script)": the whole file is the unit (a plain script's globals are its
        // members); "(iife)": the file's first top-level (function () { ... })() / (() => { ... })()
        const fn = u.factory === '(script)' ? { params: [], body: { type: 'BlockStatement', body: ast.body, loc: ast.loc }, loc: ast.loc }
            : u.factory === '(iife)' ? findIife(ast) : findFactory(ast, u.factory);
        if (!fn) throw new Error(`no function ${u.factory} in ${u.file}`);
        const top = new Scope(null, null, ast); top.fnScope = top;
        const fns = analyse({ type: 'BlockStatement', body: [{ type: 'FunctionDeclaration', id: { type: 'Identifier', name: u.factory }, params: fn.params, body: fn.body, loc: fn.loc }] }, top);
        const F = fns[0]; F.isUnit = true;
        collectRefs(fn.body);
        // the factory's parameters that hold other units
        (u.params || []).forEach((un, i) => { if (un && F.params[i]) F.params[i].unit = un; });
        countAssigns(fn.body);
        markWeakSelf(fn.body, F.scope);
        foldConstTables(fn.body, F.scope);
        indexScopes(F.node, top);
        UNITS.push({ name: u.name, file: u.file, factory: u.factory, F, scope: F.scope, fns, ast, path: curFile, params: u.params || [], split: u.split || 0 });
    }
    // the factory's own functions are members; they keep typed signatures unless used as values
    let rounds = 0;
    // a unit's functions are its API: Swift code may call them with any JS value
    for (const U of UNITS) for (const b of U.scope.vars.values()) { const f = bindingFn(b); if (f) for (const p of f.params) if (p) addArg(p, T.js); }
    for (;;) {
        do {
            changed = false; rounds++; inferPass++;
            for (const U of UNITS) { curFile = U.path; inferFn(U.F); for (const f of U.fns) inferFn(f); }
        } while (changed && rounds < 80);
        // parameters handed JS values: a Double where every use is numeric, else a JS value
        let promoted = false;
        for (const U of UNITS) for (const f of U.fns) for (const p of f.params) {
            if (!p || !p.weakJs || p.tv.t.k === 'js') continue;
            if (p.tv.t.k === 'any' || p.tv.t.k === 'num') {
                const want = numericUses(p) ? T.num : T.js; if (process.env.JS2S_DEBUG) console.error("decide", f.name, p.name, p.tv.t.k, "->", want.k, (p.refs || []).map(([n, P]) => P.type + (P.operator || "")).join(" "));
                if (p.tv.t.k !== want.k) { p.tv.add(want); promoted = true; }
            } else { p.tv.add(T.js); promoted = true; }
        }
        if (!promoted || rounds >= 80) break;
    }
    report.unsupported.length = 0;
    inferPass++;
    computeThrows(UNITS.flatMap(U => [U.F, ...U.fns]));
    for (const U of UNITS) {
        curFile = U.path;
        const files = U.split ? emitSplit(U) : { [U.name + '.swift']: emitUnit(U) };
        for (const f of Object.keys(files)) files[f] = nameDecls(localHelpers(tryIifes(files[f])));
        for (const f of fs.readdirSync(outDir)) if (f.startsWith(U.name + '+') && f.endsWith('.swift') && !files[f]) fs.unlinkSync(path.join(outDir, f));
        // a file whose text is the same is not written again: its date stays, so an incremental build skips it
        for (const [f, t] of Object.entries(files)) { const fp = path.join(outDir, f); let same = false; try { same = fs.readFileSync(fp, 'utf8') === t; } catch (_) { }
            if (!same) fs.writeFileSync(fp, t); }
        const code = Object.values(files).join('');
        const nums = [], dyn = [];
        for (const f of U.fns) for (const p of f.params) if (p) (fin(p.tv.t).k === 'num' ? nums : dyn).push(p);
        report.units.push(`${U.name}: ${U.file} -> ${U.name}.swift, ${code.split('\n').length} lines; parameters typed as numbers ${nums.length}, as JS values ${dyn.length}; inference rounds ${rounds}`);
    }
    const hg = [...report.hostGlobals].sort((a, b) => b[1] - a[1]);
    const text = report.units.join('\n') + '\n\nHost globals, read from jsGlobal (' + hg.length + '): ' + hg.map(([k, v]) => k + ' ' + v).join(', ') +
        '\n\nUnsupported (' + report.unsupported.length + '):\n' + report.unsupported.join('\n') + '\n';
    if (repIdx >= 0) fs.writeFileSync(argv[repIdx + 1], text);
    process.stdout.write(text);
}
main();
