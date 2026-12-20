console.log(1 == '1', 0 == '', null == undefined, null == 0, NaN == NaN, [] == false, '0' == false);
console.log('5' * '2', '5' + 2, 5 + null, 5 + undefined, true + 1, [] + [], [1] + [2], typeof (1 + ''));
console.log(typeof null, typeof undefined, typeof [], typeof (() => 1), typeof 'x', typeof 1n === 'bigint' ? 'big' : 'no');
console.log(!!'', !!'0', !![], !!0, !!NaN, '' || 'd', 0 ?? 'd', null ?? 'd');
let u; console.log(u, String(u), u + 1, JSON.stringify({ u }), JSON.stringify([u]));
