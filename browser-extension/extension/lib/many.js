// Two ways of looking that `watch` uses for long lists: collecting rows page after page, and doing the same few steps for each
// thing. Both run inside the page and may change nothing there (see watch.js). All they know from before is in `m`.

/** What both need. `h` are the helpers of a look. */
export function kit(h) {
  // The number of each usual letter, because asking for it would be a call for each letter (see `helpers` in watch.js).
  const codes = {}, usual = ' !"#$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~\n\t';
  for (let i = 0; i < usual.length; i++) codes[usual[i]] = i + 1;
  const hash = (text) => {
    // Of something very long, the start, the end and how long it is.
    const long = text.length > 40000, all = long ? text.slice(0, 20000) + text.slice(-20000) : text;
    let a = 0x1eadbeef, b = 0x41c6ce57;
    for (let i = 0, n = all.length; i < n; i++) {
      const c = codes[all[i]] || 200 + all.charCodeAt(i);
      a = ((a ^ c) * 1000003) | 0;
      a ^= a >>> 15;
      b = ((b ^ c) * 900001 + 77) | 0;
      b ^= b >>> 13;
    }
    return `${a}.${b}.${text.length}`;
  };
  const isElement = (x) => x !== null && typeof x === 'object' && x.nodeType === 1;
  /** Each of these as one line of words, all in one go. */
  const lines = (list) => {
    if (!list.length) return [];
    let words = '';
    for (let i = 0; i < list.length; i++) { const el = list[i], own = typeof el === 'string' ? el : el.innerText === undefined ? el.textContent : el.innerText; words += (i ? '\u0002' : '') + own; }
    return words.replace(/\s+/g, ' ').replace(/ ?\u0002 ?/g, '\u0002').trim().split('\u0002');
  };
  const line = (el) => lines([el])[0];
  /** Something on the page says that it is still working. Only used to wait a little longer. */
  const busy = (m) => {
    const signs = h.deep('[aria-busy="true"],[role="progressbar"],[class*="spinner" i],[class*="loading" i],[class*="loader" i],[class*="skeleton" i],[class*="shimmer" i]');
    for (let i = 0; i < signs.length; i++) if (signs[i].offsetWidth !== 0 && h.shown(signs[i])) { const r = signs[i].getBoundingClientRect(); if (r.bottom > 0 && r.top < innerHeight) return true; }
    const says = /^\s*(loading|please wait|one moment|laden|l\u00e4dt|wird geladen|cargando|chargement|caricamento|carregando)\b[\s.\u2026]*$/i;
    const nodes = document.querySelectorAll('p, span, div, td, li, button'), short = [];
    let words = '';
    for (let i = 0, k = 0; i < nodes.length; i++) {
      const el = nodes[i];
      if (el.firstElementChild || el.offsetWidth === 0) continue;
      const own = el.textContent;
      if (own.length < 5 || own.length > 40) continue;
      short[k++] = el;
      words += own + '\n';
    }
    // "One moment…" in any language: short words with dots at the end that weren't there at the start.
    const dots = (words.match(/[^\s\d.\u2026][ ]?(\.\.\.|\u2026)\s*$/gm) || []).length;
    if (m.dots === undefined || dots < m.dots) m.dots = dots;
    if (dots > m.dots) return true;
    // One look at all of them, and only then at each.
    if (words.search(/loading|please wait|one moment|laden|l\u00e4dt|cargando|chargement|caricamento|carregando/i) < 0) return false;
    return short.some((el) => says.test(el.textContent) && h.shown(el));
  };
  /** What the page shows now, and since when. A page often comes first and is filled in a moment later. */
  const quiet = (m, ms) => {
    const now = Date.now(), seen = hash(document.body.innerText + location.href);
    if (m.shows !== seen) { m.shows = seen; m.showsAt = now; m.showsFrom = m.showsFrom || now; }
    const calm = document.readyState !== 'loading' && now - m.showsAt >= (busy(m) ? 4000 : ms);
    // A page that never stops changing is read all the same.
    if (!calm && now - m.showsFrom < 6000) return false;
    m.showsFrom = 0; m.shows = null;
    return true;
  };
  /** Can't be pressed, or doesn't look like it. */
  const off = (el) => {
    for (let n = el, up = 0; n && up < 2; n = n.parentElement, up++) {
      if (n.disabled === true || n.getAttribute('aria-disabled') === 'true' || n.hasAttribute('disabled') || n.inert === true) return true;
      if (/(^|[-_\s])(disabled|inactive)([-_\s]|$)/i.test(n.getAttribute('class') || '') || getComputedStyle(n).pointerEvents === 'none') return true;
      if (n.children.length > 1) break;
    }
    return false;
  };
  return { hash, isElement, line, lines, busy, off, quiet };
}

/**
 * Rows, page after page. `how.rows` is a selector or gives back the rows, `how.read` turns one into a value, and `how.next` gives back
 * what leads to more. Without `next` it scrolls. No row comes twice, and none is left out without a note.
 */
export function collecting(how, m, h, { hash, isElement, line, lines, busy, off }) {
  const now = Date.now();
  if (!m.start) { m.start = now; m.pages = 0; m.count = 0; m.n = 0; m.heads = []; m.gaps = 0; m.seen = []; }
  const isHead = (el) => {
    if (!isElement(el)) return false;
    for (let n = el, up = 0; n && up < 3; n = n.parentElement, up++) if (n.localName === 'thead') return true;
    const inner = el.children;
    for (let i = 0; i < inner.length; i++) if (inner[i].localName !== 'th' && inner[i].role !== 'columnheader') return false;
    return inner.length > 0;
  };
  const cell = (c) => { const tag = c.localName, role = c.role; return tag === 'td' || tag === 'th' || role === 'cell' || role === 'gridcell' || role === 'rowheader' || role === 'columnheader'; };
  const cellsOf = (el) => {
    let from = el;
    for (;;) {
      const inner = from.children, cells = [], full = [];
      for (let i = 0, k = 0; i < inner.length; i++) if (cell(inner[i])) cells[k++] = inner[i];
      if (cells.length) return lines(cells);
      for (let i = 0; i < inner.length; i++) full[i] = inner[i];
      const words = lines(full), said = [];
      let one = null;
      for (let i = 0, k = 0; i < words.length; i++) if (words[i]) { said[k++] = words[i]; one = full[i]; }
      if (said.length === 1 && said[0] === line(from)) { from = one; continue; }
      return said.length > 1 && !/^(p|a|span|li|h\d)$/.test(from.localName) ? said : line(from);
    }
  };
  const found = typeof how.rows === 'function' ? how.rows() : h.deep(how.rows || 'tr');
  const list = found === null || found === undefined ? [] : typeof found === 'string' || typeof found[Symbol.iterator] !== 'function' ? [found] : [...found];
  const empty = (list) => { for (let i = 0; i < list.length; i++) if (list[i] !== null && list[i] !== undefined && list[i] !== '') return false; return true; };
  const rows = [];
  let index = 0;
  for (let i = 0; i < list.length; i++) {
    const x = list[i];
    if (isElement(x) && !x.offsetWidth && !x.getClientRects().length) continue;
    let value = how.read ? how.read(x, index++) : isElement(x) ? cellsOf(x) : x;
    if (isElement(value)) value = line(value);
    if (value === null || value === undefined || value === false || value === '' || (typeof value === 'object' && value.length !== undefined && empty(value))) continue;
    rows[rows.length] = { el: isElement(x) ? x : null, value, text: JSON.stringify(value), head: isHead(x) };
  }
  // Without a button for more it scrolls. Also when there turns out to be none, and the list has a bar of its own.
  const scrolls = !how.next || m.noNext === true;
  // A list that uses its rows again puts them where they belong, not in their order in the page.
  if (scrolls && rows.length > 1 && rows[0].el) {
    for (const r of rows) { const b = r.el.getBoundingClientRect(); r.y = b.top; r.x = b.left; r.h = b.height; }
    if (rows.some((r, i) => i && r.y < rows[i - 1].y - r.h / 2) && rows.some((r) => /absolute|fixed/.test(getComputedStyle(r.el).position + getComputedStyle(r.el.parentElement).position))) rows.sort((a, b) => (Math.abs(a.y - b.y) > a.h / 2 ? a.y - b.y : a.x - b.x));
  }
  // A headline that stays where it is while the list moves under it comes once, like the head of a table.
  if (scrolls && m.count) {
    for (let i = rows.length - 1; i >= 0; i--) if (rows[i].el && m.heads.includes(rows[i].text)) rows.splice(i, 1);
  }
  const texts = [];
  for (let i = 0; i < rows.length; i++) texts[i] = rows[i].text;
  const key = hash(texts.join('\n'));
  const mark = hash(location.href + '|' + [...document.querySelectorAll('[aria-current]:not([aria-current="false"]), [aria-selected="true"]')].map((el) => el.textContent.trim()).join('|').slice(0, 300));
  if (key !== m.key || mark !== m.mark) { m.key = key; m.mark = mark; m.at = now; return null; }
  const still = now - m.at;
  // What the page itself says about how much there is.
  const number = (s) => Number(String(s).replace(/\D/g, ''));
  const says = (el) => {
    const out = {};
    // Around the button, and right beside it.
    const near = [];
    for (let n = el, up = 0; n && n !== document.body && up < 4; n = n.parentElement, up++) {
      near.push(n);
      const p = n.previousElementSibling;
      for (const b of [p, p && p.previousElementSibling, n.nextElementSibling]) if (b && b.textContent.length < 60 && !['script', 'style'].includes(b.localName)) near.push(b);
    }
    for (const n of near) {
      const words = n.textContent.replace(/\s+/g, ' ');
      if (words.length > 300) continue;
      const range = words.match(/\d[\d.,]*\s*[-\u2013\u2014]\s*\d[\d.,]*\s*(?:\p{L}{1,5}|\/)\s*(\d[\d.,]*)/u);
      if (range) { out.rows = number(range[1]); break; }
      const page = words.match(/(\d+)\s*(?:of|von|de|sur|di|van|av|af|z|\/|\u4e2d)\s*(\d+)/i);
      if (page && number(page[1]) <= number(page[2])) { out.pages = number(page[2]); out.page = number(page[1]); break; }
      const numbers = [...n.querySelectorAll('a, button, li, span, [role="button"], [role="link"]')].map((e) => e.textContent.trim()).filter((s) => /^\d{1,4}$/.test(s)).map(Number);
      if (numbers.length > 1) { out.pages = Math.max(...numbers); break; }
    }
    return out;
  };
  if (m.resumed) {
    // It was stopped, and goes on now. Only from the page where it was, or the one right after it.
    if (still < 700 || (!rows.length && still < 6000)) return null;
    const same = key === m.prefix || (rows.length > m.n && hash(texts.slice(0, m.n).join('\n')) === m.prefix);
    if (!scrolls && !same && (!m.wait || m.seen.includes(key))) return { fail: 'the page is not where it was stopped. Go to the page it was on, or collect again from the start' };
    // The page says which one it is. Pages in between would be left out without a word.
    if (!scrolls && !same && m.page) { const next = how.next(), to = isElement(next) ? next : next && isElement(next.click) ? next.click : null, there = to && says(to).page; if (there && there > m.page + 1) return { fail: 'the page is not where it was stopped, it went on by more than one page. Collect again from the start' }; }
    m.resumed = false;
    m.start = now;
    // The last click may have been lost.
    if (m.wait && same) m.wait = null;
  }
  const working = busy(m);

  const finish = (note) => {
    const total = m.total && Math.abs(m.total - m.count) > 0 ? `The page says there are ${m.total}, but ${m.count} were found` : null;
    const missed = m.missed ? 'Some rows may be missing, because the list moved on too quickly' : null;
    return { done: { count: m.count, pages: m.pages, note: [note, total, missed].filter(Boolean).join('. ') || undefined } };
  };

  const waiting = m.wait;
  const again = waiting && key === waiting.key;
  if (!rows.length) {
    if (now - (waiting ? waiting.since : m.start) < (working ? 20000 : 6000)) return null;
    return waiting ? finish('The last page came without rows') : { fail: 'no rows were found with that' };
  }
  const switched = again && mark !== waiting.mark;
  if (again && !waiting.scroll) {
    if (now - waiting.since < (working ? 20000 : switched ? 1500 : 8000)) return null;
    if (!switched) return finish('The last click on the button for more changed nothing, so there may be more');
  }
  if (again && waiting.scroll && now - waiting.since < 60) return null;
  // Rows can come in parts. A shorter page, or one with more empty places than before, gets more time.
  const blank = (texts.join('\n').match(/"[\s.\u2026\u2013\u2014-]*"/g) || []).length;
  if (!again && still < (working ? 4000 : m.pages && !m.scrolls && (rows.length < m.n || blank > m.blank) ? 700 : m.pages ? 35 : 120)) return null;

  let scroller = null;
  const last = rows[rows.length - 1].el;
  const boxOf = () => { for (let n = last; n; n = n.parentElement) if (n.scrollHeight > n.clientHeight + 4 && /auto|scroll|overlay/.test(getComputedStyle(n).overflowY) && n !== document.body) return n; return null; };
  if (scrolls) scroller = boxOf() || document.scrollingElement || document.documentElement;
  const page = scroller && (scroller === document.scrollingElement || scroller === document.documentElement);
  const top = scroller ? (page ? 0 : scroller.getBoundingClientRect().top) - scroller.scrollTop : 0;
  const place = (r) => (r.el && scroller ? Math.round(r.el.getBoundingClientRect().top - top) : null);
  const order = (r) => {
    if (!r.el) return null;
    for (const name of ['aria-rowindex', 'aria-posinset', 'data-index', 'data-row-index', 'data-item-index', 'data-rowindex']) { const v = r.el.getAttribute(name); if (v !== null && /^\d+$/.test(v)) return Number(v); }
    return null;
  };

  if (scroller && !page && !m.count) {
    let gone = false;
    for (const r of rows) if (r.el && (!scroller.contains(r.el) || getComputedStyle(r.el).position === 'sticky')) { r.head = true; gone = true; }
    m.outside = gone;
  }

  // Which of them are new.
  let fresh = rows, gap = false;
  if (m.n && !(switched && !waiting.scroll)) {
    const before = rows.length >= m.n && hash(texts.slice(0, m.n).join('\n')) === m.prefix;
    if (before) fresh = rows.slice(m.n);
    else if (scroller) {
      const numbers = rows.map(order);
      if (m.order !== null && m.order !== undefined && numbers.every((v) => v !== null)) {
        fresh = rows.filter((_, i) => numbers[i] > m.order);
        gap = fresh.length > 0 && Math.min(...numbers) > m.order + 1;
      } else {
        const tail = m.tail || [];
        let same = 0;
        // Rows that look the same prove nothing. One that is there only once does.
        const proves = (from) => { for (let i = from; i < tail.length; i++) { let n = 0; for (let j = 0; j < tail.length; j++) if (tail[j][0] === tail[i][0]) n += 1; if (n === 1) return true; } return false; };
        for (let k = Math.min(tail.length, rows.length); k > 0; k--) {
          const from = tail.length - k;
          if (tail[from][0] !== hash(texts[0]) || !tail.slice(from).every((t, i) => t[0] === hash(texts[i]))) continue;
          if (!same && proves(from)) same = k;
          const y = place(rows[0]);
          if (y !== null && Math.abs(y - tail[from][1]) <= 2) { same = k; break; }
        }
        // What is above the last one taken was there before.
        if (!same && tail.length) { const y = tail[tail.length - 1][1]; const above = rows.filter((r) => place(r) !== null && place(r) <= y + 1); if (above.length && above.length < rows.length) same = above.length; }
        fresh = rows.slice(same);
        gap = !same;
      }
    }
  }
  if (gap && m.gaps < 8 && scroller.scrollTop > 0) {
    // It went too far. Back up a little, and then on in smaller steps.
    m.gaps += 1;
    const back = Math.max(20, (m.step || scroller.clientHeight) / 2);
    m.step = back;
    m.wait = { since: now, key, mark, scroll: true };
    return { scroll: -back, over: page ? undefined : scroller, again: true };
  }
  if (gap) m.missed = true;

  // The headline of a table comes once.
  const kept = fresh.filter((r) => { if (!r.head) return true; if (m.heads.includes(r.text)) return false; m.heads.push(r.text); return true; });
  let values = kept.map((r) => r.value);
  let count = m.count + kept.filter((r) => !r.head).length;
  const enough = how.most && m.count + values.length >= how.most;
  if (enough) { values = values.slice(0, how.most - m.count); count = how.most; }
  if (fresh.length || !m.n) m.pages += 1;
  m.count = count;
  const body = m.outside ? rows.filter((r) => !r.head) : rows;
  m.outside = false;
  m.n = body.length;
  m.prefix = body.length === rows.length ? key : hash(body.map((r) => r.text).join('\n'));
  if (!scrolls && m.seen[m.seen.length - 1] !== key) m.seen.push(key);
  m.blank = blank;
  m.wait = null;
  if (scroller) {
    m.tail = body.slice(-200).map((r) => [hash(r.text), place(r)]);
    m.order = order(rows[rows.length - 1]);
  }
  const give = (more) => {
    const out = { take: values };
    for (const k of Object.keys(more)) out[k] = more[k];
    return out;
  };
  const over = (note) => { const out = finish(note); out.at = m.of >= m.pages ? `page ${m.pages} of ${m.of}` : `${m.count} rows`; return give(out); };
  if (enough) { m.total = 0; return over(); }

  if (!scrolls) {
    const next = how.next();
    const button = isElement(next) ? next : next && isElement(next.click) ? next.click : null;
    if (button) { const more = says(button); if (more.rows) m.total = more.rows; if (more.pages) m.of = Math.max(m.of || 0, more.pages);
      // Only a number that counts along with the pages is one of a page.
      if (more.page && m.page && more.page > m.page + 1) m.missed = true;
      if (more.page && (more.page === m.pages || (m.page && more.page > m.page))) m.page = more.page;
    }
    const at = m.of >= m.pages ? `page ${m.pages} of ${m.of}` : `${m.count} so far`;
    if (!next || (button && off(button))) {
      // It may only be late.
      if (still < (working ? 4000 : m.pages > 1 ? 250 : 500)) return give({ at });
      const box = m.pages === 1 && last && boxOf();
      if (box && box.scrollHeight - box.clientHeight - box.scrollTop > 2) { m.noNext = true; m.n = 0; m.count = 0; m.pages = 0; m.heads = []; return null; }
      return over();
    }
    m.wait = { since: now, key, mark };
    const act = { at, again: true };
    if (button) act.click = button; else for (const k of Object.keys(next)) act[k] = next[k];
    return give(act);
  }

  const at = `${m.count} so far`;
  const room = scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop;
  if (room > 2) {
    // A list that doesn't move.
    m.stuck = m.top === scroller.scrollTop ? (m.stuck || 0) + 1 : 0;
    m.top = scroller.scrollTop;
    if (m.stuck > 8) return over('The list could not be moved any further, so there may be more');
    m.bottom = 0;
    m.scrolls = (m.scrolls || 0) + 1;
    // Everything that is loaded is there, so it can go straight to the end. A list that keeps only what is in view goes step by step.
    const y = place(rows[rows.length - 1]), whole = y === null || scroller.scrollHeight - y - last.getBoundingClientRect().height < Math.max(scroller.clientHeight, 400);
    m.wait = { since: now, key, mark, scroll: true };
    return give({ at, again: true, over: page ? undefined : scroller, scroll: whole ? room : Math.min(room, m.step || scroller.clientHeight * 0.75) });
  }
  if (!m.bottom || fresh.length) m.bottom = now;
  if (now - m.bottom < (working ? 15000 : m.scrolls ? 1500 : 400)) return give({ at });
  const pager = h.deep('[rel="next"], [aria-label*="next" i], .pagination a, .pagination button').concat(h.deep('a, button, [role="button"]').filter((el) => /^(next|next page|load more|show more|weiter|n\u00e4chste|suivant|siguiente|successivo|\u203a|\u00bb|\u2192|>)$/i.test(el.textContent.trim())))
    .find((el) => h.shown(el) && !off(el));
  return over(pager ? 'There may be more pages, only this one was read' : undefined);
}

/** The same steps for each thing of a list. A step gives back what a look gives back, or true to go on, or 'skip' to leave this one out. */
export function stepping(how, m, h, { hash, isElement, line, busy, quiet }) {
  const now = Date.now();
  if (m.i === undefined) { busy(m); m.i = 0; m.k = 0; m.since = now; m.left = []; }
  if (m.resumed) { m.resumed = false; m.since = now; m.stayed = null; }
  const take = [];
  const give = (more) => { const out = { take, at: `${how.from + Math.min(m.i + 1, how.items.length)} of ${how.of}` }; for (const k of Object.keys(more)) out[k] = more[k]; return out; };
  const on = () => { m.k += 1; m.since = now; m.stayed = null; };
  const following = (left) => { if (left) m.left.push(how.from + m.i); m.i += 1; m.k = 0; m.since = now; m.stayed = null; };
  for (let turns = 0; turns < 500; turns++) {
    if (m.i >= how.items.length) {
      // The last click may still be at work: saving, or closing its window.
      if (m.did && !quiet(m, 350)) return take.length ? give({}) : null;
      return give({ done: { count: how.items.length - m.left.length, left: m.left } });
    }
    // "Saving…" for the one before. What is typed now would be wiped with it.
    if (m.k === 0 && m.i > 0 && m.did && now - m.since < 4000 && busy(m)) return take.length ? give({}) : null;
    if (m.k === 0) m.typed = [];
    const item = how.items[m.i];
    const made = how.steps(item, how.from + m.i);
    const steps = Array.isArray(made) ? made : [made];
    if (m.k >= steps.length) { following(); continue; }
    // On a page that just opened, only once it is all there.
    if (m.opened) { if (!quiet(m, 150)) return take.length ? give({}) : null; m.opened = false; m.calm = true; }
    let step = steps[m.k];
    if (typeof step === 'function') step = step();
    if (step === true) { on(); continue; }
    if (step === 'skip') { following(true); continue; }
    if (step === null || step === undefined || step === false || step === '') {
      if (now - m.since < (busy(m) ? 30000 : 10000)) return take.length ? give({}) : null;
      return { fail: `step ${m.k + 1} waited 10 seconds for something at number ${how.from + m.i + 1} of ${how.of} (${JSON.stringify(item).slice(0, 80)}). The ones before it are done` };
    }
    if (!isElement(step) && typeof step === 'object' && 'take' in step) {
      if (!m.calm && !take.length && !quiet(m, 60)) return null;
      m.calm = false;
      take.push(isElement(step.take) ? line(step.take) : step.take); on(); continue; }
    const act = { again: true };
    if (isElement(step)) act.click = step; else if (typeof step === 'object') for (const k of Object.keys(step)) act[k] = step[k];
    else return { fail: 'a step must give back a thing on the page, an object such as {click: thing}, true, "skip" or null' };
    // A window that is still fading in often doesn't take the click yet. A switch that is drawn over is see-through for good, so only what is around it counts.
    const target = act.click || act.into;
    if (isElement(target)) {
      let fade = 1;
      for (let n = target.parentElement; n; n = n.parentElement) fade = Math.min(fade, Number(getComputedStyle(n).opacity));
      if (fade < 1 && m.fade !== fade && now - m.since < 2000) { m.fade = fade; return take.length ? give({}) : null; }
      if (fade === 0 && now - m.since < 2000) return take.length ? give({}) : null;
      m.fade = null;
    }
    // The form emptied itself after the last one, and took what was typed for this one along. So this one starts again.
    const fields = 'input:not([type="password"]), textarea, select';
    if (!act.into && m.typed.length) {
      const all = document.querySelectorAll(fields);
      let gone = false;
      for (const [n, value] of m.typed) if (value && all[n] && all[n].value === '') gone = true;
      if (gone && (m.wiped || 0) < 3) { m.wiped = (m.wiped || 0) + 1; m.k = 0; m.since = now; continue; }
      if (!isElement(target) || !target.matches('input[type="radio"], input[type="checkbox"], label, option')) { m.typed = []; m.wiped = 0; }
    }
    if (act.into && isElement(act.into) && act.into.matches(fields)) {
      const all = document.querySelectorAll(fields), value = String(act.type === undefined ? '' : act.type);
      for (let n = 0; n < all.length; n++) if (all[n] === act.into) {
        // What was typed for the one before is still there: it may be about to go. A form that keeps it is only waited for once.
        if (!m.typed.length && !m.keeps && m.was && m.was[0] === n && m.was[1] && m.was[1] === all[n].value) {
          if (now - m.since < 1000) return take.length ? give({}) : null;
          m.keeps = true;
        }
        if (!m.typed.length) m.was = [n, value];
        m.typed.push([n, value]);
      }
    }
    // Nothing to click there yet.
    if (('click' in act && !act.click) || ('into' in act && !act.into)) return take.length ? give({}) : null;
    if (act.open || (isElement(act.click) && act.click.closest('a[href]'))) m.opened = true;
    if (act.stay) {
      const seen = hash(document.body.innerText + location.href);
      if (m.stayed === seen) {
        if (now - m.since < 10000) return null;
        return { fail: `step ${m.k + 1} did nothing at number ${how.from + m.i + 1} of ${how.of}. The ones before it are done` };
      }
      m.stayed = seen;
      m.since = now;
    } else on();
    m.did = true;
    return give(act);
  }
  return give({});
}
