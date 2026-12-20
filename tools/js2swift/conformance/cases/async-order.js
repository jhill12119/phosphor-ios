const log = [];
setTimeout(() => { log.push('timeout'); console.log(log.join(' ')); }, 0);
Promise.resolve().then(() => log.push('micro1')).then(() => log.push('micro2'));
(async () => { log.push('async start'); await null; log.push('after await');
  try { await Promise.reject(new Error('no')); } catch (e) { log.push('caught ' + e.message); } })();
log.push('sync end');
