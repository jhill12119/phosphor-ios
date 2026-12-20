const s = 'Hello, World';
console.log(s.slice(-5), s.substring(5, 2), s.split(', ').join('|'), 'a,b,,c'.split(','), 'abc'.split(''));
console.log('x'.padStart(3, '-'), 'ab'.repeat(3), ' t '.trim() + '!', s.indexOf('o'), s.lastIndexOf('o'), s.charCodeAt(0));
console.log('2024-01-05'.replace(/(\d+)-(\d+)-(\d+)/, '$3/$2/$1'), 'aaa'.replace('a', 'b'), 'aaa'.replace(/a/g, 'b'));
console.log(`sum ${1 + 2} and ${[1, 2]}`, 'b' > 'a', 'B' < 'a', '10' < '9', 10 < 9);
console.log('camelCaseWord'.replace(/[A-Z]/g, m => '_' + m.toLowerCase()), 'x=1&y=2'.match(/(\w)=(\d)/g));
