// ui Name { shows: Rowboat, place: "bottom center", row { label speed { text: "..." } button leave { ... } } }
// Screen UI: rows and columns of labels, buttons, bars and images. Texts are code ("{round(vehicle.speed)} km/h"),
// redrawn when they change. With shows: a vehicle or object, the UI is up while the player rides or is near it, and
// its code sees that one as vehicle (or object); a button's action: runs one of its actions.
// Web: page elements (the app shows them as the page's own, IslanderJSOverlay). Swift: SwiftUI is a planned addition.
'use strict';
const { PhosError } = require('../core/lex');
const { T, typeBody } = require('../core/types');
const { printer } = require('../backends/code');
const { fnT } = require('./instance');

const PLACES = ['top left', 'top center', 'top right', 'center left', 'center', 'center right', 'bottom left', 'bottom center', 'bottom right'];
const ELEMENTS = ['row', 'column', 'label', 'button', 'bar', 'image', 'spacer'];
const element = {
  props: {
    text: { ty: 'expr', about: 'the text (code: "{...}" shows a value)' },
    value: { ty: 'expr', about: 'a bar\'s fill, 0 to 1 (code)' },
    visible: { ty: 'expr', about: 'shown when this is true (code)' },
    action: { ty: 'expr', about: 'the shown vehicle\'s or object\'s action a button runs' },
    color: { ty: 'color' }, background: { ty: 'color' },
    size: { ty: 'num', about: 'text size, points' },
    width: { ty: 'num' }, height: { ty: 'num' }, gap: { ty: 'num' },
    src: { ty: 'text', about: 'an image\'s address' },
  },
  many: true,
};
element.blocks = Object.fromEntries(ELEMENTS.map(k => [k, element]));

module.exports = {
  kind: 'ui',
  about: 'screen UI: rows and columns of labels, buttons, bars and images, with live texts',
  schema: {
    props: {
      shows: { ty: 'expr', about: 'the vehicle or object it is for (it shows while that one is in use)' },
      place: { ty: 'text', default: 'bottom center', check(o, err) { if (!PLACES.includes(o.value)) throw err(`one of: ${PLACES.join(', ')}`); } },
      visible: { ty: 'expr' },
    },
    blocks: element.blocks,
  },
  check(d, prog) {
    const s = d.props.shows;
    if (s) {
      if (s.expr.n !== 'id') throw new PhosError('shows: the name of a vehicle or object', s.loc);
      const t = prog.find(s.expr.name, 'vehicle') || prog.find(s.expr.name, 'object');
      if (!t) throw new PhosError(`shows: no vehicle or object called ${s.expr.name}`, s.loc);
      d.shows = t;
    }
  },
  // the texts, values and taps are code: typed once every declaration's state is known
  typeExtra(d, prog) {
    const scope = new Map();
    const fields = {};
    if (d.shows) {
      for (const v of d.shows.vars) fields[v.name] = v.ty;
      if (d.shows.blocks.physics) fields.physics = T.obj(Object.fromEntries(Object.keys(d.shows.blocks.physics.props).map(k => [k, T.num])), 'physics');
      fields.position = T.vec3;
      fields.driven = T.bool;
      scope.set(d.shows.kind, { ty: T.obj(fields, `${d.shows.kind} ${d.shows.name}`), emit: { js: 'self' } });
      d.actions = d.shows.blocks.interact ? d.shows.blocks.interact.actions.map(a => a.name) : [];
    }
    scope.set('act', { ty: fnT([['action', T.text]], T.void), emit: { js: 'P.act(self)' } });
    scope.set('show', { ty: fnT([['ui', T.text]], T.void), emit: { js: 'P.showUI' } });
    scope.set('hide', { ty: fnT([['ui', T.text]], T.void), emit: { js: 'P.hideUI' } });
    scope.set('time', { ty: T.num, emit: { js: 'P.time' } });
    const ctx = { scope, decls: prog.decls, where: `ui ${d.name}` };
    const val = (p, what) => { if (!p) return; typeBody([{ n: 'return', value: p.expr, loc: p.loc }], ctx); };
    const walk = (b) => {
      for (const k of ['text', 'value', 'visible']) val(b.props[k], k);
      if (b.props.action) {
        const e = b.props.action.expr;
        if (e.n !== 'id') throw new PhosError('action: the name of an action (in the shown one\'s interact { })', e.loc);
        if (!d.shows) throw new PhosError('action: needs shows: (the vehicle or object whose action it is)', e.loc);
        if (!d.actions.includes(e.name)) throw new PhosError(`${d.shows.name} has no action ${e.name} (it has: ${d.actions.join(', ') || 'none'})`, e.loc);
      }
      for (const o of b.ons) {
        if (o.event !== 'tap') throw new PhosError(`a ${b.tag} has only on tap`, o.loc);
        typeBody(o.body, Object.assign({}, ctx, { where: `${b.tag} on tap` }));
      }
      for (const list of Object.values(b.blocks)) for (const c of list) walk(c);
    };
    val(d.props.visible);
    walk(d);
  },
  emit: {
    js(d) {
      const pr = printer({ lang: 'js', decl: d });
      const fn = (p) => p ? `(self) => ${pr.expr(p.expr)}` : 'null';
      const node = (b, depth) => {
        const I = '  '.repeat(depth);
        const kids = [];
        // children keep the order they were written in
        for (const m of b.node.body) if (m.n === 'block') kids.push(b.blocks[m.tag].find(x => x.node === m));
        const fixed = {};
        for (const k of ['color', 'background', 'size', 'width', 'height', 'gap', 'src']) if (b.props[k]) fixed[k] = b.props[k].value;
        const tap = b.ons.find(o => o.event === 'tap');
        return `${I}{ type: ${JSON.stringify(b.tag)}, name: ${JSON.stringify(b.name)}, text: ${fn(b.props.text)}, value: ${fn(b.props.value)}, visible: ${fn(b.props.visible)},\n` +
          `${I}  action: ${b.props.action ? JSON.stringify(b.props.action.expr.name) : 'null'}, style: ${JSON.stringify(fixed)},\n` +
          `${I}  tap: ${tap ? `(self) => {\n${pr.stmts(tap.body, depth + 2)}${I}  }` : 'null'},\n` +
          `${I}  children: [${kids.length ? '\n' + kids.map(k => node(k, depth + 2)).join(',\n') + '\n' + I + ' ' : ''}] }`;
      };
      const top = [];
      for (const m of d.body) if (m.n === 'block') top.push(d.blocks[m.tag].find(x => x.node === m));
      return `P.define('ui', ${JSON.stringify(d.name)}, { shows: ${JSON.stringify(d.shows ? d.shows.name : null)}, place: ${JSON.stringify(d.props.place.value)}, visible: ${fn(d.props.visible)},\n  children: [\n${top.map(t => node(t, 2)).join(',\n')}\n  ] });\n`;
    },
  },
};
