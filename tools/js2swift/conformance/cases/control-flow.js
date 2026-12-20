outer: for (let i = 0; i < 3; i++) { for (let j = 0; j < 3; j++) { if (j === 1) continue outer; if (i === 2) break outer; console.log(i, j); } }
function sw(v) { const r = []; switch (v) { case 1: r.push('one'); case 2: r.push('two'); break; default: r.push('other'); case 3: r.push('three'); } return r.join(); }
console.log(sw(1), sw(2), sw(3), sw(9));
let k = 0; do { k++; } while (k < 5); console.log(k);
const o = { x: 1, y: 2 }; const ks = []; for (const key in o) ks.push(key); console.log(ks.join());
console.log([1, 2, 3].some(v => v > 2) ? 'yes' : 'no', 0 || null || 'last');
