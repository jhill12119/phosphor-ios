const o = { n: 3, get() { return this.n; }, twice: function () { return [1, 2].map(x => x * this.n); } };
console.log(o.get(), o.twice().join(), o.get.call({ n: 7 }), o.get.apply({ n: 8 }, []), o.get.bind({ n: 9 })());
const P = { render(a) { return 'base ' + a + ' ' + this.tag; } };
const R = P.render;
P.render = function (a) { return 'wrapped(' + R.call(this, a) + ')'; };
const inst = { tag: 'i1', render(a) { return P.render.call(this, a); } };
console.log(inst.render('x'));
