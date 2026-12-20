function f(n) { if (n > 2) throw new Error('too big ' + n); return n; }
for (const n of [1, 3]) {
  try { console.log('ok', f(n)); } catch (e) { console.log('caught', e.message); } finally { console.log('finally', n); }
}
function g() { try { f(5); } catch (e) { throw new Error('wrapped: ' + e.message); } }
try { g(); } catch (e) { console.log(e.message); }
try { null.x; } catch (e) { console.log('type error', e instanceof TypeError); }
try { throw { code: 7 }; } catch ({ code }) { console.log('code', code); }
function h() { try { return 'try'; } finally { console.log('h finally'); } }
console.log(h());
