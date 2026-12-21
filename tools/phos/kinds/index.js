// Every kind of declaration the language has. Adding one: a file here exporting { kind, about, schema, emit: { js,
// swift? } } (see README.md, "Adding to the language"), and a line below. Nothing else changes: the parser takes any
// kind, the checker reads its schema, and a kind with no swift emitter reaches the app through its JS (js2swift).
'use strict';
const list = [
  require('./model'),
  require('./vehicle'),
  require('./object'),
  require('./ui'),
  require('./shader'),
  require('./world'),
  require('./map'),
  require('./thread'),
];
module.exports = Object.fromEntries(list.map(k => [k.kind, k]));
