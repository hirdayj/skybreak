// What a page is only asked for now and then, so it is loaded when the first of these is asked for: showing the owner how, putting
// in a file, and which places a picture must not show. It uses what content.js already has.
(() => {
  'use strict';
  const agent = globalThis.__skybreakPageAgent;
  if (!agent || agent.more) return;
  agent.more = true;
  const { PageError, resolve, attr, clean, shadowOf, composedParent, composedContains, isSecretField, labelledHiddenControl, isDisabled, ensureInView, watched } = agent.tools;

  // ---------------------------------------------------------------- show me how

  let shown = null;
  /** The app asks every few seconds whether it still shows. When nobody asks any more, it goes away by itself. */
  const NOBODY_ASKS_MS = 20000;
  let asked = 0;
  function stillWanted() {
    clearTimeout(asked);
    asked = setTimeout(guideOff, NOBODY_ASKS_MS);
  }

  function guideOff() {
    clearTimeout(asked);
    if (shown) shown.end();
    shown = null;
    return {};
  }

  /** An outline, a number, a few words and an arrow on the real thing. They take no clicks and follow it wherever it goes. */
  function guide(msg) {
    guideOff();
    const el = resolve(msg);
    if (isSecretField(el)) throw new PageError('password_field', 'Skybreak never uses password or card fields.');
    const control = labelledHiddenControl(el) || el;
    const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) throw new PageError('not_visible', 'That can not be seen.');
    if (r.top < 40 || r.bottom > innerHeight - 40 || r.left < 0 || r.right > innerWidth) el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: calm ? 'instant' : 'smooth' });

    const host = document.createElement('div');
    host.setAttribute('aria-hidden', 'true');
    // On top of everything, also of a window the page opened.
    host.popover = 'manual';
    host.style.cssText = 'all:initial;position:fixed;inset:0;width:100vw;height:100vh;margin:0;padding:0;border:0;background:none;overflow:hidden;pointer-events:none;z-index:2147483647';
    const root = host.attachShadow({ mode: 'closed' });
    root.innerHTML = `<style>
      * { box-sizing: border-box; pointer-events: none; }
      .box { position: fixed; border: 3px solid #2383e2; border-radius: 10px; box-shadow: 0 0 0 4px rgba(35, 131, 226, .25); }
      .box.move { animation: breathe 1.6s ease-in-out infinite; }
      @keyframes breathe { 50% { box-shadow: 0 0 0 10px rgba(35, 131, 226, .12); } }
      .note { position: fixed; display: flex; gap: 8px; align-items: center; max-width: min(320px, 90vw); padding: 8px 12px 8px 8px; border-radius: 12px;
        background: #fff; color: #37352f; border: 1px solid #e9e9e7; box-shadow: 0 6px 24px rgba(0, 0, 0, .18); font: 500 14px/1.35 -apple-system, system-ui, sans-serif; }
      .number { flex: none; min-width: 24px; height: 24px; padding: 0 6px; border-radius: 12px; background: #2383e2; color: #fff; text-align: center; font-weight: 600; line-height: 24px; }
      svg { position: fixed; inset: 0; width: 100%; height: 100%; }
      path { fill: none; stroke: #2383e2; stroke-width: 3; stroke-linecap: round; stroke-linejoin: round; }
      @media (prefers-color-scheme: dark) { .note { background: #202020; color: #e2e2e2; border-color: #2f2f2f; } }
    </style><svg><path/></svg><div class="box"></div><div class="note"><span class="number"></span><span class="words"></span></div>`;
    const [box, note, path] = ['.box', '.note', 'path'].map((s) => root.querySelector(s));
    if (!calm) box.classList.add('move');
    root.querySelector('.number').textContent = String(Math.max(1, Math.min(99, Number(msg.number) || 1)));
    root.querySelector('.words').textContent = clean(msg.text || 'Click here', 140);
    document.documentElement.append(host);
    try { host.showPopover(); } catch (_) { /* the z-index has to do */ }

    let last = '', frame = 0, over = false, typing = 0;
    const place = () => {
      if (over) return;
      frame = requestAnimationFrame(place);
      const r = el.getBoundingClientRect();
      const now = [r.left, r.top, r.width, r.height, innerWidth, innerHeight].map(Math.round).join();
      if (now === last) return;
      last = now;
      Object.assign(box.style, { left: `${r.left - 6}px`, top: `${r.top - 6}px`, width: `${r.width + 12}px`, height: `${r.height + 12}px` });
      const { width, height } = note.getBoundingClientRect();
      const middle = Math.min(Math.max(r.left + r.width / 2, 24), innerWidth - 24);
      // Below it when there is room, or else above. Out of view, the arrow points the way.
      const under = r.bottom + 44 + height < innerHeight;
      const top = Math.min(Math.max(under ? r.bottom + 40 : r.top - 40 - height, 8), innerHeight - height - 8);
      const left = Math.min(Math.max(middle - width / 2, 8), innerWidth - width - 8);
      Object.assign(note.style, { left: `${left}px`, top: `${top}px` });
      const from = [left + width / 2, under ? top : top + height], to = [middle, Math.min(Math.max(under ? r.bottom + 10 : r.top - 10, 8), innerHeight - 8)];
      const way = to[1] < from[1] ? 7 : -7;
      path.setAttribute('d', `M${from} L${to} M${to[0] - 7},${to[1] + way} L${to} L${to[0] + 7},${to[1] + way}`);
      host.dataset.at = now;
    };
    place();

    const field = !['checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'file', 'color'].includes(control.type)
      && (['input', 'textarea', 'select'].includes(control.localName) || control.isContentEditable);
    // Only the owner's own hand counts, never a click by a script.
    const mine = (ev) => ev.isTrusted && ev.composedPath().some((n) => n === el || n === control);
    const finish = () => {
      if (over) return;
      guideOff();
      // Told at once, because the page may be gone a moment later.
      chrome.runtime.sendMessage({ type: 'guided' }).catch(() => {});
    };
    const clicked = (ev) => { if (mine(ev)) finish(); };
    const typed = (ev) => {
      if (!mine(ev)) return;
      clearTimeout(typing);
      // Written, and then a pause.
      if (ev.type === 'change' || ev.type === 'keydown' && ev.key === 'Enter') finish();
      else if (ev.type === 'input') typing = setTimeout(finish, 1500);
    };
    const kinds = field ? ['input', 'change', 'keydown'] : ['click'];
    const heard = field ? typed : clicked;
    for (const kind of kinds) window.addEventListener(kind, heard, true);
    shown = {
      el,
      end: () => {
        over = true;
        cancelAnimationFrame(frame);
        clearTimeout(typing);
        for (const kind of kinds) window.removeEventListener(kind, heard, true);
        host.remove();
      }
    };
    stillWanted();
    return { shown: true };
  }

  /** Whether the thing that is being shown is still there. A page that draws itself anew has another one in its place. */
  const guideOn = () => {
    if (shown) stillWanted();
    return { on: Boolean(shown && shown.el.isConnected && shown.el.getClientRects().length) };
  };

  // ---------------------------------------------------------------- files

  const picks = (el) => el.localName === 'input' && el.type === 'file';
  function filesIn(root, depth = 0, out = []) {
    for (const el of root.querySelectorAll('*')) {
      if (picks(el) && !isDisabled(el)) out.push(el);
      const inner = depth < 8 ? shadowOf(el) : null;
      if (inner) filesIn(inner, depth + 1, out);
    }
    return out;
  }

  /** The hidden field behind an "Upload" button: its own, the one next to it, or the only one there is. */
  function fileFieldFor(el) {
    if (picks(el)) return el;
    if (el.localName === 'label' && el.control && picks(el.control)) return el.control;
    for (let n = el, up = 0; n && up < 7; n = composedParent(n), up++) {
      if (n.nodeType !== 1 || n === document.body || n === document.documentElement) continue;
      const near = filesIn(n);
      if (near.length === 1) return near[0];
      if (near.length > 1) return null;
    }
    const all = filesIn(el.ownerDocument);
    return all.length === 1 ? all[0] : null;
  }

  function putFile(msg) {
    const el = resolve(msg);
    const bytes = Uint8Array.from(atob(msg.data), (c) => c.charCodeAt(0));
    const things = new DataTransfer();
    things.items.add(new File([bytes], String(msg.fileName), { type: String(msg.fileType || '') }));
    const field = fileFieldFor(el);
    if (field) {
      if (isDisabled(field)) throw new PageError('disabled', 'That control is turned off (disabled).');
      return watched(() => {
        field.files = things.files;
        field.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        field.dispatchEvent(new Event('change', { bubbles: true }));
        return { mutated: true };
      });
    }
    // No such field, but maybe a place to drop one.
    ensureInView(el);
    const r = el.getBoundingClientRect(), win = el.ownerDocument.defaultView;
    const send = (type) => el.dispatchEvent(new win.DragEvent(type, { bubbles: true, cancelable: true, composed: true, dataTransfer: things, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 }));
    return watched(() => {
      send('dragenter');
      const takes = !send('dragover');
      const took = !send('drop');
      if (!takes && !took) { send('dragleave'); throw new PageError('unsupported', 'Nothing here takes a file.'); }
      return { mutated: true };
    });
  }

  // ---------------------------------------------------------------- pictures

  /** What a picture of this tab must not show: password and card fields, and the frames of other sites, which can hold some too. */
  function hidden() {
    const rects = [], frames = [];
    const look = (root, x, y, depth) => {
      for (const el of root.querySelectorAll('*')) {
        const box = () => { const r = el.getBoundingClientRect(); return [x + r.left, y + r.top, r.width, r.height]; };
        if (isSecretField(el)) { const b = box(); if (b[2] > 0 && b[3] > 0) rects.push(b); }
        if (depth > 12) continue;
        const inner = shadowOf(el);
        if (inner) look(inner, x, y, depth + 1);
        if (el.localName !== 'iframe' && el.localName !== 'frame') continue;
        let doc = null;
        try { doc = el.contentDocument; } catch (_) { /* another site */ }
        const b = box();
        if (!doc) { if (b[2] > 0 && b[3] > 0) frames.push({ rect: b, src: el.src || '', words: `${attr(el, 'title')} ${attr(el, 'name')} ${attr(el, 'id')} ${attr(el, 'allow')}`.slice(0, 1000) }); continue; }
        look(doc, b[0] + el.clientLeft, b[1] + el.clientTop, depth + 1);
      }
    };
    look(document, 0, 0, 0);
    const v = window.visualViewport;
    const zoomed = v && Math.abs(v.scale - 1) > 0.01;
    return { docId: agent.docId, rects, frames, view: zoomed ? { left: v.offsetLeft, top: v.offsetTop, width: v.width, height: v.height } : { left: 0, top: 0, width: innerWidth, height: innerHeight } };
  }

  Object.assign(agent.commands, { guide, guideOff, guideOn, putFile, hidden });
})();
