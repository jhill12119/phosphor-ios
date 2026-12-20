// function declarations hold their function from the top of the scope, even reassigned ones
console.log(early(2));
function early(x) { return x * 3; }
let swap = 0;
console.log(later());
function later() { return 'first'; }
later = () => 'second';
console.log(later());
function outer() { return inner(); function inner() { return 'inner'; } }
console.log(outer());
