// map Name { world, size, runs, fn color(x: num, z: num) -> color { } }: a map drawn from a world, a pixel at a
// time, by its color function: size x size pixels over the world's extent. With runs: a thread, it is drawn there
// (a web worker; a dispatch queue in Swift), so the game never waits on it.
'use strict';
const { PhosError } = require('../core/lex');
const { pureKind, pureJS, pureSwift, fixed } = require('./world');

const map = pureKind('map', 'a map image drawn from a world by a color function, on a thread', {
  world: { ty: 'ref:world', required: true },
  size: { ty: 'num', default: 256, about: 'pixels across' },
  runs: { ty: 'ref:thread', about: 'the thread it is drawn on (main when not given)' },
}, ['color']);
const check0 = map.check;
map.check = (d, prog) => {
  check0(d, prog);
  const c = d.fns.find(f => f.name === 'color');
  if (c.params.length !== 2) throw new PhosError(`${d.name}.color takes (x, z), the world point of the pixel`, c.loc);
};
map.emit = {
  js(d) {
    const o = Object.assign(fixed(d), { world: d.props.world.ref.name, runs: d.props.runs ? d.props.runs.ref.name : null });
    return pureJS(d) + `P.define('map', ${JSON.stringify(d.name)}, Object.assign(${JSON.stringify(o)}, { color: ${JSON.stringify(d.name + '$color')}, fns: { ${d.fns.map(f => `${f.name}: ${d.name}$${f.name}`).join(', ')} } }));\n`;
  },
  swift(d) {
    const w = d.props.world.ref.name, th = d.props.runs ? `thread_${d.props.runs.ref.name}` : 'PhosThread.main';
    // the pixels (RGBA, 8 bits each), drawn on the map's thread; done is called on the main thread
    const render = `  static func render(done: @escaping ([UInt8], Int) -> Void) {
    let n = Int(size), ext = ${w}.size
    ${th}.run {
      var px = [UInt8](repeating: 0, count: n * n * 4)
      for j in 0..<n { for i in 0..<n {
        let x = (Double(i) + 0.5) / Double(n) * ext - ext / 2, z = (Double(j) + 0.5) / Double(n) * ext - ext / 2
        let c = color(x, z), o = (j * n + i) * 4
        // as the web's Uint8ClampedArray: halves to even, NaN to 0
        for k in 0..<4 { let v = c[k] * 255; px[o + k] = v.isNaN ? 0 : UInt8(max(0, min(255, v.rounded(.toNearestOrEven)))) }
      } }
      DispatchQueue.main.async { done(px, n) }
    }
  }
`;
    return pureSwift(d, render);
  },
};
map.pure = true;
module.exports = map;
