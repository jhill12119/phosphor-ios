// vehicle Name { model, moves, seat ..., physics { }, interact { }, var ..., on frame(dt) { } }
// Something the player gets into and drives. Its code runs while it is in the world (frame), and on its
// interactions map's actions (board, row, steer ...). enter(seat) puts the player in it, exit() out.
'use strict';
const { T } = require('../core/types');
const { PhosError } = require('../core/lex');
const { interactBlock, modelSchema } = require('./common');
const { instanceScope, instanceJS, modelOf, fnT } = require('./instance');

module.exports = {
  kind: 'vehicle',
  about: 'something the player drives: its model, seats, physics, interactions map and code',
  sharesName: true,
  schema: {
    props: {
      model: { ty: 'ref:model', about: 'a model by name, or a model { } block' },
      moves: { enum: ['ground', 'water', 'air'], default: 'ground', about: 'what it moves on' },
      count: { ty: 'num', default: 1, about: 'how many are put in the world' },
    },
    named: { seat: { ty: 'vec3', about: 'where a seat is, in the vehicle\'s own frame' } },
    blocks: {
      model: modelSchema,
      physics: { open: { ty: 'num' }, about: 'any numbers its code reads as physics.name (mass, maxSpeed, drag ...)' },
      place: { props: { near: { ty: 'vec3' }, on: { enum: ['ground', 'water', 'air'] } } },
      interact: interactBlock,
    },
    vars: true, fns: true,
    events: { frame: [['dt', 'num']], enter: [], exit: [], spawn: [] },
  },
  check(d, prog) {
    if (!d.props.model && !d.blocks.model) throw new PhosError(`vehicle ${d.name} needs a model (model: Name, or a model { } block)`, d.loc);
    d.parts = modelOf(d, prog);
    if (!(d.named.seat || []).length) throw new PhosError(`vehicle ${d.name} needs a seat (seat driver: [x, y, z])`, d.loc);
  },
  scope(d, prog, scope) {
    const phys = {}; if (d.blocks.physics) for (const k of Object.keys(d.blocks.physics.props)) phys[k] = T.num;
    const extra = {
      physics: { ty: T.obj(phys, 'physics'), mutable: false, emit: { js: 'self.physics' } },
      enter: { ty: fnT([['seat', T.text]], T.void), emit: { js: 'self.enter' } },
      exit: { ty: fnT([], T.void), emit: { js: 'self.exit' } },
      driven: { ty: T.bool, emit: { js: 'self.driven' }, impure: true },
    };
    for (const s of d.named.seat) extra[s.name] = { ty: T.text, emit: { js: JSON.stringify(s.name) } };
    instanceScope(d, prog, scope, extra);
  },
  hideProps: ['model', 'moves', 'count'],
  emit: {
    js(d, prog) {
      const phys = {}; if (d.blocks.physics) for (const [k, v] of Object.entries(d.blocks.physics.props)) phys[k] = v.value;
      const place = d.blocks.place ? { near: d.blocks.place.props.near && d.blocks.place.props.near.value, on: d.blocks.place.props.on && d.blocks.place.props.on.value } : null;
      return instanceJS(d, prog, {
        parts: d.parts, moves: d.props.moves.value, count: d.props.count.value,
        seats: Object.fromEntries(d.named.seat.map(s => [s.name, s.value.value])), physics: phys, place,
      });
    },
  },
};
