const { a, b = 5, ...rest } = { a: 1, c: 3, d: 4 };
console.log(a, b, JSON.stringify(rest));
const [x, , y = 9, ...zs] = [1, 2, undefined, 4, 5];
console.log(x, y, zs.join());
function f({ p = 1, q } = {}, ...more) { return [p, q, more.length].join(); }
console.log(f(), f({ q: 2 }, 7, 8));
let m = 1, n = 2; [m, n] = [n, m]; console.log(m, n);
