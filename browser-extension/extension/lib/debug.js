// Chrome's own debugger connection, for what a page script can't do: running a script the app wrote, real clicks and keys,
// and a picture of one tab. Chrome shows "Skybreak started debugging this browser" while it is connected, so it connects
// when it is needed and lets go when nothing used it for a while.
import { BridgeError, clampInt } from './protocol.js';
import { helpers } from './watch.js';

const IDLE_MS = 20000;
// After "Cancel" on Chrome's bar nothing connects again for this long. By then the app has ended the task.
const CANCELED_MS = 5000;
// Nothing else is ever sent. No cookies, no network, no storage.
const COMMANDS = new Set(['Runtime.evaluate', 'Runtime.terminateExecution', 'Input.dispatchMouseEvent', 'Input.dispatchKeyEvent', 'Input.insertText', 'Page.captureScreenshot', 'Page.getLayoutMetrics', 'Page.getFrameTree', 'Page.createIsolatedWorld', 'Page.printToPDF', 'Input.setInterceptDrags', 'Input.dispatchDragEvent']);

const KEYS = {
  enter: ['Enter', 'Enter', 13, '\r'], tab: ['Tab', 'Tab', 9], escape: ['Escape', 'Escape', 27], space: [' ', 'Space', 32, ' '],
  backspace: ['Backspace', 'Backspace', 8], delete: ['Delete', 'Delete', 46], up: ['ArrowUp', 'ArrowUp', 38], down: ['ArrowDown', 'ArrowDown', 40],
  left: ['ArrowLeft', 'ArrowLeft', 37], right: ['ArrowRight', 'ArrowRight', 39], pageup: ['PageUp', 'PageUp', 33], pagedown: ['PageDown', 'PageDown', 34],
  home: ['Home', 'Home', 36], end: ['End', 'End', 35]
};

const SIGNS = { '-': 'Minus', '=': 'Equal', '[': 'BracketLeft', ']': 'BracketRight', '\\': 'Backslash', ';': 'Semicolon', "'": 'Quote', ',': 'Comma', '.': 'Period', '/': 'Slash', '`': 'Backquote' };
const HELD = { alt: ['Alt', 'AltLeft', 18, 1], ctrl: ['Control', 'ControlLeft', 17, 2], cmd: ['Meta', 'MetaLeft', 91, 4], shift: ['Shift', 'ShiftLeft', 16, 8] };

/** "cmd+shift+k" as the keys to hold and the one to press, or null. */
export function combination(text) {
  const parts = String(text || '').toLowerCase().split('+').map((p) => p.trim());
  const name = parts.pop();
  if (!parts.length || new Set(parts).size !== parts.length || !parts.every((p) => Object.hasOwn(HELD, p))) return null;
  const hold = parts.map((p) => HELD[p]), modifiers = hold.reduce((sum, h) => sum | h[3], 0), shift = parts.includes('shift');
  if (Object.hasOwn(KEYS, name)) return { hold, modifiers, key: KEYS[name][0], code: KEYS[name][1], number: KEYS[name][2] };
  if (/^[a-z]$/.test(name)) return { hold, modifiers, key: shift ? name.toUpperCase() : name, code: `Key${name.toUpperCase()}`, number: name.toUpperCase().charCodeAt(0) };
  if (/^\d$/.test(name)) return { hold, modifiers, key: name, code: `Digit${name}`, number: name.charCodeAt(0) };
  return Object.hasOwn(SIGNS, name) ? { hold, modifiers, key: name, code: SIGNS[name], number: 0 } : null;
}

/** The script with timers that stop when its switch is turned. */
const stoppable = (code, name) => `(() => {
  let on = true;
  const name = ${JSON.stringify(name)};
  Object.defineProperty(window, name, { value: () => { on = false; }, configurable: true });
  const keep = (start) => (then, ...rest) => start.call(window, (...got) => { if (on && typeof then === 'function') return then(...got); }, ...rest);
  const done = () => { delete window[name]; };
  let out;
  try { out = ((setTimeout, setInterval, requestAnimationFrame) => (${code}\n))(keep(setTimeout), keep(setInterval), keep(requestAnimationFrame)); } catch (e) { done(); throw e; }
  return out !== null && typeof out === 'object' && typeof out.then === 'function' ? out.then((v) => { done(); return v; }, (e) => { done(); throw e; }) : (done(), out);
})()`;

export class PageDebugger {
  #attached = new Map();
  /** Scripts that are changing a page right now: the name of their switch, by tab. */
  #running = new Map();
  /** Who waits for what is picked up in a tab. */
  #carried = new Map();
  /** When the owner last pressed "Cancel" on Chrome's bar. */
  #canceled = -Infinity;

  constructor() {
    chrome.debugger.onDetach.addListener((source, reason) => {
      if (reason === 'canceled_by_user') this.#canceled = performance.now();
      this.#forget(source.tabId);
    });
    chrome.debugger.onEvent.addListener((source, name, params) => {
      if (name === 'Input.dragIntercepted' && this.#carried.has(source.tabId)) this.#carried.get(source.tabId)(params.data);
    });
  }

  #forget(tabId) {
    const entry = this.#attached.get(tabId);
    if (entry) clearTimeout(entry.timer);
    this.#attached.delete(tabId);
  }

  #unlessCanceled() {
    if (performance.now() - this.#canceled < CANCELED_MS) throw new BridgeError('canceled', 'The owner pressed Cancel.');
  }

  async #connect(tabId) {
    this.#unlessCanceled();
    let entry = this.#attached.get(tabId);
    if (!entry) {
      entry = { timer: 0, busy: 0, ready: chrome.debugger.attach({ tabId }, '1.3') };
      this.#attached.set(tabId, entry);
    }
    try {
      await entry.ready;
    } catch (_) {
      this.#forget(tabId);
      // Someone else's tools are open on this tab, or the owner's rules don't allow it.
      throw new BridgeError('unsupported', 'The browser did not let Skybreak connect to this tab.');
    }
    clearTimeout(entry.timer);
    return entry;
  }

  /**
   * A place of our own in the page: the same document, but with the browser's own functions. Many sites put theirs in the place of
   * `querySelectorAll` and others, and Chrome then takes every look for a change. The page can't see or change anything here.
   */
  async #world(tabId) {
    const entry = this.#attached.get(tabId);
    if (entry && entry.world) return entry.world;
    const { frameTree } = await this.#send(tabId, 'Page.getFrameTree', {});
    const { executionContextId: contextId } = await this.#send(tabId, 'Page.createIsolatedWorld', { frameId: frameTree.frame.id, worldName: 'skybreak' });
    const world = { contextId, mark: crypto.randomUUID() };
    await this.#send(tabId, 'Runtime.evaluate', { expression: `globalThis.skybreakMark = ${JSON.stringify(world.mark)}`, contextId });
    const now = this.#attached.get(tabId);
    if (now) now.world = world;
    return world;
  }

  /** Only looks, in that place. A page that is gone took it along, and its number may belong to another one by now. */
  async #peek(tabId, expression, timeout) {
    const { contextId, mark } = await this.#world(tabId);
    const gone = () => {
      const entry = this.#attached.get(tabId);
      if (entry && entry.world && entry.world.mark === mark) entry.world = null;
      return new BridgeError('navigated', 'The page changed.');
    };
    let answer;
    try {
      answer = await this.#send(tabId, 'Runtime.evaluate', {
        expression: `globalThis.skybreakMark !== ${JSON.stringify(mark)} ? 'skybreak: gone' : (${expression}\n)`, contextId,
        returnByValue: true, throwOnSideEffect: true, timeout, allowUnsafeEvalBlockedByCSP: true
      });
    } catch (err) {
      if (/cannot find context|context with specified id/i.test(err.message) || err.code === 'navigated') throw gone();
      throw err;
    }
    if (!answer.exceptionDetails && answer.result.value === 'skybreak: gone') throw gone();
    return answer;
  }

  async release(tabId) {
    if (!this.#attached.has(tabId)) return;
    this.#forget(tabId);
    await chrome.debugger.detach({ tabId }).catch(() => {});
  }

  async releaseAll() {
    await Promise.all([...this.#attached.keys()].map((tabId) => this.release(tabId)));
  }

  async #send(tabId, command, params) {
    if (!COMMANDS.has(command)) throw new BridgeError('internal', 'Not a command Skybreak uses.');
    const entry = await this.#connect(tabId);
    // The quiet time only begins when nothing is going on any more. A script may take longer than that.
    entry.busy += 1;
    try {
      return await chrome.debugger.sendCommand({ tabId }, command, params);
    } catch (err) {
      this.#unlessCanceled();
      const text = String((err && err.message) || err);
      if (/detached|not attached|closed|navigated|context was destroyed/i.test(text)) {
        // "Not attached" is said before anything is sent. With the others it had begun.
        throw Object.assign(new BridgeError('navigated', 'The page changed.'), { begun: !/not attached/i.test(text) });
      }
      throw new BridgeError('internal', text);
    } finally {
      entry.busy -= 1;
      if (!entry.busy && this.#attached.get(tabId) === entry) {
        clearTimeout(entry.timer);
        entry.timer = setTimeout(() => this.release(tabId), IDLE_MS);
      }
    }
  }

  /**
   * Runs a script in the page. With `readOnly`, Chrome itself stops it before it changes anything, and the answer is
   * `{changes: true}`: nothing happened yet, and the app can ask first.
   */
  async evaluate(tabId, { code, readOnly, timeoutMs }) {
    let answer;
    // The short words of a look (find, all, text ...) also work here.
    if (/^\(.*\)$/s.test(code) && /(?<![.\w$])(all|find|text|field|color|at|middle|shown)\(/.test(code)) code = `(() => { const { shown, all, text, find, field, at, middle, color } = (${helpers})(); return ${code}; })()`;
    // One that waits in between can be switched off there, so a stop is a stop for it too.
    const name = readOnly !== true && /^\([\s\S]*\)\(\)$/.test(code) ? `skybreak${crypto.randomUUID()}` : null;
    if (name) this.#running.set(tabId, name);
    try {
      answer = await this.#send(tabId, 'Runtime.evaluate', {
        expression: name ? stoppable(code, name) : code, returnByValue: true, awaitPromise: readOnly !== true, userGesture: readOnly !== true, throwOnSideEffect: readOnly === true,
        timeout: clampInt(timeoutMs, 50, 10000, 3000), allowUnsafeEvalBlockedByCSP: true
      });
    } catch (err) {
      if (/terminated/i.test(err.message)) return { error: 'it took too long and was stopped' };
      // It may have done all it had to do, such as sending a form. Whoever asked has to look, and never runs it again.
      if (err.begun && readOnly !== true) return { left: true };
      throw err;
    } finally {
      if (name && this.#running.get(tabId) === name) this.#running.delete(tabId);
    }
    const problem = answer.exceptionDetails;
    if (problem) {
      const text = String((problem.exception && problem.exception.description) || problem.text || 'It did not work.').split('\n')[0];
      if (readOnly === true && /side.?effect/i.test(text)) {
        // Maybe only because the page has put its own functions in the way.
        const again = await this.#peek(tabId, code, clampInt(timeoutMs, 50, 10000, 3000)).catch(() => null);
        if (!again || again.exceptionDetails) return { changes: true };
        return { value: this.#words(again) };
      }
      return { error: text.slice(0, 300) };
    }
    return { value: this.#words(answer) };
  }

  #words(answer) {
    const value = answer.result && answer.result.value;
    const text = value === undefined ? undefined : typeof value === 'string' ? value : JSON.stringify(value);
    return text !== undefined && text.length > 100000 ? text.slice(0, 100000) : text;
  }

  /** Whatever a script still waits for there never comes. */
  async endScripts() {
    await Promise.all([...this.#running].map(([tabId, name]) => this.#send(tabId, 'Runtime.evaluate', { expression: `window[${JSON.stringify(name)}]?.()` }).catch(() => {})));
  }

  /** One look of a watch. It never waits and never changes anything: Chrome stops it before it would. */
  async look(tabId, expression) {
    let answer;
    try {
      answer = await this.#peek(tabId, expression, 500);
    } catch (err) {
      if (/terminated/i.test(err.message)) return { error: 'one look took longer than half a second', slow: true };
      throw err;
    }
    const problem = answer.exceptionDetails;
    if (!problem) return answer.result.value;
    const text = String((problem.exception && problem.exception.description) || problem.text || 'It did not work.').split('\n')[0].slice(0, 300);
    if (/side.?effect/i.test(text)) return { error: 'the look may only look, and it tried to change something. Give back what to click or type instead', final: true, changes: true };
    if (/^ReferenceError/.test(text)) return { error: `${text}. A look sees nothing from outside: give it along as {data: ...}, and it comes as the second input`, final: true };
    return { error: text, final: /SyntaxError|is not a function/.test(text) };
  }

  /** The text as single keys, as fast as they go. For pages that listen to keys. */
  async keys(tabId, text) {
    const sent = [];
    for (const char of text) {
      const code = /[a-z]/i.test(char) ? `Key${char.toUpperCase()}` : /\d/.test(char) ? `Digit${char}` : char === ' ' ? 'Space' : '';
      const base = { key: char, code, windowsVirtualKeyCode: /[a-z0-9 ]/i.test(char) ? char.toUpperCase().charCodeAt(0) : 0 };
      sent.push(this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'keyDown', text: char }), this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'keyUp' }));
    }
    await Promise.all(sent);
  }

  /** Moves the page, or the list with its own bar at that place. */
  async wheel(tabId, dy, over = null) {
    const move = (y, at) => {
      const root = document.scrollingElement || document.documentElement;
      // The page itself doesn't move, but its biggest list does.
      if (!at && root.scrollHeight <= root.clientHeight + 4) {
        let best = null, size = 0;
        for (const n of document.querySelectorAll('*')) if (n.scrollHeight > n.clientHeight + 4 && n.clientHeight > 80 && n.clientWidth * n.clientHeight > size && /auto|scroll|overlay/.test(getComputedStyle(n).overflowY)) { best = n; size = n.clientWidth * n.clientHeight; }
        if (best) { best.scrollBy({ top: y, behavior: 'instant' }); return; }
      }
      let el = at && document.elementFromPoint(Math.min(Math.max(at[0], 1), innerWidth - 1), Math.min(Math.max(at[1], 1), innerHeight - 1));
      while (el && el.shadowRoot) { const inner = el.shadowRoot.elementFromPoint(at[0], at[1]); if (!inner || inner === el) break; el = inner; }
      const up = (n) => n.parentElement || (n.getRootNode().host ?? null);
      while (el && !(el !== document.body && el !== document.documentElement && el.scrollHeight > el.clientHeight + 4 && /auto|scroll|overlay/.test(getComputedStyle(el).overflowY))) el = up(el);
      (el || window).scrollBy({ top: y, behavior: 'instant' });
    };
    await this.#send(tabId, 'Runtime.evaluate', { expression: `(${move})(${Math.round(Number(dy) || 0)}, ${JSON.stringify(over)})`, returnByValue: true });
  }

  /** Which page this is, as a number that no other page has. */
  async which(tabId) { return (await this.#send(tabId, 'Runtime.evaluate', { expression: 'performance.timeOrigin', returnByValue: true, throwOnSideEffect: true })).result.value; }

  /** Only to the spot. The page then draws once more before the press. */
  async move(tabId, [x, y], { force = false } = {}) {
    const entry = this.#attached.get(tabId);
    // It is there already, as in a game with one big button.
    if (!force && entry && entry.at === `${x},${y}`) return;
    await this.#send(tabId, 'Input.dispatchMouseEvent', { x, y, type: 'mouseMoved', button: 'none', pointerType: 'mouse' });
    const now = this.#attached.get(tabId);
    if (now) now.at = `${x},${y}`;
  }

  async click(tabId, [x, y], { count = 1, button = 'left', there = false } = {}) {
    const at = { x, y, button, pointerType: 'mouse' };
    const entry = this.#attached.get(tabId);
    if (entry) entry.at = `${x},${y}`;
    if (!there) await this.#send(tabId, 'Input.dispatchMouseEvent', { ...at, type: 'mouseMoved', button: 'none' });
    for (let n = 1; n <= count; n++) {
      await this.#send(tabId, 'Input.dispatchMouseEvent', { ...at, type: 'mousePressed', clickCount: n });
      await this.#send(tabId, 'Input.dispatchMouseEvent', { ...at, type: 'mouseReleased', clickCount: n });
    }
  }

  /** Takes the thing at one place to another, with a real press and a real release. */
  async drag(tabId, from, to) {
    const mouse = (type, [x, y], more = {}) => this.#send(tabId, 'Input.dispatchMouseEvent', { type, x, y, button: 'left', pointerType: 'mouse', ...more });
    const pause = (ms) => new Promise((r) => setTimeout(r, ms));
    let data = null, at = from;
    this.#carried.set(tabId, (what) => { data = what; });
    const entry = this.#attached.get(tabId);
    if (entry) entry.at = undefined;
    await this.#send(tabId, 'Input.setInterceptDrags', { enabled: true });
    let down = false;
    try {
      await mouse('mouseMoved', from, { button: 'none' });
      await mouse('mousePressed', from, { clickCount: 1, buttons: 1 });
      down = true;
      // A page only starts a drag after a few points, and many pages look where the pointer is on the way.
      const steps = 8;
      for (let i = 1; i <= steps && !data; i++) {
        at = [from[0] + (to[0] - from[0]) * i / steps, from[1] + (to[1] - from[1]) * i / steps];
        await mouse('mouseMoved', at, { buttons: 1 });
        await pause(i < 3 ? 30 : 12);
      }
      if (data) {
        for (const type of ['dragEnter', 'dragOver', 'dragOver', 'drop']) {
          await this.#send(tabId, 'Input.dispatchDragEvent', { type, x: to[0], y: to[1], data });
          await pause(15);
        }
      } else await mouse('mouseMoved', to, { buttons: 1 });
      at = to;
    } finally {
      // Never a page with something still in its hand.
      if (down) await mouse('mouseReleased', at, { clickCount: 1 }).catch(() => {});
      this.#carried.delete(tabId);
      await this.#send(tabId, 'Input.setInterceptDrags', { enabled: false }).catch(() => {});
    }
  }

  /** Several keys at once, such as Command and K. */
  async together(tabId, { hold, modifiers, key, code, number }) {
    let held = 0;
    for (const [name, place, n, bit] of hold) await this.#send(tabId, 'Input.dispatchKeyEvent', { type: 'rawKeyDown', key: name, code: place, windowsVirtualKeyCode: n, modifiers: held |= bit });
    const base = { key, code, windowsVirtualKeyCode: number, nativeVirtualKeyCode: number, modifiers };
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'rawKeyDown' });
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'keyUp' });
    for (const [name, place, n, bit] of [...hold].reverse()) await this.#send(tabId, 'Input.dispatchKeyEvent', { type: 'keyUp', key: name, code: place, windowsVirtualKeyCode: n, modifiers: held &= ~bit });
  }

  /** The page the way it is printed. */
  async pdf(tabId) {
    const { data } = await this.#send(tabId, 'Page.printToPDF', { printBackground: true, preferCSSPageSize: true });
    return data;
  }

  /** As if a hand had just touched the page, so that it may start a sound. */
  async touch(tabId) { await this.#send(tabId, 'Runtime.evaluate', { expression: '1', userGesture: true, returnByValue: true }); }

  async write(tabId, text) { await this.#send(tabId, 'Input.insertText', { text }); }

  async press(tabId, name) {
    const known = KEYS[String(name).toLowerCase()];
    if (!known) throw new BridgeError('bad_request', 'That is not a key I press.');
    const [key, code, windowsVirtualKeyCode, text] = known;
    const base = { key, code, windowsVirtualKeyCode, nativeVirtualKeyCode: windowsVirtualKeyCode };
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: text ? 'keyDown' : 'rawKeyDown', text });
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'keyUp' });
  }

  /** One of the browser's own editing commands, with the keys a hand would press for it. "Paste" takes what is on the clipboard. */
  async command(tabId, name) {
    const [key, command] = { paste: ['v', 'paste'], copy: ['c', 'copy'], all: ['a', 'selectAll'] }[name];
    const mac = (await chrome.runtime.getPlatformInfo()).os === 'mac';
    const held = mac ? ['Meta', 'MetaLeft', 91, 4] : ['Control', 'ControlLeft', 17, 2];
    const base = { key, code: `Key${key.toUpperCase()}`, windowsVirtualKeyCode: key.toUpperCase().charCodeAt(0), modifiers: held[3] };
    const hold = { key: held[0], code: held[1], windowsVirtualKeyCode: held[2] };
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...hold, type: 'rawKeyDown', modifiers: held[3] });
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'rawKeyDown', commands: [command] });
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...base, type: 'keyUp' });
    await this.#send(tabId, 'Input.dispatchKeyEvent', { ...hold, type: 'keyUp', modifiers: 0 });
  }

  /** What the tab shows, also when it is behind another one. */
  async picture(tabId, quality) {
    const { data } = await this.#send(tabId, 'Page.captureScreenshot', { format: 'jpeg', quality: clampInt(quality, 20, 90, 60), optimizeForSpeed: true });
    return { image: data };
  }
}
