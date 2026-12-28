// The browser half of what is only asked for now and then: a picture of one tab, showing the owner how, files, drags, videos,
// and the small things a menu does.
import { BridgeError, clampInt, clampNumber } from './protocol.js';
import { combination } from './debug.js';
import { isPaymentFrame, isPersonCheck, pagePolicy } from './sites.js';
import { typedIn } from './tabset.js';

const pause = (ms) => new Promise((r) => setTimeout(r, ms));
const within = (work, ms) => Promise.race([work.catch(() => null), pause(ms).then(() => null)]);

/** The steps of Chrome's own zoom menu. */
const ZOOMS = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5];

/** The next step from here, or the number that was said. */
export function nextZoom(now, to) {
  if (to === 'in') return ZOOMS.find((z) => z > now + 0.005) || 5;
  if (to === 'out') return [...ZOOMS].reverse().find((z) => z < now - 0.005) || 0.25;
  if (to === 'reset') return 0;
  const said = Number(to) / 100;
  if (!(said >= 0.25 && said <= 5)) throw new BridgeError('bad_request', 'That is not a size I can set.');
  return said;
}

/** Where a place in the page is in its picture, a little bigger than it is. */
export function onPicture([x, y, w, h], view, width) {
  const scale = width / view.width;
  const l = Math.floor((x - view.left) * scale) - 3, t = Math.floor((y - view.top) * scale) - 3;
  return [l, t, Math.ceil(w * scale) + 6, Math.ceil(h * scale) + 6];
}

/** Runs in every frame: whether something can be typed there. Such a frame of another site is not shown in a picture. */
function takesText() {
  const look = (root, depth) => [...root.querySelectorAll('*')].some((el) => {
    if (el.localName === 'textarea' || el.isContentEditable) return true;
    if (el.localName === 'input') return !['hidden', 'submit', 'button', 'checkbox', 'radio', 'image', 'reset', 'range', 'color', 'file'].includes(el.type);
    let inner = el.shadowRoot;
    if (!inner && el.localName.includes('-')) { try { inner = chrome.dom.openOrClosedShadowRoot(el); } catch (_) { /* none */ } }
    return depth < 6 && inner ? look(inner, depth + 1) : false;
  });
  let foreign = false;
  try { foreign = !window.top.document; } catch (_) { foreign = true; }
  return { url: location.href, foreign, typed: look(document, 0) };
}

/** Runs in every frame. Without `step` it only says what plays there, and then the best one of all frames gets the step. */
async function media(step, seconds) {
  const all = [];
  const look = (root, depth) => {
    for (const el of root.querySelectorAll('*')) {
      if (el.localName === 'video' || el.localName === 'audio') all.push(el);
      const inner = depth < 8 ? el.shadowRoot || (el.localName.includes('-') ? (() => { try { return chrome.dom.openOrClosedShadowRoot(el); } catch (_) { return null; } })() : null) : null;
      if (inner) look(inner, depth + 1);
    }
  };
  look(document, 0);
  const worth = (m) => {
    const r = m.getBoundingClientRect();
    const seen = r.width > 0 && r.bottom > 0 && r.top < innerHeight;
    // A silent loop is decoration.
    const loop = m.muted && m.loop && !m.controls;
    return (loop ? 0 : 1e8) + (!m.paused ? 1e9 : 0) + (m.currentTime > 0 ? 1e7 : 0) + (seen ? r.width * r.height : 0) + (m.currentSrc || m.srcObject || m.src ? 1 : 0);
  };
  const best = all.sort((a, b) => worth(b) - worth(a))[0];
  if (!best) return null;
  if (!step) return { worth: worth(best) };
  const before = { paused: best.paused, at: best.currentTime };
  if (step === 'pause') best.pause();
  if (step === 'play') {
    try { await Promise.race([best.play(), new Promise((r) => setTimeout(r, 800))]); } catch (err) { return { blocked: err && err.name === 'NotAllowedError', playing: false }; }
  }
  if (step === 'skip') {
    const end = Number.isFinite(best.duration) ? best.duration : Infinity;
    best.currentTime = Math.max(0, Math.min(best.currentTime + seconds, end));
  }
  return { playing: !best.paused, at: Math.round(best.currentTime), mutated: before.paused !== best.paused || Math.abs(before.at - best.currentTime) > 0.5 };
}

/**
 * Runs with the page's own scripts, after the owner said yes to losing what is typed. What the page then does to have Chrome ask
 * "Leave site?" does nothing for three seconds. A listener of ours can't do that: the page's own are asked first.
 */
function leaveQuietly() {
  // Asked for twice, it must not take the quiet for the page's own and keep it.
  const mark = Symbol.for('skybreak.leaving');
  if (window[mark]) return;
  const kind = BeforeUnloadEvent.prototype, handler = window.onbeforeunload;
  const own = Object.getOwnPropertyDescriptor(kind, 'returnValue');
  Object.defineProperty(window, mark, { value: true, configurable: true });
  window.onbeforeunload = null;
  Object.defineProperty(kind, 'preventDefault', { configurable: true, writable: true, value() {} });
  Object.defineProperty(kind, 'returnValue', { configurable: true, enumerable: own.enumerable, get: own.get, set() {} });
  setTimeout(() => {
    delete kind.preventDefault;
    Object.defineProperty(kind, 'returnValue', own);
    if (window.onbeforeunload === null) window.onbeforeunload = handler;
    delete window[mark];
  }, 3000);
}

export class More {
  #files = new Map();
  /** What is being shown to the owner, by tab. */
  #guides = new Map();

  /** `deps`: `target(params)`, `check(tab)`, `own(tab)` (throws for a private one), `page(tabId, payload, ms, frameId)`, `route(tab, params)`, `debug`, `hosts()`. */
  constructor(deps) {
    this.deps = deps;
    chrome.tabs.onRemoved.addListener((tabId) => this.#guides.delete(tabId));
  }

  /** For the commands in more.js. It is loaded where it is needed, once. */
  async ask(tabId, payload, ms = 3000, frameId = 0) {
    const target = { tabId, frameIds: [frameId] };
    const [now] = await chrome.scripting.executeScript({ target, injectImmediately: true, func: () => { const a = globalThis.__skybreakPageAgent; return a ? (a.more ? 'all' : 'some') : 'none'; } })
      .catch(() => { throw new BridgeError('navigated', 'The page changed.'); });
    const files = { all: [], some: ['more.js'], none: ['typed.js', 'content.js', 'more.js'] }[now && now.result] || [];
    if (files.length) await chrome.scripting.executeScript({ target, files, injectImmediately: true });
    return this.deps.page(tabId, payload, ms, frameId);
  }

  // ---------------------------------------------------------------- a picture of one tab

  /** Where the tab shows what no picture may show. Another site's frame counts when it takes text, belongs to a payment, or didn't say. */
  async #secrets(tab) {
    const seen = await this.ask(tab.id, { cmd: 'hidden' }, 3000);
    const rects = seen.rects.slice();
    if (seen.frames.length) {
      const answers = await within(chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, func: takesText, injectImmediately: true }), 500);
      const typing = answers && answers.filter((a) => a && a.result && a.result.foreign && a.result.typed).map((a) => a.result.url);
      const fits = (frame) => (url) => Boolean(frame.src) && url.startsWith(frame.src);
      // One that went on to another address can't be told from the others any more, so then none of them is shown.
      const lost = !typing || typing.some((url) => !seen.frames.some((frame) => fits(frame)(url)));
      for (const frame of seen.frames) if (lost || typing.some(fits(frame)) || isPaymentFrame(frame.src, frame.words, this.deps.hosts())) rects.push(frame.rect);
    }
    return { docId: seen.docId, view: seen.view, rects };
  }

  async picture(params) {
    const { tab } = await this.deps.target(params);
    this.deps.check(tab);
    // Chrome's bar moves the page down when it appears, so it is there before anything is measured.
    await this.deps.debug.which(tab.id);
    const before = await this.#secrets(tab);
    const { image } = await this.deps.debug.picture(tab.id, 80);
    // The page may have moved, or be another one by now.
    const [after, now] = await Promise.all([this.#secrets(tab), chrome.tabs.get(tab.id)]);
    this.deps.check(now);
    if (after.docId !== before.docId) throw new BridgeError('navigated', 'The page changed.');
    const bitmap = await createImageBitmap(await (await fetch(`data:image/jpeg;base64,${image}`)).blob());
    const most = clampInt(params.maxWidth, 400, 4000, 1568);
    const width = Math.min(bitmap.width, most), height = Math.round(bitmap.height * width / bitmap.width);
    const canvas = new OffscreenCanvas(width, height), paint = canvas.getContext('2d');
    paint.drawImage(bitmap, 0, 0, width, height);
    bitmap.close();
    paint.fillStyle = '#000';
    for (const [look, rects] of [[before.view, before.rects], [after.view, after.rects]]) for (const r of rects) paint.fillRect(...onPicture(r, look, width));
    const blob = await canvas.convertToBlob({ type: 'image/jpeg', quality: clampInt(params.quality, 20, 95, 75) / 100 });
    const bytes = new Uint8Array(await blob.arrayBuffer());
    let text = '';
    for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode(...bytes.subarray(i, i + 32768));
    return { tabId: tab.id, docId: after.docId, image: btoa(text), width, height, viewWidth: after.view.width, viewHeight: after.view.height, hidden: after.rects.length };
  }

  // ---------------------------------------------------------------- show me how

  /** Shows it, and waits `waitMs` for the owner's click. With `again` it only goes on waiting. `off` takes it away. */
  async guide(params) {
    const { tab } = await this.deps.target(params);
    if (params.off === true) { await this.#endGuide(tab.id); return { state: 'off' }; }
    this.deps.check(tab);
    if (params.again !== true) {
      const { frameId, payload } = this.deps.route(tab, params);
      await this.ask(tab.id, { ...payload, cmd: 'guide', number: clampInt(params.number, 1, 99, 1), text: String(params.text || '').slice(0, 200) }, 3000, frameId);
      this.#guides.set(tab.id, { state: 'waiting', frameId });
    }
    const guide = this.#guides.get(tab.id);
    if (!guide) throw new BridgeError('stale_element', 'Nothing is being shown there.');
    const started = Date.now(), waitMs = clampInt(params.waitMs, 0, 5000, 500);
    const done = async () => {
      this.#guides.delete(tab.id);
      const now = await chrome.tabs.get(tab.id).catch(() => null);
      return { state: 'clicked', leaving: Boolean(now && (now.pendingUrl || now.status === 'loading' || now.url !== tab.url)) };
    };
    while (guide.state === 'waiting' && this.#guides.get(tab.id) === guide && Date.now() - started < waitMs) await pause(40);
    if (guide.state === 'clicked') return done();
    if (this.#guides.get(tab.id) !== guide) return { state: 'off' };
    const there = await this.deps.page(tab.id, { cmd: 'guideOn' }, 1000, guide.frameId).catch(() => null);
    if (guide.state === 'clicked') return done();
    if (!there || !there.on) { await this.#endGuide(tab.id); throw new BridgeError('stale_element', 'It is no longer there.'); }
    return { state: 'waiting' };
  }

  guided(tabId) { const guide = this.#guides.get(tabId); if (guide) guide.state = 'clicked'; }

  async #endGuide(tabId) {
    const guide = this.#guides.get(tabId);
    this.#guides.delete(tabId);
    if (guide) await this.deps.page(tabId, { cmd: 'guideOff' }, 1000, guide.frameId).catch(() => {});
  }
  async endGuides() { await Promise.all([...this.#guides.keys()].map((id) => this.#endGuide(id))); }

  // ---------------------------------------------------------------- files

  /** A file comes in pieces, because Chrome takes no message over 1 MB. */
  filePart(params) {
    const id = String(params.file || ''), of = clampInt(params.of, 1, 80, 0), part = clampInt(params.part, 0, 79, -1);
    if (!/^[\w-]{8,64}$/.test(id) || !of || part < 0 || part >= of || typeof params.data !== 'string' || params.data.length > 900000) throw new BridgeError('bad_request', 'That is not a piece of a file.');
    let file = this.#files.get(id);
    if (!file) {
      // One at a time, and never for long.
      for (const old of this.#files.values()) clearTimeout(old.timer);
      this.#files.clear();
      file = { parts: new Array(of).fill(null), timer: setTimeout(() => this.#files.delete(id), 60000) };
      this.#files.set(id, file);
    }
    if (file.parts.length !== of) throw new BridgeError('bad_request', 'That is not a piece of this file.');
    file.parts[part] = params.data;
    return { have: file.parts.filter((p) => p !== null).length };
  }

  async upload(params) {
    const { tab } = await this.deps.target(params);
    this.deps.check(tab);
    const file = this.#files.get(params.file);
    if (!file || file.parts.some((p) => p === null)) throw new BridgeError('bad_request', 'The file is not all here.');
    this.#files.delete(params.file);
    clearTimeout(file.timer);
    const { frameId, payload } = this.deps.route(tab, params);
    return this.ask(tab.id, { ...payload, cmd: 'putFile', data: file.parts.join(''), fileName: String(params.fileName || 'file').slice(0, 250), fileType: String(params.fileType || '').slice(0, 100) }, 8000, frameId);
  }

  // ---------------------------------------------------------------- real clicks and drags

  /** Where a real hand would click it, on the whole page, also when it is inside another site's frame. */
  async spot(tab, { frameId, payload, hostId, hostDoc }) {
    if (frameId === 0) return (await this.deps.page(tab.id, { ...payload, cmd: 'pointOf' }, 2000)).point;
    const no = (why) => new BridgeError('unsupported', why);
    const frame = await chrome.scripting.executeScript({ target: { tabId: tab.id, frameIds: [frameId] }, func: takesText, injectImmediately: true }).catch(() => null);
    const inside = frame && frame[0] && frame[0].result;
    if (!inside || !hostId) throw no('No real clicks in this frame.');
    const at = await this.deps.page(tab.id, { cmd: 'frameSpot', id: hostId, docId: hostDoc }, 2000);
    if (isPaymentFrame(inside.url, at.words, this.deps.hosts())) throw no('No real clicks where money changes hands.');
    if (isPersonCheck(inside.url, at.words)) throw no('That check is for the owner.');
    if ((await this.deps.page(tab.id, { cmd: 'secrets', any: true }, 1500, frameId)).any) throw no('No real clicks next to a password or card field.');
    const { point } = await this.deps.page(tab.id, { ...payload, cmd: 'pointOf' }, 2000, frameId);
    const { left, top, open } = await this.deps.page(tab.id, { cmd: 'frameSpot', id: hostId, docId: hostDoc, at: point }, 2000);
    if (!open) throw new BridgeError('not_visible', 'Something is in front of it.');
    return [left + point[0], top + point[1]];
  }

  async drag(params) {
    const { tab } = await this.deps.target(params);
    this.deps.check(tab);
    const one = this.deps.route(tab, params), other = this.deps.route(tab, { id: params.to, docId: params.docId, name: params.toName, context: params.toContext });
    await this.deps.debug.which(tab.id);
    // Both have to be in view at once. The first look may move the page, so the first place is asked for again.
    await this.spot(tab, one);
    const to = await this.spot(tab, other), from = await this.spot(tab, one), still = await this.spot(tab, other);
    if (to[0] !== still[0] || to[1] !== still[1]) throw new BridgeError('not_visible', 'They are too far apart to be seen at once.');
    await this.deps.debug.drag(tab.id, from, to);
    return { mutated: true };
  }

  // ---------------------------------------------------------------- the small ones

  /** Stops before typed text is lost. With the owner's yes, the page doesn't ask again. */
  async mayLeave(tab, params) {
    if (pagePolicy(tab.url || '', this.deps.hosts()) !== 'ok') return;
    if (params.leave === true) { await within(chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, world: 'MAIN', func: leaveQuietly, injectImmediately: true }), 300); return; }
    const typed = await within(typedIn(tab.id), 300);
    if (typed && typed.some((r) => r && r.result)) throw new BridgeError('would_lose', 'Something typed on this page would be lost.');
  }

  async reloadTab(params) {
    const { tab } = await this.deps.target(params);
    this.deps.own(tab);
    await this.mayLeave(tab, params);
    await chrome.tabs.reload(tab.id);
    return { tabId: tab.id, mutated: true, leaving: true };
  }

  async zoom(params) {
    const { tab } = await this.deps.target(params);
    this.deps.own(tab);
    const now = await chrome.tabs.getZoom(tab.id), next = nextZoom(now, params.to);
    await chrome.tabs.setZoom(tab.id, next);
    const then = await chrome.tabs.getZoom(tab.id);
    return { tabId: tab.id, mutated: Math.abs(then - now) > 0.005, zoom: Math.round(then * 100) };
  }

  async moveTab(params) {
    const { tab } = await this.deps.target(params);
    this.deps.own(tab);
    // Pinned tabs stay together at the start.
    const row = (await chrome.tabs.query({ windowId: tab.windowId })).filter((t) => t.pinned === tab.pinned).sort((a, b) => a.index - b.index);
    const first = row[0].index, last = row[row.length - 1].index;
    const index = { left: tab.index - 1, right: tab.index + 1, first, last }[params.to];
    if (index === undefined) throw new BridgeError('bad_request', 'That is not a place for a tab.');
    if (index < first || index > last || index === tab.index) return { tabId: tab.id, mutated: false };
    await chrome.tabs.move(tab.id, { index });
    return { tabId: tab.id, mutated: true };
  }

  async media(params) {
    const step = params.step, seconds = clampNumber(params.seconds, -36000, 36000, 10);
    if (!['play', 'pause', 'skip'].includes(step)) throw new BridgeError('bad_request', 'That is not something I do with a video.');
    const { tab } = await this.deps.target(params);
    const best = async (t) => {
      const seen = await within(chrome.scripting.executeScript({ target: { tabId: t.id, allFrames: true }, func: media, args: [null, 0], injectImmediately: true }), 1000);
      return (seen || []).filter((r) => r && r.result).sort((a, b) => b.result.worth - a.result.worth)[0];
    };
    let where = tab, found = pagePolicy(tab.url || '', this.deps.hosts()) === 'ok' ? await best(tab) : null;
    if (!found) {
      // Music in another tab, when there is only one that plays.
      const loud = (await chrome.tabs.query({ audible: true })).filter((t) => !t.incognito && pagePolicy(t.url || '', this.deps.hosts()) === 'ok');
      if (loud.length === 1) { where = loud[0]; found = await best(where); }
    }
    if (!found) throw new BridgeError('not_found', 'Nothing here plays.');
    this.deps.check(where);
    const act = async () => ((await chrome.scripting.executeScript({ target: { tabId: where.id, frameIds: [found.frameId] }, func: media, args: [step, seconds], injectImmediately: true }))[0] || {}).result || {};
    let result = await act();
    if (result.blocked) {
      // Chrome only lets a page start a sound after a hand touched it.
      await this.deps.debug.touch(where.id);
      result = await act();
      if (result.blocked) throw new BridgeError('unsupported', 'The browser only lets the owner start this one.');
    }
    return { tabId: where.id, ...result };
  }

  async keys(params) {
    const { tab } = await this.deps.target(params);
    this.deps.check(tab);
    const keys = combination(params.key);
    if (!keys) throw new BridgeError('bad_request', 'Those are not keys I press.');
    if ((await this.deps.page(tab.id, { cmd: 'secretFocus' }, 1500)).secret) throw new BridgeError('password_field', 'Not while the cursor is in a password field.');
    await this.deps.debug.together(tab.id, keys);
    return { tabId: tab.id };
  }

  async pdf(params) {
    const { tab } = await this.deps.target(params);
    this.deps.check(tab);
    // A filled in password or card number doesn't go into a file.
    if ((await this.deps.page(tab.id, { cmd: 'secrets' }, 1500)).filled) throw new BridgeError('password_field', 'Not while a password or card number is filled in.');
    const data = await this.deps.debug.pdf(tab.id);
    if (data.length > 45000000) throw new BridgeError('unsupported', 'That page is too big for one file.');
    return { tabId: tab.id, data, title: tab.title || '' };
  }
}
