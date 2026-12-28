// Tabs as a set: many tabs in one request, and never a wait for the page in front.
import { BridgeError, clampInt, safeNavigationURL } from './protocol.js';
import { pagePolicy } from './sites.js';

export const MOST_TABS = 500;
export const CHANGES = Object.freeze(['pin', 'unpin', 'mute', 'unmute', 'sleep', 'group', 'ungroup', 'newWindow']);

/** The ids in a request, each once. */
export function tabIds(params) {
  const list = params && params.tabIds;
  if (!Array.isArray(list) || !list.length || list.length > MOST_TABS || !list.every((id) => Number.isSafeInteger(id) && id >= 0)) {
    throw new BridgeError('bad_request', 'tabIds must be a list of tab ids.');
  }
  return [...new Set(list)];
}

/** What the app gets to know about a tab. `idleMs` is the time since it was last in front. */
export function describeTab(tab, { focusedWindowId, extraHosts = [], now = Date.now() }) {
  const url = tab.url || tab.pendingUrl || '';
  const info = {
    id: tab.id,
    windowId: tab.windowId,
    index: tab.index,
    url,
    title: tab.title || '',
    status: tab.status || '',
    incognito: !!tab.incognito,
    active: !!tab.active && focusedWindowId === tab.windowId,
    shown: !!tab.active,
    sensitive: pagePolicy(url, extraHosts) === 'sensitive_site'
  };
  if (Number.isFinite(tab.lastAccessed)) info.idleMs = Math.max(0, Math.round(now - tab.lastAccessed));
  if (tab.pinned) info.pinned = true;
  if (tab.audible) info.audible = true;
  if (tab.mutedInfo && tab.mutedInfo.muted) info.muted = true;
  if (tab.discarded) info.asleep = true;
  if (tab.groupId >= 0) info.groupId = tab.groupId;
  return info;
}

/** What `openTabs` may open: addresses, or tabs as `closeTabs` returned them. */
export function openList(params) {
  const list = params && params.tabs;
  if (!Array.isArray(list) || !list.length || list.length > MOST_TABS) throw new BridgeError('bad_request', 'tabs must be a list.');
  return list.map((item) => ({
    url: safeNavigationURL(item && item.url),
    windowId: Number.isSafeInteger(item.windowId) ? item.windowId : undefined,
    index: Number.isSafeInteger(item.index) && item.index >= 0 ? item.index : undefined,
    pinned: item.pinned === true
  }));
}

/** For each frame of a tab, whether something typed there would be lost. */
export async function typedIn(tabId) {
  const target = { tabId, allFrames: true };
  // One after the other: sent at once, the second one can be first, and then nothing seems to be typed.
  await chrome.scripting.executeScript({ target, files: ['typed.js'], injectImmediately: true });
  const results = await chrome.scripting.executeScript({ target, func: () => globalThis.__skybreakTyped(), injectImmediately: true });
  return results;
}

export class TabSet {
  /** `deps`: `focusedWindow()`, `extraHosts()`, `incognitoAllowed()`, `readPage(tabId, maxChars)`, `letLeave(tab)`. */
  constructor(deps) { this.deps = deps; }

  async list() {
    const [all, focused] = await Promise.all([chrome.tabs.query({ windowType: 'normal' }), this.deps.focusedWindow().catch(() => null)]);
    const open = all.filter((t) => !t.incognito);
    const context = { focusedWindowId: focused ? focused.id : -1, extraHosts: this.deps.extraHosts(), now: Date.now() };
    return { tabs: open.slice(0, MOST_TABS).map((t) => describeTab(t, context)), privateTabs: all.length - open.length };
  }

  /** The tabs that are still open and that Skybreak may touch. */
  async #find(ids, { sensitive = false } = {}) {
    const wanted = new Set(ids);
    const all = await chrome.tabs.query({});
    return all.filter((t) => wanted.has(t.id) && !(t.incognito && !this.deps.incognitoAllowed())
      && (sensitive || pagePolicy(t.url || t.pendingUrl || '', this.deps.extraHosts()) !== 'sensitive_site'));
  }

  /** One call to the browser, however many there are. Says which are really gone. */
  async close(params) {
    const found = await this.#find(tabIds(params), { sensitive: params.sensitive === true });
    if (!found.length) return { closed: [], stayed: [] };
    const waiting = new Set(found.map((t) => t.id));
    let finish;
    const gone = new Promise((done) => { finish = done; });
    const onRemoved = (id) => { if (waiting.delete(id) && !waiting.size) finish(); };
    chrome.tabs.onRemoved.addListener(onRemoved);
    // The owner said yes to losing what is typed, so the page doesn't ask the same thing again.
    if (params.leave === true) await Promise.race([Promise.allSettled(found.map((t) => this.deps.letLeave(t))), new Promise((done) => setTimeout(done, 300))]);
    // A page may ask "Leave site?". Then its tab stays until the owner answers.
    const timer = setTimeout(finish, 1500);
    try {
      await chrome.tabs.remove(found.map((t) => t.id)).catch(async () => {
        // One of them closed by itself just now, and Chrome refuses the whole list for that.
        const refused = new Set();
        await Promise.all(found.map((t) => chrome.tabs.remove(t.id).catch(async () => {
          // Gone already, or Chrome won't: it closes none while the owner drags one.
          if (await chrome.tabs.get(t.id).catch(() => null)) refused.add(t.id); else waiting.delete(t.id);
        })));
        if ([...waiting].every((id) => refused.has(id))) finish();
      });
      await gone;
    } finally {
      clearTimeout(timer);
      chrome.tabs.onRemoved.removeListener(onRemoved);
    }
    return {
      closed: found.filter((t) => !waiting.has(t.id)).sort((a, b) => a.windowId - b.windowId || a.index - b.index)
        .map((t) => ({ id: t.id, url: t.url || t.pendingUrl || '', title: t.title || '', windowId: t.windowId, index: t.index, pinned: !!t.pinned })),
      stayed: [...waiting]
    };
  }

  /**
   * Which of these have typed text that closing would lose, and which didn't answer in time (`unchecked`: nobody knows).
   * Sleeping tabs are not woken for it.
   */
  async unsaved(params) {
    const found = (await this.#find(tabIds(params)))
      .filter((t) => !t.discarded && t.status !== 'unloaded' && pagePolicy(t.url || '', this.deps.extraHosts()) === 'ok');
    const withText = [];
    const unchecked = new Set(found.map((t) => t.id));
    const looks = found.map(async (t) => {
      const results = await typedIn(t.id);
      unchecked.delete(t.id);
      if (results.some((r) => r && r.result)) withText.push(t.id);
    });
    // A page that hangs doesn't hold up the rest.
    await Promise.race([Promise.allSettled(looks), new Promise((done) => setTimeout(done, clampInt(params.timeoutMs, 50, 2000, 300)))]);
    return { tabIds: withText.slice(), unchecked: [...unchecked] };
  }

  async open(params) {
    const wanted = openList(params);
    const front = params.active === true;
    const focused = await this.deps.focusedWindow(params).catch(() => null);
    const windows = new Set((await chrome.windows.getAll({ windowTypes: ['normal'] })).map((w) => w.id));
    const opened = [];
    let first = true;
    // In order, so each one lands where it was. Creating a tab doesn't wait for its page.
    for (const item of wanted) {
      const windowId = windows.has(item.windowId) ? item.windowId : (focused && windows.has(focused.id) ? focused.id : [...windows][0]);
      if (windowId === undefined) {
        const win = await chrome.windows.create({ url: item.url, focused: true });
        windows.add(win.id);
        opened.push(win.tabs[0].id);
      } else {
        const place = windowId === item.windowId ? { index: item.index } : {};
        const tab = await chrome.tabs.create({ url: item.url, windowId, active: front && first, pinned: item.pinned, ...place });
        opened.push(tab.id);
      }
      first = false;
    }
    return { tabIds: opened };
  }

  async change(params) {
    const change = params.change;
    if (!CHANGES.includes(change)) throw new BridgeError('bad_request', 'change is not one I know.');
    const found = await this.#find(tabIds(params));
    if (!found.length) throw new BridgeError('no_tab', 'Those tabs are closed.');
    const ids = found.map((t) => t.id);
    const each = async (work) => {
      const results = await Promise.allSettled(ids.map(work));
      return ids.filter((_, i) => results[i].status === 'fulfilled');
    };
    switch (change) {
      case 'pin':
      case 'unpin': return { tabIds: await each((id) => chrome.tabs.update(id, { pinned: change === 'pin' })) };
      case 'mute':
      case 'unmute': return { tabIds: await each((id) => chrome.tabs.update(id, { muted: change === 'mute' })) };
      case 'sleep': {
        // The one in front can't sleep, and Chrome gives a sleeping tab a new id.
        const done = [];
        await Promise.allSettled(found.filter((t) => !t.active && !t.discarded).map(async (t) => {
          const now = await chrome.tabs.discard(t.id);
          if (now) done.push(now.id);
        }));
        return { tabIds: done };
      }
      case 'group':
        await chrome.tabs.group({ tabIds: ids });
        return { tabIds: ids };
      case 'ungroup':
        await chrome.tabs.ungroup(ids);
        return { tabIds: ids };
      default: {
        const win = await chrome.windows.create({ tabId: ids[0], focused: true });
        if (ids.length > 1) await chrome.tabs.move(ids.slice(1), { windowId: win.id, index: -1 });
        return { tabIds: ids };
      }
    }
  }

  /** The text of several tabs at once. Each answers for itself, and one that can't be read says why. */
  async read(params) {
    const ids = tabIds(params).slice(0, 30);
    const maxChars = clampInt(params.maxChars, 200, 50000, 4000);
    const known = new Map((await chrome.tabs.query({})).map((t) => [t.id, t]));
    return {
      pages: await Promise.all(ids.map(async (id) => {
        const tab = known.get(id);
        if (!tab) return { id, error: 'no_tab' };
        if (tab.incognito && !this.deps.incognitoAllowed()) return { id, error: 'incognito' };
        const policy = pagePolicy(tab.url || '', this.deps.extraHosts());
        if (policy !== 'ok') return { id, error: policy };
        if (tab.discarded || tab.status === 'unloaded') return { id, title: tab.title || '', url: tab.url, error: 'asleep' };
        try {
          const page = await this.deps.readPage(id, maxChars);
          return { id, title: page.title, url: page.url, text: page.text, truncated: !!page.truncated };
        } catch (err) {
          return { id, title: tab.title || '', url: tab.url, error: err.code || 'internal' };
        }
      }))
    };
  }
}
