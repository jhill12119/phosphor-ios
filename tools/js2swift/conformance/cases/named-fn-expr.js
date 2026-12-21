// a named function expression calls itself by its name, which is bound inside it alone (build.js ttWatch did not
// run again: requestAnimationFrame(ttWatch) read a global)
let n = 0;
(function tick() { n++; if (n < 4) tick(); })();
console.log('ticks', n);
const q = [];
const later = f => q.push(f);
let m = 0;
(function again() { m++; if (m < 3) later(again); })();
while (q.length) q.shift()();
console.log('again', m);
const fact = function f(k) { return k <= 1 ? 1 : k * f(k - 1); };
console.log('fact', fact(6), typeof f);
const o = { count: 0, go: function step(x) { this.count += x; return x > 0 ? step.call(this, x - 1) : this.count; } };
console.log('step', o.go(4));
