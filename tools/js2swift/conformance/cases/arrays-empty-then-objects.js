// an empty [] that later holds objects (the Open World terrain list was emptied by this)
const list = [];
for (let i = 0; i < 3; i++) list.push({ k: i });
console.log(list.length, JSON.stringify(list));
const nums = [];
nums.push(1.5); nums.push(2);
console.log(JSON.stringify(nums));
const mixed = [1, 2];
mixed.push('x'); mixed.push(null);
console.log(JSON.stringify(mixed), mixed.length);
const later = [];
later[2] = 'c';
console.log(later.length, JSON.stringify(later));
