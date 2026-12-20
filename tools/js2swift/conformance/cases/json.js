const v = { a: [1, { b: null }], s: 'q"uote', n: 1.5, u: undefined, f() {}, d: new Date(0).getTime() };
console.log(JSON.stringify(v));
console.log(JSON.stringify(v, null, 2));
const back = JSON.parse('{"x":[1,2,{"y":"z"}],"t":true,"n":null}');
console.log(back.x[2].y, back.t, back.n, Array.isArray(back.x));
console.log(JSON.stringify([NaN, Infinity, -0]), JSON.stringify(' \n'));
