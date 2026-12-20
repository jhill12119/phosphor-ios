function d(a, b = a * 2, c) { return [a, b, c].join('/'); }
console.log(d(1), d(1, undefined, 3), d(1, null));
function r(first, ...others) { return first + ':' + others.length; }
console.log(r(), r(1, 2, 3), Math.max(...[4, 9, 2]));
const add = (x) => (y) => x + y; console.log(add(2)(3));
function count() { return arguments.length; } console.log(count(1, 2, 3));
console.log([1, 2, 3].map(String).join('+'), ['1', '2', '3'].map(Number).reduce((a, b) => a + b));
