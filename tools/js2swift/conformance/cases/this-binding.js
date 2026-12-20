const o = { n: 3, get() { return this.n; }, arrow: () => typeof this, later() { return [1, 2].map(function () { return typeof this; }); } };
console.log(o.get(), o.later().join());
function Point(x) { this.x = x; } Point.prototype.dbl = function () { return this.x * 2; };
console.log(new Point(4).dbl());
const bound = o.get.bind({ n: 8 }); console.log(bound());
