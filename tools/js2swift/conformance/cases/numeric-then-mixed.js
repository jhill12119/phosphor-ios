// a variable the translator may type as numbers that later holds something else
let v = 1; v = v + 1; v = 'two'; console.log(v, typeof v);
let maybe = 0; if (Math.random() < 2) maybe = null; console.log(maybe, maybe === null);
const grid = [[0, 0], [0, 0]]; grid[1] = 'row'; console.log(JSON.stringify(grid));
function pick(f) { return f ? 1 : 'none'; } console.log(pick(true), pick(false));
let acc = []; for (let i = 0; i < 3; i++) acc = acc.concat(i % 2 ? [{ i }] : [i]); console.log(JSON.stringify(acc));
