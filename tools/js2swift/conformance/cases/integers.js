console.log(7 / 2 | 0, -7 / 2 | 0, 2147483648 | 0, 4294967295 >>> 0, -1 >>> 0, 1 << 31, 1 << 32, -16 >> 2, -16 >>> 28);
console.log(Math.imul(0x7fffffff, 3), 0xff & 0x0f, 5 ^ 3, ~5, ~~3.7, ~~-3.7, (2 ** 53 + 1) === 2 ** 53);
let h = 2166136261; for (const c of 'phosphor') { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619) >>> 0; } console.log(h);
