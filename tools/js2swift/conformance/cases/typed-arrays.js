const f = new Float32Array([0.1, 1 / 3, 16777217]);
console.log(f[0], f[1], f[2], f.length, f instanceof Float32Array);
const u = new Uint8Array(3); u[0] = 300; u[1] = -1; u[2] = 1.7;
const c = new Uint8ClampedArray(3); c[0] = 300; c[1] = -1; c[2] = 1.5;
console.log(Array.from(u).join(), Array.from(c).join());
const i = new Int16Array([40000, -40000]); console.log(i[0], i[1]);
const sub = new Float64Array([1, 2, 3, 4]).subarray(1, 3); sub[0] = 9; console.log(Array.from(sub).join(), sub.length);
