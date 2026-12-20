// a function declaration that carries properties (owBuild.frame was undefined)
const api = { tick };
function tick(x) { tick.calls = (tick.calls || 0) + 1; tick.last = x; return tick.calls; }
api.tick(5); api.tick(7);
console.log(tick.calls, tick.last, typeof api.tick);
function counter() { return ++counter.n; }
counter.n = 10;
console.log(counter(), counter());
