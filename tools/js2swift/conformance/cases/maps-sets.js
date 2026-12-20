const m = new Map([['b', 1], ['a', 2]]);
m.set('c', 3); m.delete('b'); m.set('b', 4);
console.log([...m.keys()].join(), [...m.values()].join(), m.size, m.get('zz'), m.has('a'));
const obj = {};
const om = new Map(); om.set(obj, 'objkey'); om.set(NaN, 'nan');
console.log(om.get(obj), om.get({}), om.get(NaN));
const s = new Set([3, 1, 3, 2, 1]);
console.log([...s].join(), s.size, s.has(2));
let t = 0; for (const [k, v] of m) t += v; console.log(t);
