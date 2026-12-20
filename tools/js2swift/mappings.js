// The mapping table: how the JavaScript library (Math, typed arrays, Map, strings, browser globals) is written in
// Swift. js2swift.js asks this file about every call and member it does not own. To support a new library function
// or class, add a row here: a Swift template ($0, $1 ... the arguments, $* all of them, $o the object) and the type
// of the result ('num', 'bool', 'js', 'nums').
//
// Arguments are converted to what the template's `args` says first: 'num' (a Double), 'js' (a JS value),
// 'nums' (a JSNums). A row without `args` takes numbers.
'use strict';

let H = null;                    // the translator's helpers: ex, conv, T (set by init)
exports.init = h => { H = h; };

// ------------------------------------------------------------------ Math
const MATH = {
    floor: ['($0).rounded(.down)'], ceil: ['($0).rounded(.up)'], trunc: ['($0).rounded(.towardZero)'], round: ['jsRound($0)'],
    abs: ['Swift.abs($0)'], sqrt: ['($0).squareRoot()'], cbrt: ['Foundation.cbrt($0)'],
    sin: ['Foundation.sin($0)'], cos: ['Foundation.cos($0)'], tan: ['Foundation.tan($0)'],
    asin: ['Foundation.asin($0)'], acos: ['Foundation.acos($0)'], atan: ['Foundation.atan($0)'], atan2: ['Foundation.atan2($0, $1)'],
    sinh: ['Foundation.sinh($0)'], cosh: ['Foundation.cosh($0)'], tanh: ['Foundation.tanh($0)'],
    exp: ['Foundation.exp($0)'], log: ['Foundation.log($0)'], log2: ['Foundation.log2($0)'], log10: ['Foundation.log10($0)'],
    pow: ['jsPow($0, $1)'], sign: ['jsSign($0)'], imul: ['jsImul($0, $1)'], fround: ['jsFround($0)'],
    min: ['jsMin($*)', 'variadic'], max: ['jsMax($*)', 'variadic'], hypot: ['jsHypot($*)', 'variadic'],
    random: ['jsRandom()'],
};
const MATH_CONST = { PI: 'Double.pi', E: 'M_E', LN2: 'M_LN2', LN10: 'M_LN10', SQRT2: '2.0.squareRoot()', SQRT1_2: '(0.5).squareRoot()', LOG2E: 'M_LOG2E' };

// ------------------------------------------------------------------ classes the translator can construct
const TYPED = { Float64Array: '.f64', Float32Array: '.f32', Int32Array: '.i32', Uint32Array: '.u32', Int16Array: '.i16', Uint16Array: '.u16', Uint8Array: '.u8', Uint8ClampedArray: '.u8c', Int8Array: '.i8' };

// ------------------------------------------------------------------ methods of number arrays and typed arrays (JSNums)
const NUMS = {
    push: { code: '$o.push($*)', t: 'num', args: 'num' },
    pop: { code: '$o.pop()', t: 'num', args: [] },
    fill: { code: '$o.fill($0)', t: 'nums' },
    slice: { code: '$o.slice($*)', t: 'nums' },
    subarray: { code: '$o.slice($*)', t: 'nums' },
    set: { code: '$o.set($0, $1)', t: 'void', args: ['nums', 'num'] },
    indexOf: { code: 'Double($o.a.firstIndex(of: $0) ?? -1)', t: 'num' },
    includes: { code: 'jsNumsIncludes($o, $0)', t: 'bool' },
};

// ------------------------------------------------------------------ global functions and values
const GLOBALS = {
    String: { code: 'JS.str($0.s)', t: 'js', args: ['js'] },
    Number: { code: '$0.n', t: 'num', args: ['js'] },
    Boolean: { code: '$0.truthy', t: 'bool', args: ['js'] },
    isFinite: { code: '$0.isFinite', t: 'bool' },
    isNaN: { code: '$0.isNaN', t: 'bool' },
    parseFloat: { code: 'jsParseFloat($0.s)', t: 'num', args: ['js'] },
    parseInt: { code: 'jsParseInt($*)', t: 'num', args: 'js' },
    atob: { code: 'JS.str(jsAtob($0.s))', t: 'js', args: ['js'] },
};
const GLOBAL_VALUES = { self: 'jsGlobal', window: 'jsGlobal', globalThis: 'jsGlobal' };
// static functions of the language's objects: Object.keys(o) ...
const STATIC = {
    'Object.keys': { code: 'JS.array(jsKeys($0).map(JS.str))', t: 'js', args: ['js'] },
    'Array.isArray': { code: '{ if case .arr = $0 { return true }; if case .nums = $0 { return true }; return false }()', t: 'bool', args: ['js'] },
    'Number.isFinite': { code: '{ if case .num(let v) = $0 { return v.isFinite }; return false }()', t: 'bool', args: ['js'] },
    'performance.now': { code: 'jsNow()', t: 'num', args: [] },
    'Date.now': { code: 'jsDateNow()', t: 'num', args: [] },
    'Number.isInteger': { code: '{ if case .num(let v) = $0 { return v.isFinite && v == v.rounded() }; return false }()', t: 'bool', args: ['js'] },
    'String.fromCharCode': { code: 'JS.str(String(utf16CodeUnits: [UInt16(truncatingIfNeeded: jsToInt32($0))], count: 1))', t: 'js' },
};

// ------------------------------------------------------------------ the interface js2swift uses
const unresolved = (n, name) => n && n.type === 'Identifier' && n.name === name && !n._b;
const ty = k => ({ k });

function fill(tpl, o, args) {
    return tpl.replace(/\$o/g, () => o).replace(/\$\*/g, () => args.join(', ')).replace(/\$(\d)/g, (_, i) => args[+i] !== undefined ? args[+i] : 'Double.nan');
}
function convArgs(args, want) {
    return args.map((a, i) => {
        const w = Array.isArray(want) ? (want[i] || 'num') : (want || 'num');
        return H.conv(a, ty(w));
    });
}

exports.member = function (objNode, prop, objT, node, o) {
    if (unresolved(objNode, 'Math') && MATH_CONST[prop]) return { t: ty('num'), code: o ? MATH_CONST[prop] : undefined };
    if (objT.k === 'js' && prop === 'length') return { t: ty('num'), code: o ? `${paren(o.code)}["length"].n` : undefined };
    return null;
};

exports.call = function (objNode, prop, objT, argT, node, o, args) {
    const emit = !!o;
    if (unresolved(objNode, 'Math') && MATH[prop]) {
        const [tpl] = MATH[prop];
        return { t: ty('num'), code: emit ? fill(tpl, '', convArgs(args, 'num')) : undefined };
    }
    if (objNode.type === 'Identifier' && !objNode._b && STATIC[objNode.name + '.' + prop]) {
        const r = STATIC[objNode.name + '.' + prop];
        return { t: ty(r.t), code: emit ? fill(r.code, '', convArgs(args, r.args)) : undefined };
    }
    if ((objT.k === 'nums' || objT.k === 'earr') && prop && NUMS[prop]) {
        const r = NUMS[prop];
        if (prop === 'push' && !emit) return { t: ty('num'), pushInto: argT.every(t => t.k === 'num' || t.k === 'bool') ? ty('nums') : ty('js') };
        return { t: ty(r.t), code: emit ? fill(r.code, paren(o.code), convArgs(args, r.args)) : undefined };
    }
    if (objT.k === 'nums' || objT.k === 'earr') {
        // any other array method: through a JS value that shares the same storage
        return { t: ty('js'), code: emit ? `JS.nums(${o.code}).method(${JSON.stringify(prop)}${args.map(a => ', ' + H.conv(a, ty('js'))).join('')})` : undefined };
    }
    return null;
};

exports.spreadCall = function (callee, node) {
    const a = node.arguments;
    if (unresolved(callee.object, 'Math') && /^(min|max|hypot)$/.test(callee.property.name)) {
        // Math.max(a, ...b): the numbers as one [Double]
        const parts = []; let run = [];
        for (const x of a) {
            if (x.type === 'SpreadElement') { if (run.length) parts.push(`[${run.join(', ')}]`); run = []; parts.push(`${paren(H.conv(H.ex(x.argument), ty('nums')))}.a`); }
            else run.push(H.conv(H.ex(x), ty('num')));
        }
        if (run.length) parts.push(`[${run.join(', ')}]`);
        return { code: `js${callee.property.name[0].toUpperCase() + callee.property.name.slice(1)}A(${parts.length > 1 ? 'jsCatD(' + parts.join(', ') + ')' : parts[0]})`, t: ty('num') };
    }
    return null;
};

exports.construct = function (node, argT, args) {
    const c = node.callee, emit = !!args;
    if (c.type !== 'Identifier' || c._b) return null;
    if (TYPED[c.name]) {
        if (argT.length > 1) return null;                    // views over a buffer: not supported
        const k = TYPED[c.name];
        if (!emit) return { t: ty('nums') };
        if (!args.length) return { t: ty('nums'), code: `JSNums(count: 0, kind: ${k})` };
        const a = args[0], at = argT[0].k;
        if (at === 'num') return { t: ty('nums'), code: `JSNums(count: jsCount(${H.conv(a, ty('num'))}), kind: ${k})` };
        if (at === 'nums') return { t: ty('nums'), code: `JSNums(${paren(a.code)}.a, kind: ${k})` };
        return { t: ty('nums'), code: `{ let v = ${H.conv(a, ty('js'))}; if case .num(let n) = v { return JSNums(count: jsCount(n), kind: ${k}) }; return JSNums(v.asNums.a, kind: ${k}) }()` };
    }
    if (c.name === 'Map' && argT.length === 0) return { t: ty('js'), code: emit ? 'JS.map(JSMap())' : undefined };
    if (c.name === 'Set' && argT.length === 0) return { t: ty('js'), code: emit ? 'JS.map(JSMap(set: true))' : undefined };
    // Map and Set from an iterable; a WeakMap is a Map here (keys by identity, never collected while the program lives)
    if (/^(Map|Set|WeakMap|WeakSet)$/.test(c.name) && argT.length <= 1)
        return { t: ty('js'), code: emit ? `jsNewMap(${args.length ? H.conv(args[0], ty('js')) : 'JS.undefined'}, set: ${/Set/.test(c.name)})` : undefined };
    if (c.name === 'RegExp' && argT.length >= 1)
        return { t: ty('js'), code: emit ? `jsRegExp(${H.conv(args[0], ty('js'))}.s, ${args[1] ? H.conv(args[1], ty('js')) + '.s' : '""'})` : undefined };
    if (/^(Error|TypeError|RangeError|SyntaxError|ReferenceError)$/.test(c.name))
        return { t: ty('js'), code: emit ? `JS.object([("name", ${JSON.stringify(c.name)}), ("message", ${args.length ? 'JS.str(' + H.conv(args[0], ty('js')) + '.s)' : 'JS.str("")'})])` : undefined };
    if (c.name === 'Array' && argT.length === 1) return { t: ty('js'), code: emit ? `JS.array([JS](repeating: .undefined, count: jsCount(${H.conv(args[0], ty('num'))})))` : undefined };
    return null;
};

exports.global = function (name, argT, node, args) {
    const r = GLOBALS[name];
    if (!r) return null;
    return { t: ty(r.t), code: args ? fill(r.code, '', convArgs(args, r.args)) : undefined };
};
exports.globalValue = function (name) {
    if (GLOBAL_VALUES[name]) return { code: GLOBAL_VALUES[name], t: ty('js') };
    return null;
};

const paren = c => /^[\w.]+$/.test(c) ? c : `(${c})`;
exports.tables = { MATH, MATH_CONST, TYPED, NUMS, GLOBALS, GLOBAL_VALUES, STATIC };
