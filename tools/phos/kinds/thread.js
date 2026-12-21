// thread Name { workers: 2 }: a place work runs, off the main thread. Web: a pool of web workers, each with every
// pure function of the program. Swift: a concurrent dispatch queue (PhosThread) running the same functions natively.
// Other declarations name it (a map's runs: Ground); more uses (a fn marked @on(Ground)) are a planned addition.
'use strict';
module.exports = {
  kind: 'thread',
  about: 'where work runs: a pool of worker threads',
  schema: {
    props: {
      workers: { ty: 'num', default: 1, about: 'how many threads (web workers)', check(o, err) { if (!(o.value >= 1 && o.value <= 8 && Number.isInteger(o.value))) throw err('1 to 8'); } },
      priority: { enum: ['high', 'normal', 'low'], default: 'normal' },
    },
  },
  emit: {
    js(d) { return `P.define('thread', ${JSON.stringify(d.name)}, { workers: ${d.props.workers.value}, priority: ${JSON.stringify(d.props.priority.value)} });\n`; },
    swift(d) {
      const qos = { high: '.userInitiated', normal: '.utility', low: '.background' }[d.props.priority.value];
      return `let thread_${d.name} = PhosThread(name: ${JSON.stringify(d.name)}, workers: ${d.props.workers.value}, qos: ${qos})\n`;
    },
  },
};
