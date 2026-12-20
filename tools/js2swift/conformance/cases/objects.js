const o = { b: 1, a: 2, 10: 'ten', 2: 'two' };
console.log(Object.keys(o).join(','), JSON.stringify(o));
o.c = 3; delete o.a;
console.log(Object.entries(o).map(([k, v]) => k + '=' + v).join(';'), 'a' in o, 'c' in o, o.zz === undefined);
const p = { ...o, b: 9 };
console.log(JSON.stringify(p), JSON.stringify(Object.assign({}, { x: 1 }, { y: 2 })));
const k = 'dyn';
const q = { [k + '1']: true, m() { return 'method'; } };
console.log(JSON.stringify(q), q.m(), q?.missing?.deep, q.dyn1 ?? 'none');
