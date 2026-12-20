console.log(JSON.stringify([10, 9, 1, 100].sort()), JSON.stringify([10, 9, 1, 100].sort((a, b) => a - b)));
const a = [1, 2, 3, 4, 5];
console.log(JSON.stringify(a.splice(1, 2, 'x')), JSON.stringify(a));
console.log([1, 2, 3].reduce((s, v) => s + v), [[1, 2], [3]].flat().length, [1, 2, 3].map((v, i) => v * i).join());
console.log([NaN].includes(NaN), [NaN].indexOf(NaN), [3, 1, 2].findIndex(v => v === 2), [1, 2, 3].at(-1));
console.log(JSON.stringify(Array.from({ length: 3 }, (_, i) => i * i)), JSON.stringify([...'abc']), JSON.stringify(new Array(3).fill(0)));
console.log(JSON.stringify([5, 1, 4].slice().reverse()), [1, [2, [3]]].toString(), String([null, undefined, 1]));
const st = [{ n: 'b', v: 1 }, { n: 'a', v: 1 }, { n: 'c', v: 0 }].sort((x, y) => x.v - y.v);
console.log(st.map(o => o.n).join(''));
