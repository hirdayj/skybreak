// Service worker: connects to the Skybreak app through its native messaging host, answers the
// app's requests about the active tab, and passes page work to content.js.
import {
  BridgeError, HOST_NAME, METHODS, PROTOCOL_VERSION, bareHost, browserName, changesSince, clampInt, clampNumber,
  elementRef, errorResponse, isRootURL, okResponse, parseRequest, safeNavigationURL
} from './lib/protocol.js';
import { cleanHostList, pagePolicy, subframeMayBeListed } from './lib/sites.js';
import { TabSet } from './lib/tabset.js';
import { VISITED_DAYS, searchesFor, usualPlace } from './lib/visited.js';
import { PageDebugger } from './lib/debug.js';
import { watch } from './lib/watch.js';
import { More } from './lib/more.js';

const RECONNECT_ALARM = 'skybreak-reconnect';
const status = {
  port: null,
  skybreakConnected: false,
  hostMissing: false,
  lastError: '',
  retryMs: 1000,
  incognitoAllowed: false
};
let extraSensitiveHosts = [];
// Maps `tabId:topDocId:remappedId` -> `{ frameId, innerId, innerDocId }` for cross-origin subframe elements.
const subframeRoutes = new Map();
// The same control in a frame keeps its id from one read to the next.
const subframeIds = new Map();
let subframeSeq = 100000;
// What the app already has of each tab: `{ docId, seq, sent, text }`.
const lastSent = new Map();
let snapshotSeq = 0;
// For the service worker's console in chrome://extensions: `skybreakStatus()` shows the connection.
globalThis.skybreakStatus = () => ({ ...status, port: status.port ? 'open' : 'closed' });

// ---------------------------------------------------------------- connection

function connect() {
  if (status.port) return;
  let port;
  try {
    port = chrome.runtime.connectNative(HOST_NAME);
  } catch (err) {
    onDisconnect(null, String((err && err.message) || err));
    return;
  }
  status.port = port;
  status.lastError = '';
  port.onMessage.addListener(onNativeMessage);
  port.onDisconnect.addListener(() => {
    const message = (chrome.runtime.lastError && chrome.runtime.lastError.message) || '';
    onDisconnect(port, message);
  });
}

function onDisconnect(port, message) {
  if (port && status.port !== port) return;
  status.port = null;
  status.skybreakConnected = false;
  // Nobody is there any more to end what is still going on in a page, such as an arrow.
  letGo().catch(() => {});
  status.lastError = message;
  status.hostMissing = /not found|not installed/i.test(message);
  // Skybreak is not installed: look again now and then. Otherwise retry soon, then back off.
  const delayMs = status.hostMissing ? 5 * 60 * 1000 : status.retryMs;
  status.retryMs = Math.min(status.retryMs * 2, 60 * 1000);
  chrome.alarms.create(RECONNECT_ALARM, { when: Date.now() + Math.max(delayMs, 30 * 1000) });
  if (!status.hostMissing) setTimeout(connect, delayMs);
}

function onNativeMessage(msg) {
  if (!msg || typeof msg !== 'object') return;
  if (msg.event === 'skybreak') {
    status.skybreakConnected = !!(msg.data && msg.data.connected);
    if (!status.skybreakConnected) letGo().catch(() => {});
    if (status.skybreakConnected) status.retryMs = 1000;
    return;
  }
  if (msg.id === undefined || msg.ok !== undefined) return;
  const id = Number.isSafeInteger(msg.id) ? msg.id : -1;
  handle(msg).then(
    (result) => post(okResponse(id, result)),
    (err) => post(errorResponse(id, err))
  );
}

function post(message) {
  try {
    if (status.port) status.port.postMessage(message);
  } catch (_) {
    // The port closed while the answer was on its way; Skybreak times the request out.
  }
}

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RECONNECT_ALARM) connect();
});
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.extension.isAllowedIncognitoAccess().then((allowed) => { status.incognitoAllowed = !!allowed; }, () => {});
connect();

// ---------------------------------------------------------------- tabs

async function lastFocusedWindow() {
  try {
    return await chrome.windows.getLastFocused({ windowTypes: ['normal', 'popup'] });
  } catch (_) {
    throw new BridgeError('no_tab', 'No browser window is open.');
  }
}

/** The window a job works in: the one of `params.tabId`. Its owner may be in another one by now. Otherwise the last focused one. */
async function workWindow(params) {
  if (params && Number.isSafeInteger(params.tabId) && params.tabId >= 0) {
    try {
      const win = await chrome.windows.get((await chrome.tabs.get(params.tabId)).windowId);
      if (win.type === 'normal' && !win.incognito) return win;
    } catch (_) { /* closed meanwhile */ }
  }
  return lastFocusedWindow();
}

/** The tab a request is about: `params.tabId`, or the active tab of the last focused window. */
async function targetTab(params) {
  if (params.tabId !== undefined) {
    const tabId = clampInt(params.tabId, 0, Number.MAX_SAFE_INTEGER, -1);
    try {
      const tab = await chrome.tabs.get(tabId);
      const win = await chrome.windows.get(tab.windowId);
      return { tab, win };
    } catch (_) {
      throw new BridgeError('no_tab', 'That tab is closed.');
    }
  }
  const win = await lastFocusedWindow();
  const [tab] = await chrome.tabs.query({ active: true, windowId: win.id });
  if (!tab) throw new BridgeError('no_tab', 'The window has no active tab.');
  return { tab, win };
}

/** Throws unless Skybreak may read and act on the tab's page. */
function checkPage(tab) {
  // Private windows only show up when the user turned on "Allow in Incognito" for the extension.
  if (tab.incognito && !status.incognitoAllowed) {
    throw new BridgeError('incognito', 'Skybreak does not act in private windows unless you allow it.');
  }
  const policy = pagePolicy(tab.url || tab.pendingUrl || '', extraSensitiveHosts);
  if (policy === 'restricted_page') throw new BridgeError('restricted_page', 'The browser keeps extensions off this page.');
  if (policy === 'sensitive_site') throw new BridgeError('sensitive_site', 'Skybreak does not read or act on bank and password manager sites.');
}

function tabInfo(tab) {
  return {
    id: tab.id,
    windowId: tab.windowId,
    index: tab.index,
    url: tab.url || '',
    title: tab.title || '',
    status: tab.status || '',
    incognito: !!tab.incognito
  };
}

function windowInfo(win) {
  return {
    id: win.id,
    focused: !!win.focused,
    state: win.state || 'normal',
    left: win.left,
    top: win.top,
    width: win.width,
    height: win.height,
    type: win.type || 'normal'
  };
}

function isNoReceiver(err) {
  const text = String((err && err.message) || err);
  return /Receiving end does not exist|Could not establish connection/i.test(text);
}

function isNavigationError(err) {
  const text = String((err && err.message) || err);
  return /message (port|channel) (is )?closed|back\/forward cache|frame was removed|tab was closed/i.test(text);
}

function withTimeout(promise, ms, what) {
  let timer;
  return Promise.race([
    promise,
    new Promise((_, reject) => {
      timer = setTimeout(() => reject(new BridgeError('timeout', `${what} took longer than ${ms} ms.`)), ms);
    })
  ]).finally(() => clearTimeout(timer));
}

/** Tabs whose page is asking "Leave site?" right now. Nothing in them answers until the owner does. */
const leaveQuestions = new Map();
const PAGE_ASKS = () => new BridgeError('page_asks', 'The page is asking whether to leave.');

/** The answer, or the news that the page put a question on the screen instead. */
async function unlessItAsks(tabId, begin) {
  // It may be answered by now, and then the page says something at once. Only that is asked first: the work itself can take longer
  // than that, and it must not be done while nobody hears that it was.
  if (leaveQuestions.has(tabId)) {
    const ping = chrome.tabs.sendMessage(tabId, { cmd: 'ping' }, { frameId: 0 }).catch(() => null);
    const answer = await Promise.race([ping, new Promise((r) => setTimeout(() => r(PAGE_ASKS), 250))]);
    if (answer === PAGE_ASKS) throw PAGE_ASKS();
    leaveQuestions.delete(tabId);
  }
  let stop;
  const news = new Promise((_, no) => { stop = () => no(PAGE_ASKS()); waitingForPage.add(stop); stop.tabId = tabId; });
  try { return await Promise.race([begin(), news]); } finally { waitingForPage.delete(stop); }
}
const waitingForPage = new Set();

/** Sends a command to content.js in the requested frame (`frameId` 0 = top frame), injecting it the first time. */
async function toPage(tabId, payload, timeoutMs = 5000, frameId = 0) {
  const send = () => unlessItAsks(tabId, () => chrome.tabs.sendMessage(tabId, payload, { frameId }));
  let reply;
  try {
    reply = await withTimeout(send(), timeoutMs, 'The page');
  } catch (err) {
    if (err instanceof BridgeError) throw err;
    if (isNavigationError(err)) throw new BridgeError('navigated', 'The page changed while Skybreak was reading it.');
    if (!isNoReceiver(err)) throw new BridgeError('internal', String(err && err.message || err));
    try {
      // Only where nothing answered: a second copy in another frame would forget what the app was shown there.
      await chrome.scripting.executeScript({ target: { tabId, frameIds: [frameId] }, files: ['typed.js', 'content.js'], injectImmediately: true });
    } catch (injectErr) {
      // The page was just being swapped for the next one. That is no reason to give up on it.
      if (/was removed|No frame|not ready|navigat/i.test(String(injectErr && injectErr.message))) throw new BridgeError('navigated', 'The page changed while Skybreak was reading it.');
      throw new BridgeError('restricted_page', 'The browser keeps extensions off this page.');
    }
    try {
      reply = await withTimeout(send(), timeoutMs, 'The page');
    } catch (retryErr) {
      if (retryErr instanceof BridgeError) throw retryErr;
      if (isNavigationError(retryErr)) throw new BridgeError('navigated', 'The page changed while Skybreak was reading it.');
      throw new BridgeError('internal', String(retryErr && retryErr.message || retryErr));
    }
  }
  if (!reply) throw new BridgeError('internal', 'The page did not answer.');
  if (!reply.ok) throw new BridgeError(reply.error && reply.error.code, reply.error && reply.error.message);
  return reply.result;
}

// ---------------------------------------------------------------- methods

async function hello(params) {
  if (params.sensitiveHosts !== undefined) extraSensitiveHosts = cleanHostList(params.sensitiveHosts);
  status.incognitoAllowed = await chrome.extension.isAllowedIncognitoAccess();
  const data = navigator.userAgentData;
  return {
    protocol: PROTOCOL_VERSION,
    extension: { id: chrome.runtime.id, version: chrome.runtime.getManifest().version },
    browser: { name: browserName(data && data.brands, navigator.userAgent), userAgent: navigator.userAgent },
    incognitoAllowed: status.incognitoAllowed,
    methods: METHODS
  };
}

async function state(params) {
  const { tab, win } = await targetTab(params);
  let usable = 'ok';
  try {
    checkPage(tab);
  } catch (err) {
    usable = err.code || 'internal';
  }
  return { tab: tabInfo(tab), window: windowInfo(win), page: usable };
}

function pruneSubframeRoutesForTab(tabId) {
  const prefix = `${tabId}:`;
  for (const key of subframeRoutes.keys()) {
    if (key.startsWith(prefix)) subframeRoutes.delete(key);
  }
  if (subframeIds.size > 4000) subframeIds.clear();
}

/** How long a page waits for what its frames from other sites say. An advert is not worth more. */
const FRAMES_MS = 150;

/** What each frame from another site lists. The page's own frames are read with the page. */
async function readFrames(tabId, cap) {
  const ask = (target) => chrome.scripting.executeScript({
    target,
    injectImmediately: true,
    func: (most) => {
      if (window === window.top) return null;
      try { if (window.top.document) return null; } catch (_) { /* another site */ }
      const agent = globalThis.__skybreakPageAgent;
      return agent ? agent.snapshotSubframe(most) : 'new';
    },
    args: [cap]
  });
  const first = await ask({ tabId, allFrames: true });
  const fresh = first.filter((r) => r && r.result === 'new').map((r) => r.frameId);
  if (!fresh.length) return first;
  await chrome.scripting.executeScript({ target: { tabId, frameIds: fresh }, files: ['content.js'], injectImmediately: true });
  return first.concat(await ask({ tabId, frameIds: fresh })).filter((r) => r && r.result !== 'new');
}

async function mergeSubframeSnapshots(tabId, page, maxElements) {
  const meta = Array.isArray(page.opaqueFrameMeta) ? page.opaqueFrameMeta : [];
  if (!meta.length || page.elements.length >= maxElements) return;
  try {
    const frameResults = await withTimeout(readFrames(tabId, Math.max(10, maxElements - page.elements.length)), FRAMES_MS, 'A frame');
    const unmatchedMeta = meta.map((m, idx) => ({ ...m, idx, matched: false }));
    for (const item of frameResults || []) {
      if (!item || item.frameId === 0 || !item.result) continue;
      const sub = item.result;
      if (!sub || !Array.isArray(sub.elements)) continue;
      const subURL = String(sub.url || '');
      // A bank or password manager frame (a payment form, say) is never read: it stays an opaque frame.
      if (!subframeMayBeListed(subURL, extraSensitiveHosts)) continue;
      const subW = Math.round((sub.viewport && sub.viewport.width) || 0);
      const subH = Math.round((sub.viewport && sub.viewport.height) || 0);
      // Its place among the frames says which one it is. One that has a place but isn't in view belongs nowhere.
      let host;
      if (sub.path) host = unmatchedMeta.find((m) => !m.matched && m.path === sub.path);
      else {
        // Inside a component a frame has no such place. Then its address counts, and after that its size.
        const free = unmatchedMeta.filter((m) => !m.matched && !m.path);
        host = free.find((m) => m.src && subURL && (m.src === subURL || subURL.startsWith(m.src)))
          || (subW > 0 && subH > 0 ? free.find((m) => Math.abs(m.width - subW) <= 12 && Math.abs(m.height - subH) <= 12) : undefined);
      }
      if (!host) continue;
      host.matched = true;
      const [offX, offY] = host.origin;
      for (const el of sub.elements) {
        if (page.elements.length >= maxElements) break;
        const own = `${tabId}:${page.docId}:${item.frameId}:${sub.docId}:${el.id}`;
        if (!subframeIds.has(own)) {
          subframeSeq += 1;
          subframeIds.set(own, `e${subframeSeq}`);
        }
        const remappedId = subframeIds.get(own);
        subframeRoutes.set(`${tabId}:${page.docId}:${remappedId}`, {
          frameId: item.frameId,
          innerId: el.id,
          innerDocId: sub.docId,
          hostId: host.id
        });
        const shifted = {
          ...el,
          id: remappedId,
          rect: [el.rect[0] + offX, el.rect[1] + offY, el.rect[2], el.rect[3]],
          point: el.point ? [el.point[0] + offX, el.point[1] + offY] : undefined
        };
        page.elements.push(shifted);
      }
      if (Array.isArray(sub.secureRects)) {
        for (const sr of sub.secureRects) {
          page.secureRects.push([sr[0] + offX, sr[1] + offY, sr[2], sr[3]]);
        }
      }
      if (Array.isArray(sub.webmcpTools) && sub.webmcpTools.length) {
        page.webmcpTools = (page.webmcpTools || []).concat(sub.webmcpTools);
      }
    }
    // Keep only truly unresolved cross-origin frames in `opaqueFrames`.
    page.opaqueFrames = unmatchedMeta.filter((m) => !m.matched).map((m) => m.rect);
  } catch (_) {
    // Subframe injection can fail on sandboxed frames without hurting the top-frame snapshot.
  }
}

async function snapshot(params) {
  const { tab, win } = await targetTab(params);
  checkPage(tab);
  const maxElements = clampInt(params.maxElements, 1, 400, 150);
  const textChars = clampInt(params.textChars, 0, 12000, 0);
  const [zoom, page] = await Promise.all([
    chrome.tabs.getZoom(tab.id).catch(() => 1),
    toPage(tab.id, { cmd: 'snapshot', maxElements, textChars }, 4000, 0)
  ]);
  pruneSubframeRoutesForTab(tab.id);
  await mergeSubframeSnapshots(tab.id, page, maxElements);
  delete page.opaqueFrameMeta;
  const full = { tab: tabInfo(tab), window: windowInfo(win), zoom, ...page };
  return onlyChanges(tab.id, params.since, full);
}

/** Leaves out what the app already has when it names the last read of this same page. */
function onlyChanges(tabId, since, full) {
  const had = lastSent.get(tabId);
  snapshotSeq += 1;
  full.seq = snapshotSeq;
  lastSent.set(tabId, {
    docId: full.docId, seq: full.seq, text: full.text, sent: new Map(full.elements.map((el) => [el.id, JSON.stringify(el)]))
  });
  if (!since || !had || had.docId !== full.docId || had.docId !== since.docId || had.seq !== since.seq) return full;
  const diff = changesSince(had.sent, full.elements);
  if (!diff) return full;
  full.delta = true;
  full.elements = diff.changed;
  full.removed = diff.removed;
  if (full.text !== undefined && full.text === had.text) delete full.text;
  return full;
}

chrome.tabs.onUpdated.addListener((tabId, change) => { if (change.url || change.status === 'complete') leaveQuestions.delete(tabId); });

chrome.tabs.onRemoved.addListener((tabId) => {
  lastSent.delete(tabId);
  leaveQuestions.delete(tabId);
  pruneSubframeRoutesForTab(tabId);
});

/** After these the page may be on its way out, and the next look must be at the new one. */
const MAY_LEAVE = ['click', 'select', 'press', 'type'];

async function act(method, params) {
  const { tab } = await targetTab(params);
  checkPage(tab);
  const result = await actOn(tab, method, params);
  if (MAY_LEAVE.includes(method) && result && !result.openedTabId) {
    const now = await chrome.tabs.get(tab.id).catch(() => null);
    if (now && (now.pendingUrl || !tab.pendingUrl && now.url !== tab.url && now.status === 'loading')) Object.assign(result, { leaving: true, mutated: true });
  }
  return result;
}

/** The frame an element is in, and what to call it there. */
function routeTo(tab, params) {
  const payload = {};
  // What the app was shown there. The page checks that it's still that.
  if (typeof params.name === 'string') payload.name = params.name.slice(0, 400);
  if (typeof params.context === 'string') payload.context = params.context.slice(0, 400);
  const ref = elementRef(params);
  const route = subframeRoutes.get(`${tab.id}:${ref.docId}:${ref.id}`);
  if (!route) return { frameId: 0, payload: { ...payload, ...ref } };
  return { frameId: route.frameId, payload: { ...payload, id: route.innerId, docId: route.innerDocId }, hostId: route.hostId, hostDoc: ref.docId };
}

async function actOn(tab, method, params) {
  const route = !['scroll', 'inspect', 'press'].includes(method) || params.id !== undefined ? routeTo(tab, params) : { frameId: 0, payload: {} };
  const payload = { ...route.payload, cmd: method };
  const targetFrameId = route.frameId;
  switch (method) {
    case 'click':
      payload.count = clampInt(params.count, 1, 2, 1);
      payload.button = params.button === 'right' ? 'right' : 'left';
      payload.leave = params.leave === true;
      if (payload.leave) await more.mayLeave(tab, params);
      break;
    case 'type':
      if (typeof params.text !== 'string') throw new BridgeError('bad_request', 'text must be a string.');
      if (params.text.length > 100000) throw new BridgeError('bad_request', 'That text is too long.');
      payload.text = params.text;
      payload.replace = params.replace !== false;
      break;
    case 'select':
      if (typeof params.option !== 'string') throw new BridgeError('bad_request', 'option must be a string.');
      payload.option = params.option.slice(0, 400);
      break;
    case 'press':
      if (typeof params.key !== 'string' || params.key.length > 20) throw new BridgeError('bad_request', 'key must be a key name.');
      payload.key = params.key;
      payload.focused = params.focused === true;
      break;
    case 'inspect':
      if (params.dialog === true) payload.dialog = true;
      break;
    case 'scroll':
      payload.dx = clampNumber(params.dx, -100000, 100000, 0);
      payload.dy = clampNumber(params.dy, -100000, 100000, 0);
      if (params.x !== undefined && params.y !== undefined) {
        payload.x = clampNumber(params.x, -100000, 100000, 0);
        payload.y = clampNumber(params.y, -100000, 100000, 0);
      }
      break;
    default:
      break;
  }
  let result;
  try {
    // The page took no notice of the last try, so this one is a real click.
    if (method === 'click' && params.real === true) throw new BridgeError('unsupported');
    result = await toPage(tab.id, payload, 5000, targetFrameId);
  } catch (err) {
    // The page only accepts a real click or real keys here, and nothing has been done yet.
    if (err.code !== 'unsupported' || !(method === 'click' || method === 'type' && targetFrameId === 0)) throw err;
    if (method === 'type') {
      // The first try put the cursor there and chose the old text.
      if ((await toPage(tab.id, { cmd: 'secretFocus' }, 1500)).secret) throw new BridgeError('password_field', 'Skybreak does not type passwords.');
      await pageDebugger.write(tab.id, payload.text);
      return { mutated: true, length: payload.text.length, real: true };
    }
    // Attaching can resize the page. Hover can also move or replace the button.
    // Check its id, name, enabled state and hit point again before pressing.
    await pageDebugger.which(tab.id);
    const point = await more.spot(tab, route);
    await pageDebugger.move(tab.id, point, { force: true });
    const now = await more.spot(tab, route);
    if (point[0] !== now[0] || point[1] !== now[1]) throw new BridgeError('stale_element', 'The control moved before the click.');
    await pageDebugger.click(tab.id, now, { ...payload, there: true });
    const seen = await toPage(tab.id, { cmd: 'settle', early: true, quietMs: 50, busyMs: 100, timeoutMs: 200 }, 1000, targetFrameId).catch(() => null);
    return seen ? { real: true } : { real: true, mutated: true };
  }
  if (method === 'click' && result && result.openURL) {
    // The page has already handled the click, so a failure here must not read as "not clicked".
    try {
      const url = safeNavigationURL(result.openURL);
      const opened = await chrome.tabs.create({ url, windowId: tab.windowId, index: tab.index + 1, openerTabId: tab.id, active: true });
      result.openedTabId = opened.id;
    } catch (err) {
      throw new BridgeError('internal', `The click worked, but its new tab did not open: ${String(err && err.message || err)}`);
    }
  }
  return result;
}

const pageDebugger = new PageDebugger();

/** A tab the debugger may touch: never a bank, a password manager or a page Chrome keeps for itself. */
async function debugTab(params) {
  const { tab } = await targetTab(params);
  checkPage(tab);
  return tab;
}

// Sign-ins and saved secrets are not a script's business, not even to look at.
const OFF_LIMITS = /\bcookie\b|cookieStore|localStorage|sessionStorage|indexedDB|\bcredentials?\b|passw|serviceWorker/i;

async function evaluate(params) {
  if (typeof params.code !== 'string' || !params.code.trim() || params.code.length > 50000) throw new BridgeError('bad_request', 'code must be a script.');
  if (OFF_LIMITS.test(params.code)) throw new BridgeError('password_field', 'Scripts never touch passwords, cookies or saved data.');
  const tab = await debugTab(params);
  // A script can hide what it read in any shape, so none runs while a password or card field is filled in.
  const noSecrets = async () => {
    const { filled, docId } = await toPage(tab.id, { cmd: 'secrets' }, 1500);
    if (filled) throw new BridgeError('password_field', 'No scripts while a password or card number is filled in.');
    return docId;
  };
  const docId = await noSecrets();
  if (params.docId !== undefined && params.docId !== docId) throw new BridgeError('stale_element', 'The page changed since it was read.');
  const answer = await pageDebugger.evaluate(tab.id, params);
  try {
    if (answer.value || answer.error) await noSecrets();
  } catch (err) {
    // The script is done, and its page left right after. What it read there can't be checked any more, so that stays here.
    if (err.code === 'navigated' && params.readOnly !== true) return { tabId: tab.id, left: true };
    throw err;
  }
  return { tabId: tab.id, ...answer };
}

/** Goes up when everything has to end at once. */
let watchEnds = 0;
const watching = new Set();

/** One stretch of a watch: see lib/watch.js. */
async function watchPage(params) {
  if (typeof params.code === 'string' && OFF_LIMITS.test(params.code)) throw new BridgeError('password_field', 'Scripts never touch passwords, cookies or saved data.');
  const mine = watchEnds;
  const tab = await debugTab(params);
  const host = new URL(tab.url).host;
  // Between two stretches the tab may have gone somewhere else, and nothing it remembers goes along.
  if (typeof params.host === 'string' && params.host !== host) return { tabId: tab.id, acted: 0, moved: true };
  // No script runs while a password or card field is filled in.
  let doc = null;
  const noSecrets = async () => {
    const { filled, docId } = await toPage(tab.id, { cmd: 'secrets' }, 1500);
    if (filled) throw new BridgeError('password_field', 'No scripts while a password or card number is filled in.');
    doc = docId;
  };
  try { await noSecrets(); } catch (err) {
    // The page is on its way to the next one. The app asks again, with everything it had.
    if (err.code !== 'navigated' && err.code !== 'timeout') throw err;
    await new Promise((r) => setTimeout(r, 30));
    return { tabId: tab.id, acted: 0, memory: params.memory, sign: params.sign };
  }
  const id = tab.id;
  const current = () => pageDebugger.which(id).catch(() => null);
  let origin = current();
  // Waits for the next page when one is coming, and no longer.
  const arrive = async (before, patience) => {
    const started = performance.now();
    for (;;) {
      await new Promise((r) => setTimeout(r, 10));
      const now = await current();
      if (now !== null && now !== before) { origin = Promise.resolve(now); return; }
      const waited = performance.now() - started;
      if (mine !== watchEnds || waited > 15000 || waited > patience && (await chrome.tabs.get(id)).status !== 'loading') return;
    }
  };
  const job = watch({
    host,
    live: () => mine === watchEnds,
    look: (expression) => pageDebugger.look(id, expression),
    under: async (wish) => {
      const thing = await toPage(id, { cmd: 'under', ...wish }, 1500);
      if (thing.docId !== doc) await noSecrets();
      return thing;
    },
    aim: async (at) => {
      await pageDebugger.move(id, at);
      return (await toPage(id, { cmd: 'still', at }, 1500)).still;
    },
    click: (at) => pageDebugger.click(id, at, { there: true }),
    fill: async (where, text) => {
      try {
        await toPage(id, { cmd: 'fill', ...where, text }, 3000);
      } catch (err) {
        // An editor that only takes real keys. Nothing has been written yet.
        if (err.code !== 'unsupported') throw err;
        await pageDebugger.click(id, where.spots[0]);
        if ((await toPage(id, { cmd: 'chooseAll' }, 1500)).secret) throw new BridgeError('password_field', 'Skybreak does not type passwords.');
        await (text ? pageDebugger.write(id, text) : pageDebugger.press(id, 'backspace'));
      }
    },
    keys: async (text) => {
      if ((await toPage(id, { cmd: 'secretFocus' }, 1500)).secret) throw new BridgeError('password_field', 'Skybreak does not type passwords.');
      await pageDebugger.keys(id, text);
    },
    press: (key) => pageDebugger.press(id, key),
    scroll: (dy, over) => pageDebugger.wheel(id, dy, over),
    open: async (url) => {
      const before = await pageDebugger.which(id);
      await chrome.tabs.update(id, { url: safeNavigationURL(url) });
      await arrive(before, 500);
    },
    arrive: async () => arrive(await origin, 30),
    reveal: (dy) => pageDebugger.wheel(id, dy)
  }, params);
  watching.add(job);
  try {
    const answer = await job;
    if (answer.done) await noSecrets();
    return { tabId: id, ...answer };
  } finally { watching.delete(job); }
}

/** Ends everything that is still going on in a page, and lets go of it. */
async function letGo() {
  watchEnds += 1;
  await Promise.race([more.endGuides(), new Promise((r) => setTimeout(r, 300))]);
  // A click that has begun ends first, so that no page is left with a button held down.
  await Promise.race([Promise.allSettled([...watching, pageDebugger.endScripts()]), new Promise((r) => setTimeout(r, 300))]);
  await pageDebugger.releaseAll();
  return {};
}

/** Real keys, for pages that draw their own text. They go where the page's cursor is. */
async function realKeys(params) {
  const tab = await debugTab(params);
  // Never into a password or card field.
  if ((await toPage(tab.id, { cmd: 'secretFocus' }, 1500)).secret) throw new BridgeError('password_field', 'Skybreak does not type passwords.');
  if (typeof params.text === 'string' && params.text) await pageDebugger.write(tab.id, params.text.slice(0, 100000));
  if (typeof params.key === 'string') await pageDebugger.press(tab.id, params.key);
  return { tabId: tab.id };
}

/** How the page is built, for whoever writes a script for it. */
async function outline(params) {
  const { tab } = await targetTab(params);
  checkPage(tab);
  return toPage(tab.id, { cmd: 'outline', maxChars: clampInt(params.maxChars, 500, 12000, 5000) }, 2000);
}

/** Finds where pasted things go. The app puts them on the clipboard after that, so it isn't touched when there is no place. */
async function pasteSpot(params) {
  const tab = await debugTab(params);
  return { tabId: tab.id, ...await toPage(tab.id, { cmd: 'pasteSpot', docId: params.docId }, 2000) };
}

/** Pastes what the app put on the clipboard, waits until it is there, and counts it. */
async function paste(params) {
  const mine = watchEnds;
  const tab = await debugTab(params);
  if ((await toPage(tab.id, { cmd: 'secretFocus', paste: true, docId: params.docId }, 1500)).secret) throw new BridgeError('password_field', 'Skybreak does not paste into passwords.');
  if (mine !== watchEnds) throw new BridgeError('stale_element', 'The paste was stopped.');
  await pageDebugger.command(tab.id, 'paste');
  const started = performance.now(), ends = Array.isArray(params.ends) ? params.ends.map(String).slice(0, 2) : [];
  let seen = {}, length = -1, quiet = 0;
  // A big table takes a while to appear. Done when all of it is there, or when nothing comes any more.
  while (mine === watchEnds && performance.now() - started < 15000) {
    seen = await toPage(tab.id, { cmd: 'pasted', ends }, 10000);
    if (seen.unseen) break;
    if (seen.changed && seen.ends) break;
    quiet = seen.length === length ? quiet + 1 : 0;
    length = seen.length;
    if (quiet > (seen.changed ? 12 : 25)) break;
    await new Promise((r) => setTimeout(r, 60));
  }
  return { tabId: tab.id, ...seen };
}

/** Everything on a page that draws its own text goes to the clipboard, the way a hand would copy it. The app reads it from there. */
async function copyAll(params) {
  const tab = await debugTab(params);
  if ((await toPage(tab.id, { cmd: 'secretFocus' }, 1500)).secret) throw new BridgeError('password_field', 'Skybreak does not copy passwords.');
  await pageDebugger.command(tab.id, 'all');
  await pageDebugger.command(tab.id, 'copy');
  return { tabId: tab.id };
}

const more = new More({
  target: targetTab,
  check: checkPage,
  own: (tab) => { if (tab.incognito && !status.incognitoAllowed) throw new BridgeError('incognito', 'Skybreak does not use private windows.'); },
  page: toPage,
  route: routeTo,
  debug: pageDebugger,
  hosts: () => extraSensitiveHosts
});

const tabSet = new TabSet({
  focusedWindow: workWindow,
  extraHosts: () => extraSensitiveHosts,
  incognitoAllowed: () => status.incognitoAllowed,
  readPage: (tabId, maxChars) => toPage(tabId, { cmd: 'readText', maxChars }, 2500),
  letLeave: (tab) => more.mayLeave(tab, { leave: true })
});

async function switchTab(params) {
  if (params.tabId === undefined) throw new BridgeError('bad_request', 'tabId is needed.');
  const { tab } = await targetTab(params);
  if (tab.incognito && !status.incognitoAllowed) throw new BridgeError('incognito', 'Skybreak does not use private windows.');
  await chrome.tabs.update(tab.id, { active: true });
  // A window in the Dock shows nothing, whichever tab is in front in it.
  const win = await chrome.windows.get(tab.windowId).catch(() => null);
  await chrome.windows.update(tab.windowId, win && win.state === 'minimized' ? { state: 'normal', focused: true } : { focused: true }).catch(() => {});
  return { tabId: tab.id };
}

async function closeTab(params) {
  const { tab } = await targetTab(params);
  if (tab.incognito && !status.incognitoAllowed) throw new BridgeError('incognito', 'Skybreak does not use private windows.');
  await chrome.tabs.remove(tab.id);
  return { tabId: tab.id };
}

/** Goes back or forward and says so only when the address changed. */
async function moveInHistory(params, direction) {
  const { tab } = await targetTab(params);
  await more.mayLeave(tab, params);
  const before = tab.url;
  try {
    await (direction < 0 ? chrome.tabs.goBack(tab.id) : chrome.tabs.goForward(tab.id));
  } catch (_) {
    throw new BridgeError('not_found', direction < 0 ? 'There is no page to go back to.' : 'There is no page to go forward to.');
  }
  for (let i = 0; i < 40; i++) {
    const now = await chrome.tabs.get(tab.id).catch(() => null);
    // On its way is enough. Whoever reads the page next waits for it.
    if (now && (now.pendingUrl || now.url !== before)) return { tabId: tab.id, mutated: true, leaving: true };
    await new Promise((r) => setTimeout(r, 25));
  }
  return { tabId: tab.id, mutated: false };
}

async function readText(params) {
  const { tab } = await targetTab(params);
  checkPage(tab);
  const maxChars = clampInt(params.maxChars, 200, 200000, 8000);
  return toPage(tab.id, { cmd: 'readText', maxChars }, 5000);
}

/** Polls until the tab has loaded (`tabs.onUpdated` can miss the change). True when it did within `ms`. */
async function waitForTabComplete(tabId, ms) {
  const deadline = Date.now() + Math.max(0, ms);
  for (;;) {
    const tab = await chrome.tabs.get(tabId).catch(() => null);
    if (!tab) return false;
    if (tab.status === 'complete') return true;
    if (Date.now() >= deadline) return false;
    await new Promise((r) => setTimeout(r, 50));
  }
}

/**
 * Load complete plus a quiet moment with no new page structure (or `busyMs` of constant change).
 * With `early`, it doesn't wait for pictures and trackers: the new page is there and its text can be read.
 */
async function waitSettled(params) {
  const timeoutMs = clampInt(params.timeoutMs, 100, 15000, 4000);
  const quietMs = clampInt(params.quietMs, 50, 3000, 300);
  const busyMs = clampInt(params.busyMs, 50, 10000, 1500);
  const early = params.early === true;
  const started = Date.now();
  const left = () => timeoutMs - (Date.now() - started);
  let { tab } = await targetTab(params);
  const tabId = tab.id;
  while (left() > 0) {
    tab = await chrome.tabs.get(tabId).catch(() => null);
    if (!tab) throw new BridgeError('no_tab', 'That tab is closed.');
    if (leaveQuestions.has(tabId)) throw PAGE_ASKS();
    if (early && tab.pendingUrl) {
      // Still the old page, or none. The new one is on its way.
      await new Promise((r) => setTimeout(r, 15));
      continue;
    }
    checkPage(tab);
    if (!early && tab.status !== 'complete') {
      await waitForTabComplete(tabId, left());
      continue;
    }
    try {
      const result = await toPage(tabId, { cmd: 'settle', early, quietMs, busyMs, timeoutMs: Math.max(100, left()) }, left() + 1000);
      return { ...result, waitedMs: Date.now() - started, tabId };
    } catch (err) {
      if (err.code === 'navigated' || err.code === 'internal') continue;
      throw err;
    }
  }
  return { settled: false, waitedMs: Date.now() - started, tabId };
}

async function navigate(params) {
  const url = safeNavigationURL(params.url);
  const { tab } = await targetTab(params);
  await chrome.tabs.update(tab.id, { url });
  return { tabId: tab.id };
}

/**
 * Opens a link: with `reuseHost`, an open tab on the same site is brought forward (and sent to the link
 * unless it is the site's front page and `keepPathIfRoot` is set); otherwise a new tab in the last
 * focused window, or in the window of `tabId`. With `newWindow`, in a window of its own.
 */
async function openTab(params) {
  const url = safeNavigationURL(params.url);
  const active = params.active !== false;
  if (params.newWindow) {
    const own = await chrome.windows.create({ url, focused: true });
    return { tabId: own.tabs[0].id, reused: false, navigated: true };
  }
  if (params.reuseHost) {
    const host = bareHost(url);
    const tabs = await chrome.tabs.query({ windowType: 'normal' });
    const focused = await workWindow(params).catch(() => null);
    const sameSite = tabs.filter((t) => t.url && bareHost(t.url) === host && !t.incognito);
    sameSite.sort((a, b) => {
      const aw = focused && a.windowId === focused.id ? 0 : 1;
      const bw = focused && b.windowId === focused.id ? 0 : 1;
      if (aw !== bw) return aw - bw;
      return (b.lastAccessed || 0) - (a.lastAccessed || 0);
    });
    const match = sameSite[0];
    if (match) {
      const keep = params.keepPathIfRoot !== false && isRootURL(url);
      const navigated = !keep && match.url !== url;
      await chrome.tabs.update(match.id, navigated ? { url, active: true } : { active: true });
      if (params.focusWindow !== false) await chrome.windows.update(match.windowId, { focused: true }).catch(() => {});
      return { tabId: match.id, reused: true, navigated };
    }
  }
  const win = await workWindow(params).catch(() => null);
  const created = await chrome.tabs.create(win ? { url, active, windowId: win.id } : { url, active });
  return { tabId: created.id, reused: false, navigated: true };
}

/** Searches the web with the engine the owner chose: in the tab in front when it is empty, otherwise in a new one. */
async function search(params) {
  const text = typeof params.text === 'string' ? params.text.trim().slice(0, 200) : '';
  if (!text) throw new BridgeError('bad_request', 'There is nothing to search for.');
  const win = await workWindow(params).catch(() => null);
  const [front] = win ? await chrome.tabs.query({ active: true, windowId: win.id }) : [];
  const empty = front && !front.incognito && /^(about:blank|[a-z-]+:\/\/(newtab|new-tab-page)\b.*)?$/.test(front.pendingUrl || front.url || '');
  const tab = empty ? front : await chrome.tabs.create(win && !win.incognito ? { active: true, windowId: win.id } : { active: true });
  await chrome.search.query({ text, tabId: tab.id });
  return { tabId: tab.id, reused: Boolean(empty), navigated: true };
}

/** Where the owner usually goes for this name, out of the browser's own history. Only that one address is told. */
async function visited(params) {
  const name = typeof params.name === 'string' ? params.name.slice(0, 80) : '';
  const searches = searchesFor(name);
  if (!searches.length) throw new BridgeError('bad_request', 'There is no name.');
  if (!chrome.history) return {};
  const startTime = Date.now() - VISITED_DAYS * 86400000;
  const found = await Promise.all(searches.map((text) => chrome.history.search({ text, startTime, maxResults: 1000 })));
  const url = usualPlace(name, found.flat(), Date.now(), extraSensitiveHosts);
  return url ? { url } : {};
}

async function handle(msg) {
  const { method, params } = parseRequest(msg);
  switch (method) {
    case 'hello':
      return hello(params);
    case 'state':
      return state(params);
    case 'snapshot':
      return snapshot(params);
    case 'pageChange': {
      const { tab } = await targetTab(params);
      checkPage(tab);
      const prior = lastSent.get(tab.id);
      if (!prior || params.since?.seq !== prior.seq || params.docId !== prior.docId) return { changed: true };
      return toPage(tab.id, { cmd: 'pageChange', docId: params.docId, waitMs: clampInt(params.waitMs, 0, 500, 0) }, 1000, 0);
    }
    case 'click':
    case 'type':
    case 'select':
    case 'focus':
    case 'scroll':
    case 'inspect':
    case 'hover':
    case 'press':
      return act(method, params);
    case 'tabs':
      return tabSet.list();
    case 'closeTabs':
      return tabSet.close(params);
    case 'openTabs':
      return tabSet.open(params);
    case 'setTabs':
      return tabSet.change(params);
    case 'readTabs':
      return tabSet.read(params);
    case 'evaluate':
      return evaluate(params);
    case 'watch':
      return watchPage(params);
    case 'pasteSpot':
      return pasteSpot(params);
    case 'paste':
      return paste(params);
    case 'copyAll':
      return copyAll(params);
    case 'outline':
      return outline(params);
    case 'realKeys':
      return realKeys(params);
    case 'picture':
    case 'guide':
    case 'filePart':
    case 'upload':
    case 'drag':
    case 'reloadTab':
    case 'zoom':
    case 'moveTab':
    case 'media':
    case 'keys':
    case 'pdf':
      return more[method](params);
    case 'letGo':
      return letGo();
    case 'unsavedTabs':
      return tabSet.unsaved(params);
    case 'switchTab':
      return switchTab(params);
    case 'closeTab':
      return closeTab(params);
    case 'back':
      return moveInHistory(params, -1);
    case 'forward':
      return moveInHistory(params, 1);
    case 'reload':
      // After an update of the app, load the new files it put in place.
      setTimeout(() => chrome.runtime.reload(), 100);
      return {};
    case 'readText':
      return readText(params);
    case 'waitSettled':
      return waitSettled(params);
    case 'navigate':
      return navigate(params);
    case 'openTab':
      return openTab(params);
    case 'search':
      return search(params);
    case 'visited':
      return visited(params);
    default:
      throw new BridgeError('unknown_method', `Unknown method: ${method}`);
  }
}

// ---------------------------------------------------------------- what a page says by itself

chrome.runtime.onMessage.addListener((msg, sender) => {
  if (!msg || sender.id !== chrome.runtime.id || !sender.tab) return false;
  if (msg.type === 'guided') more.guided(sender.tab.id);
  if (msg.type === 'leaveQuestion') {
    leaveQuestions.set(sender.tab.id, Date.now());
    for (const stop of waitingForPage) if (stop.tabId === sender.tab.id) stop();
  }
  return false;
});

// ---------------------------------------------------------------- popup

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || msg.type !== 'popupStatus' || sender.id !== chrome.runtime.id || sender.tab) return false;
  (async () => {
    let page = 'unknown';
    try {
      const { tab } = await targetTab({});
      checkPage(tab);
      page = 'ok';
    } catch (err) {
      page = err.code || 'internal';
    }
    sendResponse({
      connected: !!status.port && status.skybreakConnected,
      hostRunning: !!status.port,
      hostMissing: status.hostMissing,
      page
    });
  })();
  return true;
});
