class Shape { constructor(n) { this.n = n; } area() { return 0; } get label() { return this.n + ':' + this.area(); } static make(n) { return new Shape(n); } }
class Sq extends Shape { constructor(s) { super('sq'); this.s = s; } area() { return this.s * this.s; } }
const q = new Sq(3);
console.log(q.label, Shape.make('base').label, q instanceof Shape, q instanceof Sq);
class Counter { #n = 0; inc() { this.#n++; return this; } get value() { return this.#n; } }
console.log(new Counter().inc().inc().value);
