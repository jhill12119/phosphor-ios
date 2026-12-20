console.log(String(0.1 + 0.2), String(1 / 3), String(1e21), String(1e-7), String(123456789012345680000));
console.log(String(-0), String(NaN), String(-Infinity), (-0).toFixed(2), (1.005).toFixed(2), (2.5).toFixed(0));
console.log((255).toString(16), (0.5).toString(2), parseInt('08'), parseInt('0x1f'), parseFloat('3.14abc'), Number(''), Number(' 12 '));
console.log(Math.round(-0.5), Math.round(2.5), Math.max(), Math.min(), 5 % -3, -5 % 3, 2 ** 10);
console.log((1234.5678).toFixed(1), (0.000001234).toPrecision(2), Number.isInteger(5.0), (25).toString(36));
