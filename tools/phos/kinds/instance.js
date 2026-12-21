// What vehicles and objects share: things placed in the world, with a model, state (var), an interactions map,
// and code run on events. Each one in the world is an instance; its code sees it as self.
'use strict';
const { T } = require('../core/types');
const { printer } = require('../backends/code');
const { inputScope, partsOf, js } = require('./common');

const fnT = (params, ret) => T.fn(params.map(([name, ty]) => ({ name, ty })), ret);

// names every instance's code has, and how each prints in JS (self is the instance)
function instanceScope(d, prog, scope, extra = {}) {
  const put = (name, ty, js, more) => scope.set(name, Object.assign({ ty, mutable: false, emit: { js } }, more));
  put('input', inputScope(d), 'self.input');
  const parts = {}; for (const p of d.parts || []) parts[p.name] = Object.assign(T.obj({ glow: T.num, color: T.color, visible: T.bool, at: T.vec3, turn: T.vec3 }, `part ${p.name}`));
  put('part', T.obj(parts, 'part'), 'self.parts');
  put('position', T.vec3, 'self.pos', { impure: true });
  put('time', T.num, 'P.time', { impure: true });
  put('player', T.obj({ position: T.vec3, riding: T.bool }, 'player'), 'P.player', { impure: true });
  put('move', fnT([['by', T.vec3]], T.void), 'self.move');
  put('moveTo', fnT([['to', T.vec3]], T.void), 'self.moveTo');
  put('turnTo', fnT([['heading', T.num]], T.void), 'self.turnTo');
  put('forward', fnT([['heading', T.num]], T.vec3), 'P.forward');
  put('ground', fnT([['x', T.num], ['z', T.num]], T.num), 'P.ground');
  put('show', fnT([['ui', T.text]], T.void), 'P.showUI');
  put('hide', fnT([['ui', T.text]], T.void), 'P.hideUI');
  put('say', fnT([['text', T.text]], T.void), 'P.say');
  for (const [k, v] of Object.entries(extra)) scope.set(k, v);
}

// the instance kinds' JS: P.define(kind, name, { ..., state(), on: { event(self, ...) } , fns })
function instanceJS(d, prog, fields) {
  const pr = printer({ lang: 'js', decl: d, fnName: (n) => `self.fn.${n}` });
  const state = d.vars.map(v => `${js(v.name)}: ${v.value ? pr.expr(v.value) : 'null'}`).join(', ');
  const on = d.ons.map(o => `    ${js(o.event)}: function (self${o.params.map(p => ', ' + p.name).join('')}) {\n${indent(pr.stmts(o.body, 3))}    }`).join(',\n');
  const fns = d.fns.map(f => `    ${js(f.name)}: function (self${f.ptys.map(p => ', ' + p.name).join('')}) {\n${indent(pr.stmts(f.body, 3))}    }`).join(',\n');
  const ia = d.blocks.interact ? d.blocks.interact.actions.map(a => ({ name: a.name, inputs: a.inputs })) : [];
  const all = Object.assign({}, fields, { interact: ia });
  return `P.define(${js(d.kind)}, ${js(d.name)}, {\n` +
    Object.entries(all).map(([k, v]) => `  ${k}: ${js(v)},\n`).join('') +
    `  state: (self) => ({ ${state} }),\n` +
    `  on: {\n${on}\n  },\n` +
    `  fn: {\n${fns}\n  },\n` +
    `});\n`;
}
// the printer writes self.fn.name(args); the instance's fns take self first: P binds them (runtime)
const indent = (s) => s;

// the model: model: Name, or an inline model { } block
function modelOf(d, prog) {
  if (d.blocks.model) return partsOf(d.blocks.model, prog);
  if (d.props.model) { const m = d.props.model.ref; return m.parts || partsOf(m, prog); }
  return [];
}

module.exports = { instanceScope, instanceJS, modelOf, fnT };
