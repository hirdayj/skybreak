// A watch: a small function the app wrote looks at the page again and again, as fast as the page allows, and says what to do now.
// It can only look, and Chrome itself proves that (`throwOnSideEffect`). The clicks and keys are done here, as real ones, and only
// on things the app has allowed. So it is as quick as a program inside the page, it can always be stopped, and it can't do
// anything on its own.
import { BridgeError, clampInt } from './protocol.js';
import { collecting, kit, stepping } from './many.js';

export const KEYS_TO_CHECK = new Set(['enter', 'space']);
const LONGEST_TEXT = 5000;
const LONGEST_MEMORY = 200000;

/**
 * Runs inside the page, and may change nothing there. `look` is what the app wrote, `helpers` what it can use.
 * Answers in plain data: `{act, memory, done, value}`.
 */
export function helpers(exact = true) {
  // On a real page every call of a function costs about 0.1 ms while Chrome makes sure that nothing changes, and reading a
  // property costs nothing. So these go through long lists with plain loops, put words together, and search them once.
  const drawn = (el) => !el.checkVisibility || el.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  const shown = (el) => {
    // Nothing that is laid out has a size of 0 here. Pictures made of shapes don't have this one.
    if (el.offsetWidth === 0 || el.offsetHeight === 0) return false;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && drawn(el);
  };
  const listed = (nodes) => { const list = []; for (let i = 0, n = nodes.length; i < n; i++) list[i] = nodes[i]; return list; };
  /** The parts a page builds for itself (open shadow roots), and frames of the same site. */
  const roots = (inside) => {
    const every = inside.querySelectorAll('*'), list = [];
    for (let i = 0, n = every.length, k = 0; i < n; i++) {
      const el = every[i], own = el.shadowRoot || (el.localName === 'iframe' || el.localName === 'frame' ? el.contentDocument : null);
      if (own) list[k++] = own;
    }
    return list;
  };
  /** Also in those, but only when nothing is found without them. */
  const deep = (selector, inside = document) => {
    const list = listed(inside.querySelectorAll(selector));
    if (list.length) return list;
    const own = roots(inside);
    for (let i = 0; i < own.length; i++) { const more = deep(selector, own[i]); for (let k = 0; k < more.length; k++) list[list.length] = more[k]; }
    return list;
  };
  const all = (selector, inside = document) => {
    const found = deep(selector, inside), list = [];
    for (let i = 0, k = 0; i < found.length; i++) {
      const el = found[i];
      if (el.offsetWidth === 0 || el.offsetHeight === 0) continue;
      if (el.offsetWidth === undefined ? shown(el) : drawn(el)) list[k++] = el;
    }
    return list;
  };
  const text = (el = document.body) => String((el && (el.value || el.innerText || el.textContent)) || '').trim();
  /** Where `what` is found first in words that are separated by new lines, from `from` on, and only when it fits one of them alone. */
  const search = (words, starts, what) => {
    // Chrome counts asking a pattern for its words as a change, so the app has looked beforehand (`exact`): one that asks for the
    // start or the end has to try each thing by itself.
    const pattern = what instanceof RegExp ? what : null, each = pattern && exact;
    const plain = pattern ? '' : String(what).toLowerCase(), low = pattern ? words : words.toLowerCase();
    // Rarely, a letter gets longer when it is made small.
    const same = low.length === words.length;
    let i = 0;
    return (from) => {
      let at = from < starts.length ? starts[from] : words.length;
      i = from;
      if (each) { for (; i < starts.length; i++) if (words.slice(starts[i], i + 1 < starts.length ? starts[i + 1] - 1 : -1).search(what) >= 0) return i; return -1; }
      while (at < words.length) {
        let hit;
        if (pattern) { const found = words.slice(at).search(pattern); if (found < 0) return -1; hit = at + found; } else { hit = same ? low.indexOf(plain, at) : words.toLowerCase().indexOf(plain, at); if (hit < 0) return -1; }
        while (i + 1 < starts.length && starts[i + 1] <= hit) i++;
        const end = i + 1 < starts.length ? starts[i + 1] - 1 : words.length - 1;
        if (!pattern ? hit + plain.length <= end : words.slice(starts[i], end).search(what) >= 0) return i;
        i += 1;
        if (i >= starts.length) return -1;
        at = starts[i];
      }
      return -1;
    };
  };
  /** The first visible thing with these words of its own. */
  const find = (what, selector = '*') => {
    const inside = (root) => {
      const nodes = root.querySelectorAll(selector), list = [], starts = [];
      let words = '', k = 0;
      for (let i = 0, n = nodes.length; i < n; i++) {
        const el = nodes[i], tag = el.localName;
        if (tag === 'script' || tag === 'style' || tag === 'noscript' || tag === 'title') continue;
        let own = el.ariaLabel || '';
        if (!own && tag === 'input' && (el.type === 'button' || el.type === 'submit')) own = el.value;
        if (selector === '*') { for (let c = el.firstChild; c; c = c.nextSibling) if (c.nodeType === 3) own += ' ' + c.data; } else own += ' ' + el.textContent;
        if (!own) continue;
        list[k] = el;
        starts[k++] = words.length;
        words += own + '\n';
      }
      const next = search(words, starts, what);
      for (let i = next(0); i >= 0; i = next(i + 1)) if (shown(list[i])) return list[i];
      const own = roots(root);
      for (let i = 0; i < own.length; i++) { const there = inside(own[i]); if (there) return there; }
      return null;
    };
    // "#name" is no word on the page, but what a thing is called in its code.
    return inside(document) || (typeof what === 'string' && what.search(/^[#.][a-z][\w-]*$/i) === 0 && all(what)[0]) || null;
  };
  /** What is drawn at a spot. Chrome doesn't count its own way of asking as only looking, so this goes down the page by itself. */
  const at = (x, y, page = document) => {
    const last = (list) => {
      for (let i = list.length - 1; i >= 0; i--) {
        const el = list[i];
        if (el.offsetWidth === 0 || el.offsetHeight === 0) continue;
        const r = el.getBoundingClientRect();
        if (x >= r.left && x < r.right && y >= r.top && y < r.bottom && r.width > 0 && r.height > 0 && drawn(el)) return el;
      }
      return null;
    };
    let el = page.body;
    for (;;) {
      const inner = last(el.children);
      if (!inner) break;
      el = inner;
    }
    if (el === page.body) el = last(page.querySelectorAll('body *')) || el;
    if (el.localName !== 'iframe' || !el.contentDocument || !el.contentDocument.body) return el;
    const r = el.getBoundingClientRect();
    return at(x - r.left - el.clientLeft, y - r.top - el.clientTop, el.contentDocument);
  };
  const middle = () => at(innerWidth / 2, innerHeight / 2);
  /** The field with this label, hint or name. */
  const field = (what, inside = document) => {
    const nodes = deep('input, textarea, select, [contenteditable=""], [contenteditable="true"], [role="textbox"], [role="combobox"]', inside), fields = [];
    let words = '';
    for (let i = 0, k = 0; i < nodes.length; i++) {
      const el = nodes[i], type = el.type;
      if (type === 'hidden' || type === 'submit' || type === 'button' || type === 'image' || type === 'reset' || el.offsetWidth === 0 || el.offsetHeight === 0) continue;
      const labels = el.labels;
      let names = '';
      if (labels) for (let j = 0; j < labels.length; j++) names += labels[j].textContent + '\u0003';
      names += (el.ariaLabel || '') + '\u0003';
      if (el.hasAttribute('aria-labelledby')) { const ids = el.getAttribute('aria-labelledby').split(/\s+/); for (let j = 0; j < ids.length; j++) { const l = document.getElementById(ids[j]); if (l) names += l.textContent + '\u0003'; } }
      names += `${el.placeholder || el.getAttribute('placeholder') || ''}\u0003${el.title || ''}\u0003${el.getAttribute('name') || ''}\u0003${el.id}`;
      fields[k++] = el;
      words += (k > 1 ? '\u0002' : '') + names;
    }
    if (!fields.length) return null;
    const plain = (s) => s.replace(/[*:\s]+/g, ' ').replace(/ ?([\u0002\u0003]) ?/g, '$1').trim();
    const names = plain(words).split('\u0002'), exact = what instanceof RegExp ? null : '\u0003' + plain(String(what)).toLowerCase() + '\u0003', part = exact && exact.slice(1, -1);
    if (exact) for (let i = 0; i < fields.length; i++) if (('\u0003' + names[i].toLowerCase() + '\u0003').includes(exact) && shown(fields[i])) return fields[i];
    for (let i = 0; i < fields.length; i++) if ((exact ? names[i].toLowerCase().includes(part) : names[i].split('\u0003').some((n) => n && n.search(what) >= 0)) && shown(fields[i])) return fields[i];
    return null;
  };
  const named = (h, s, l) => {
    if (l < 0.12) return 'black';
    if (l > 0.93) return 'white';
    if (s < 0.12) return 'gray';
    if (h < 15 || h >= 345) return l > 0.75 ? 'pink' : 'red';
    if (h < 42) return l < 0.35 ? 'brown' : 'orange';
    if (h < 68) return 'yellow';
    if (h < 170) return 'green';
    if (h < 200) return 'cyan';
    if (h < 255) return 'blue';
    return h < 295 ? 'purple' : 'pink';
  };
  /** The name of the color behind a thing: its own, or the first one behind it. */
  const color = (el) => {
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
      const c = getComputedStyle(n).backgroundColor;
      if (c === 'rgba(0, 0, 0, 0)' || c === 'transparent') continue;
      const v = c.match(/-?[\d.]+(e-?\d+)?/g) || [], r = +v[0], g = +v[1], b = +v[2], a = v[3] === undefined ? 1 : +v[3];
      if (!(a > 0.1) || v.length < 3) continue;
      if (c[0] === 'o' && c[2] === 'l' && c[3] === 'c') {
        // Lightness, strength and hue, where the hues sit a little further round.
        return named(b < 50 ? 0 : b < 85 ? 30 : b < 118 ? 55 : b < 175 ? 130 : b < 230 ? 185 : b < 280 ? 220 : b < 325 ? 275 : 330, g < 0.03 ? 0 : 1, r < 0.2 ? 0 : r > 0.97 ? 1 : 0.5);
      }
      const part = c[0] === 'c' ? 1 : 255, x = r / part, y = g / part, z = b / part;
      const max = x > y ? (x > z ? x : z) : y > z ? y : z, min = x < y ? (x < z ? x : z) : y < z ? y : z, d = max - min, l = (max + min) / 2, light = 2 * l - 1;
      const h = !d ? 0 : max === x ? ((y - z) / d + 6) % 6 : max === y ? (z - x) / d + 2 : (x - y) / d + 4;
      return named(h * 60, !d ? 0 : d / (1 - (light < 0 ? -light : light)), l);
    }
    return 'white';
  };
  return { shown, all, deep, text, find, field, at, middle, color };
}

/** Turns what the look gave back into plain data. Also runs inside the page. */
export function answerOf(out, memory, h) {
  const { color } = h;
  const LONG = 4000000;
  const isElement = (x) => x !== null && typeof x === 'object' && x.nodeType === 1;
  const plain = (x) => { const s = JSON.stringify(x === undefined ? null : x); return s === undefined || s.length > LONG ? 'null' : s; };
  // What it remembers is written down between two looks, and these would come back empty.
  const lost = (x) => isElement(x) || x instanceof Map || x instanceof Set || (Array.isArray(x) && x.some((y) => isElement(y) || (Array.isArray(y) && y.some(isElement))));
  for (const key of Object.keys(memory)) if (lost(memory[key])) return { memory: '{}', act: null, final: true, error: `m.${key} can't be remembered: only words, numbers, lists and plain objects can, no things on the page, Map or Set. Remember its text, id or number` };
  const answer = { memory: plain(memory), act: null };
  // Chrome doesn't count `{...a}` as only looking.
  const and = (more) => { for (const key of Object.keys(more)) answer[key] = more[key]; return answer; };
  if (out === null || out === undefined || out === false) return answer;
  if (typeof out !== 'object') return and({ error: 'the look must give back a thing on the page, an object such as {click: thing}, or null' });
  const wish = isElement(out) ? { click: out } : out;
  if (wish.fail) return and({ final: true, error: String(wish.fail) });
  if (Array.isArray(wish.take) && wish.take.length) answer.take = plain(wish.take);
  if (wish.at) answer.at = String(wish.at).slice(0, 60);
  // "Not done" is the same as saying nothing.
  const ends = 'done' in wish && wish.done !== false && wish.done !== undefined;
  // "The button Next" by its words is as good as the button.
  if (typeof wish.click === 'string') wish.click = h.find(wish.click);
  if (typeof wish.into === 'string') wish.into = h.field(wish.into);
  const last = ends && ('click' in wish || 'into' in wish || 'press' in wish || 'type' in wish);
  if (last && ('click' in wish || 'into' in wish) && !(wish.click || wish.into)) return answer;
  if (ends && !last) return and({ done: true, value: plain(isElement(wish.done) ? true : wish.done) });
  const act = {};
  let sign = '';
  const target = wish.click || wish.into;
  if (target) {
    if (!isElement(target)) return and({ error: 'click and into need a thing on the page' });
    const r = target.getBoundingClientRect();
    if (!target.isConnected || !(r.width > 0 && r.height > 0)) return answer;
    // A frame has its own corner to count from.
    let dx = 0, dy = 0;
    for (let page = target.ownerDocument; page !== document && page.defaultView && page.defaultView.frameElement;) {
      const frame = page.defaultView.frameElement, f = frame.getBoundingClientRect();
      dx += f.left + frame.clientLeft;
      dy += f.top + frame.clientTop;
      page = frame.ownerDocument;
    }
    const left = Math.max(r.left, -dx), right = Math.min(r.right, innerWidth - dx), top = Math.max(r.top, -dy), bottom = Math.min(r.bottom, innerHeight - dy);
    if (right - left < 1 || bottom - top < 1) return and({ away: Math.round(dy + r.top + r.height / 2 - innerHeight / 2) });
    act.at = [[0.5, 0.5], [0.25, 0.5], [0.75, 0.5], [0.5, 0.2], [0.5, 0.8]].map(([x, y]) => [dx + left + (right - left) * x, dy + top + (bottom - top) * y]);
    act.box = [target.localName, r.left, r.top, r.width, r.height];
    act.field = !!wish.into || wish.type !== undefined;
    sign = [target.localName, target.className && String(target.className), Math.round(r.left), Math.round(r.top), String(target.textContent || '').slice(0, 200), color(target)].join('|');
  }
  if (wish.type !== undefined) act.text = String(wish.type);
  if (wish.press !== undefined) act.press = String(wish.press);
  if (wish.scroll !== undefined) {
    act.scroll = Number(wish.scroll) || 0;
    // Inside a list with its own bar, when it says which one.
    if (isElement(wish.over)) { const r = wish.over.getBoundingClientRect(); act.over = [r.left + r.width / 2, r.top + r.height / 2]; }
  }
  if (wish.open !== undefined) { const to = isElement(wish.open) ? wish.open.href : wish.open; act.open = String(to); act.from = location.href; }
  // Where Enter goes is only known once the cursor is there.
  if (act.at && /^(enter|space)$/i.test(act.press || '')) return and({ final: true, error: 'give back Enter or Space on its own, in the look after the click or the text' });
  if (!Object.keys(act).length) return 'click' in wish || 'into' in wish || 'take' in wish || 'at' in wish || 'done' in wish ? answer : and({ error: 'the look gave back an object without click, type, press, scroll or done' });
  return and({ act, last: last ? plain(isElement(wish.done) ? true : wish.done) : undefined, again: wish.again === true || (wish.scroll !== undefined && !target), sign: [sign, act.text, act.press, act.scroll, act.open].join('|') });
}

export function lookExpression(code, memory, host) {
  // The long ones only go along when they are used.
  const list = /\bcollecting\(/.test(code) ? collecting : /\bstepping\(/.test(code) ? stepping : null;
  return `(() => { if (location.host !== ${JSON.stringify(host)}) return { moved: true }; if (document.readyState === 'loading') return { early: true }; `
    + `const h = (${helpers})(${/\/[^/\n]*(\^|\$|\(\?)[^/\n]*\//.test(code)}); const { shown, all, text, find, field, at, middle, color } = h; const inPage = (f) => (typeof f === 'function' ? f() : f), $ = (s) => all(s)[0] || null; const memory = ${JSON.stringify(memory)}; `
    + (list ? `const tools = (${kit})(h); const ${list.name} = (how, m) => (${list})(how, m, h, tools); ` : '')
    + `return (${answerOf})((${code}\n)(memory), memory, h); })()`;
}

/** What Chrome doesn't count as only looking, although it is harmless. A model gets told which of it is in its own code. */
function refusedBy(code) {
  const found = [
    [/\b(forEach|map|filter|some|every|find|reduce)\((?:[^()]|\([^()]*\))*=>[^;]*?(\+\+|--|[-+*]=)/, 'a variable that is changed inside a function given to forEach, map and so on (use for...of)'],
    [/\{\s*\.\.\.|,\s*\.\.\.\w+\s*\}/, '{...object}'], [/\bdelete\s/, 'delete'], [/\.matchAll\(/, 'matchAll (use match)'], [/Math\.random/, 'Math.random'],
    [/Object\.(assign|fromEntries)/, 'Object.assign and Object.fromEntries'], [/elementFromPoint/, 'elementFromPoint (use at(x, y))'], [/createElement|createTreeWalker|document\.evaluate|function\*/, 'createElement, createTreeWalker, document.evaluate and generators'],
    [/\.(click|focus|dispatchEvent|scrollIntoView|scrollTo|scrollBy)\(|\.(scrollTop|value|checked)\s*[-+]?=[^=]/, 'clicking, scrolling or setting something itself (give back {click: thing}, {scroll: 600} or {into: field, type: "text"})']
  ].filter(([sign]) => sign.test(code)).map(([, name]) => name);
  return found.length ? `. In yours it is: ${found.join('; ')}` : '. Often it is a variable changed inside forEach (use for...of), {...object} or delete';
}

/** The page is on its way to another one, or busy. Nothing has been done, so it can simply look again. */
const passes = (err) => err instanceof BridgeError && (err.code === 'navigated' || err.code === 'timeout');

/**
 * One stretch of a watch. The app asks for one after the other, so a stop, new words or a lost connection end it within a moment.
 * `page` does the looking and acting. `host` is the site it stays on, and `live()` turns false when it has to end at once.
 */
export async function watch(page, params, now = () => performance.now(), rest = (ms) => new Promise((r) => setTimeout(r, ms))) {
  if (typeof params.code !== 'string' || !params.code.trim() || params.code.length > 400000) throw new BridgeError('bad_request', 'code must be a function.');
  const until = now() + clampInt(params.timeoutMs, 50, 2000, 500);
  const allowed = new Set(Array.isArray(params.allowed) ? params.allowed : []);
  const most = clampInt(params.times, 1, 5000, 5000);
  let memory = {};
  try { memory = JSON.parse(params.memory || '{}') || {}; } catch (_) { /* a fresh start */ }
  let sign = typeof params.sign === 'string' ? params.sign : '';
  let acted = 0;
  let same = 0;
  let trouble = null;
  let slow = 0;
  let progress;
  const taken = [];
  const end = (more) => {
    const kept = JSON.stringify(memory);
    // One list, put together without reading it again.
    const rows = taken.length ? { taken: `[${taken.map((t) => t.slice(1, -1)).join(',')}]` } : {};
    if (kept.length > LONGEST_MEMORY) return { acted, memory: '{}', sign, ...rows, error: 'the memory got too big' };
    return { acted, same, memory: kept, sign, progress, ...rows, ...more };
  };
  /** From here on it counts: what was remembered, and what was taken along. Never one without the other. */
  const keep = (seen) => {
    memory = JSON.parse(seen.memory);
    if (seen.take) taken.push(seen.take);
    if (seen.at) progress = seen.at;
  };

  while (page.live() && now() < until) {
    let seen;
    try {
      seen = await page.look(lookExpression(params.code, memory, page.host));
    } catch (err) {
      // It was stopped. What was done until then must still get back.
      if (!page.live()) break;
      if (!passes(err)) throw err;
      await rest(20);
      continue;
    }
    // Yes was for this site, and the next one may be a bank.
    if (seen.moved) return end({ moved: true });
    if (seen.early) { await rest(10); continue; }
    // A page can be busy for a moment. A look that never ends is something else.
    slow = seen.slow ? slow + 1 : 0;
    if (slow >= 3) return end({ error: seen.error });
    if (seen.error) {
      if (seen.changes) return end({ error: seen.error + refusedBy(params.code) });
      if (seen.final) return end({ error: seen.error });
      // Something may not be there yet.
      trouble = seen.error;
      await rest(10);
      continue;
    }
    trouble = null;
    if (seen.done) { keep(seen); return end({ done: true, value: seen.value }); }
    if (seen.away !== undefined) { await page.reveal(seen.away); continue; }
    const { act } = seen;
    if (act && act.open !== undefined) { try { act.open = new URL(act.open, act.from).href; } catch (_) { return end({ error: 'that is not an address' }); } }
    if (!act) {
      keep(seen);
      sign = '';
      await rest(params.slow === true ? 30 : 0);
      continue;
    }
    // Once for each thing it sees, unless it says again.
    if (!seen.again && seen.sign === sign) { same += 1; await rest(4); continue; }
    let check;
    try {
      check = await allowance(page, act, allowed);
    } catch (err) {
      if (!page.live()) break;
      if (!passes(err)) throw err;
      await rest(20);
      continue;
    }
    // Something is in front of it. It may go away.
    if (check.covered) { trouble = 'something is in front of it'; await rest(10); continue; }
    if (check.refused) return end({ error: check.refused });
    if (check.ask) return end({ ask: check.ask });
    if (!page.live()) break;
    // The pointer goes there first, and the page draws once more. Only then is it sure that the thing is really there.
    if (check.at && page.aim && !(act.field && act.text !== undefined)) {
      try {
        if (!(await page.aim(check.at))) { trouble = 'it was gone before the click'; continue; }
      } catch (err) {
        if (!page.live()) break;
        if (!passes(err)) throw err;
        continue;
      }
    }
    // It counts as done from here on: a click that leads to another page may never be answered, and must not come twice.
    keep(seen);
    sign = seen.sign;
    same = 0;
    acted += 1;
    try {
      await perform(page, act, check);
    } catch (err) {
      if (!(err instanceof BridgeError) || err.code === 'password_field' || err.code === 'canceled') throw err;
      // What was done before this still counts, so it isn't thrown away with the problem.
      if (err.code !== 'navigated') return end({ error: err.message });
    }
    if (seen.last !== undefined) return end({ done: true, value: seen.last });
    if (acted >= most) return end({ enough: true });
  }
  return end(trouble ? { trouble } : {});
}

async function perform(page, act, { at, leads }) {
  if (act.field && act.text !== undefined) await page.fill({ spots: [at], box: act.box }, act.text.slice(0, LONGEST_TEXT));
  else {
    if (act.at) await page.click(at);
    if (act.text !== undefined) await page.keys(act.text.slice(0, LONGEST_TEXT));
  }
  if (act.press !== undefined) await page.press(act.press);
  if (act.scroll !== undefined) await page.scroll(act.scroll, act.over);
  if (act.open !== undefined) await page.open(act.open);
  // The old page is still there for a moment, and must not be taken for the new one.
  else if (leads) await page.arrive();
}

/** Nothing is clicked and no key is pressed before the app knows what it is. It answers with the `key` of what may be done. */
async function allowance(page, act, allowed) {
  const wanted = [];
  let at, leads = act.press !== undefined && /^enter$/i.test(act.press);
  if (act.at) wanted.push({ kind: 'click', spots: act.at, box: act.box });
  if (act.text !== undefined && !act.field) wanted.push({ kind: 'keys' });
  if (act.press !== undefined && KEYS_TO_CHECK.has(act.press.toLowerCase())) wanted.push({ kind: 'press' });
  if (act.open !== undefined) {
    const to = new URL(act.open);
    if (to.host !== page.host || !/^https?:$/.test(to.protocol)) return { refused: 'open only goes to another page of the same site' };
    const id = JSON.stringify(['open', to.href]);
    if (!allowed.has(id)) return { ask: { kind: 'open', name: to.href, id } };
  }
  for (const wish of wanted) {
    const { at: spot, ...thing } = await page.under(wish);
    if (thing.covered) return { covered: true };
    if (spot) at = spot;
    if (wish.kind === 'click' && (thing.role === 'link' || thing.submits)) leads = true;
    if (thing.secret) return { refused: 'scripts never touch passwords or card fields' };
    if (thing.frame) return { refused: 'that is in a part of the page from another site' };
    if (act.field && wish.kind === 'click' && !thing.field && !['checkbox', 'radio', 'switch'].includes(thing.role)) return { refused: 'into needs a field' };
    const what = { kind: wish.kind, key: wish.kind === 'press' ? act.press.toLowerCase() : undefined, ...thing };
    const id = JSON.stringify([what.kind, what.key, what.role, what.name, what.context, what.submits, what.form]);
    if (!allowed.has(id)) return { ask: { ...what, id } };
  }
  return { at, leads };
}
