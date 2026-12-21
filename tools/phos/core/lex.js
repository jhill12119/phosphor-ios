// Phos lexer: source text -> tokens. Each token knows whether a newline came before it (nl), which the
// parser uses to end an expression at a line break (as Swift and Go do), so no semicolons are needed.
'use strict';

// units a number may carry, and what they turn into (meters, radians, seconds, kilograms)
const UNITS = {
  m: 1, cm: 0.01, mm: 0.001, km: 1000,
  deg: Math.PI / 180, rad: 1,
  s: 1, ms: 0.001, min: 60,
  kg: 1,
};

const PUNCT = ['...', '..', '->', '=>', '==', '!=', '<=', '>=', '&&', '||', '+=', '-=', '*=', '/=',
  '{', '}', '(', ')', '[', ']', ',', ':', ';', '.', '=', '<', '>', '+', '-', '*', '/', '%', '!', '?', '|', '@'];

class PhosError extends Error {
  constructor(msg, loc) { super(loc ? `${loc.file}:${loc.line}:${loc.col}: ${msg}` : msg); this.loc = loc; }
}

function lex(src, file = '<input>') {
  const out = [];
  let i = 0, line = 1, col = 1, nl = true;
  const loc = () => ({ file, line, col });
  const adv = (n) => { for (let k = 0; k < n; k++) { if (src[i] === '\n') { line++; col = 1; } else col++; i++; } };
  while (i < src.length) {
    const c = src[i];
    if (c === '\n') { nl = true; adv(1); continue; }
    if (c === ' ' || c === '\t' || c === '\r') { adv(1); continue; }
    if (c === '/' && src[i + 1] === '/') { while (i < src.length && src[i] !== '\n') adv(1); continue; }
    if (c === '/' && src[i + 1] === '*') {
      const s = loc(); adv(2);
      while (i < src.length && !(src[i] === '*' && src[i + 1] === '/')) adv(1);
      if (i >= src.length) throw new PhosError('a comment that never ends', s);
      adv(2); continue;
    }
    const at = loc();
    const push = (t) => { t.loc = at; t.nl = nl; nl = false; out.push(t); };
    // a color: #rgb, #rrggbb, #rrggbbaa
    if (c === '#') {
      const m = /^#([0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b/.exec(src.slice(i));
      if (!m) throw new PhosError('a color is #rgb, #rrggbb or #rrggbbaa', at);
      let h = m[1]; if (h.length === 3) h = h.split('').map(x => x + x).join('');
      const v = []; for (let k = 0; k < h.length; k += 2) v.push(parseInt(h.slice(k, k + 2), 16) / 255);
      if (v.length === 3) v.push(1);
      push({ t: 'color', v, text: m[0] }); adv(m[0].length); continue;
    }
    if (/[0-9]/.test(c) || (c === '.' && /[0-9]/.test(src[i + 1] || '') && src[i - 1] !== '.')) {
      const m = /^(0x[0-9a-fA-F]+|[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?)/.exec(src.slice(i));
      // 1..4 is a range, not 1. then .4
      let text = m[0];
      if (/^[0-9]+\.$/.test(text)) text = text.slice(0, -1);
      if (src.slice(i + text.length, i + text.length + 2) === '..' && text.endsWith('.')) text = text.slice(0, -1);
      const n = Number(text);
      adv(text.length);
      let unit = null;
      const u = /^(km|cm|mm|ms|min|deg|rad|kg|m|s)(?![A-Za-z0-9_])/.exec(src.slice(i));
      if (u) { unit = u[1]; adv(u[1].length); }
      push({ t: 'num', v: unit ? n * UNITS[unit] : n, int: !unit && /^[0-9]+$/.test(text), unit, text: text + (unit || '') });
      continue;
    }
    if (/[A-Za-z_]/.test(c)) {
      const m = /^[A-Za-z_][A-Za-z0-9_]*/.exec(src.slice(i));
      push({ t: 'id', v: m[0] }); adv(m[0].length); continue;
    }
    if (c === '"') {
      // "text", with \n \t \" \\ and {expr} interpolation (kept as parts for the parser)
      let s = '', parts = [];
      adv(1);
      while (i < src.length && src[i] !== '"') {
        if (src[i] === '\\') {
          const e = src[i + 1]; s += e === 'n' ? '\n' : e === 't' ? '\t' : e; adv(2); continue;
        }
        if (src[i] === '{') {
          let depth = 1, j = i + 1;
          while (j < src.length && depth) { if (src[j] === '{') depth++; else if (src[j] === '}') depth--; j++; }
          if (depth) throw new PhosError('a { in a text that never closes', loc());
          parts.push(s); s = '';
          parts.push({ src: src.slice(i + 1, j - 1), loc: loc() });
          adv(j - i); continue;
        }
        if (src[i] === '\n') throw new PhosError('a text that runs past the end of its line', at);
        s += src[i]; adv(1);
      }
      if (i >= src.length) throw new PhosError('a text that never ends', at);
      adv(1);
      parts.push(s);
      push(parts.length === 1 ? { t: 'str', v: parts[0] } : { t: 'tmpl', parts });
      continue;
    }
    const p = PUNCT.find(p => src.startsWith(p, i));
    if (!p) throw new PhosError(`an unexpected character ${JSON.stringify(c)}`, at);
    push({ t: 'p', v: p }); adv(p.length);
  }
  out.push({ t: 'eof', loc: loc(), nl: true });
  return out;
}

module.exports = { lex, PhosError, UNITS };
