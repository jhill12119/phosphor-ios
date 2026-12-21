// object Name { model { }, place { }, interact { }, var ..., on ... }: a thing in the world the player can use
// (a beacon, a door, a chest). Like a vehicle, without seats or physics.
'use strict';
const { PhosError } = require('../core/lex');
const { interactBlock, modelSchema } = require('./common');
const { instanceScope, instanceJS, modelOf } = require('./instance');

module.exports = {
  kind: 'object',
  about: 'a thing placed in the world, with a model, state, an interactions map and code',
  sharesName: true,
  schema: {
    props: {
      model: { ty: 'ref:model' },
      count: { ty: 'num', default: 1 },
      solid: { ty: 'bool', default: true, about: 'the player bumps into it' },
    },
    blocks: {
      model: modelSchema,
      place: { props: { near: { ty: 'vec3', required: true }, on: { enum: ['ground', 'water', 'air'], default: 'ground' }, spread: { ty: 'num', default: 0 } } },
      interact: interactBlock,
    },
    vars: true, fns: true,
    events: { frame: [['dt', 'num']], spawn: [], near: [], far: [] },
  },
  check(d, prog) {
    if (!d.props.model && !d.blocks.model) throw new PhosError(`object ${d.name} needs a model (model: Name, or a model { } block)`, d.loc);
    if (!d.blocks.place) throw new PhosError(`object ${d.name} needs a place { near: [x, y, z] }`, d.loc);
    d.parts = modelOf(d, prog);
  },
  scope(d, prog, scope) { instanceScope(d, prog, scope); },
  hideProps: ['model', 'count', 'solid'],
  emit: {
    js(d, prog) {
      const pl = d.blocks.place.props;
      return instanceJS(d, prog, {
        parts: d.parts, count: d.props.count.value, solid: d.props.solid.value,
        place: { near: pl.near.value, on: pl.on.value, spread: pl.spread.value },
      });
    },
  },
};
