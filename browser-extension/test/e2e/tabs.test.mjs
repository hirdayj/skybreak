// node --test browser-extension/test/e2e/tabs.test.mjs
// Many tabs in one go, in a real Chromium, on made-up pages. The page in front never stops changing.
import assert from 'node:assert/strict';
import { after, before, beforeEach, test } from 'node:test';
import { start } from './harness.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });

const list = async () => (await t.app.ask('tabs')).tabs;
async function openMany(count, name = 'second.html') {
  await t.app.ask('openTabs', { tabs: Array.from({ length: count }, (_, i) => ({ url: `${t.base}/${name}?n=${i}` })) });
  // Wait until each has its address, so that "bring them back" has something to go by.
  for (;;) {
    const tabs = await list();
    if (tabs.filter((x) => x.url.includes('?n=') && x.status === 'complete').length >= count) return tabs;
    await new Promise((r) => setTimeout(r, 50));
  }
}
beforeEach(async () => {
  const others = (await list()).filter((x) => !x.active).map((x) => x.id);
  if (others.length) await t.app.ask('closeTabs', { tabIds: others });
  await t.page.goto(`${t.base}/moving.html`);
});

test('twenty tabs close at once, the one in front stays, and they come back', async (c) => {
  const before = await openMany(20);
  const front = before.find((x) => x.active);
  assert.equal(front.title, 'Moving page');
  const others = before.filter((x) => !x.active).map((x) => x.id);
  let start = performance.now();
  const result = await t.app.ask('closeTabs', { tabIds: others });
  const closeMs = performance.now() - start;
  assert.equal(result.closed.length, 20);
  assert.deepEqual(result.stayed, []);
  assert.deepEqual((await list()).map((x) => x.id), [front.id]);
  start = performance.now();
  await t.app.ask('openTabs', { tabs: result.closed });
  const backMs = performance.now() - start;
  const now = await list();
  assert.deepEqual(now.map((x) => x.index), [...Array(21).keys()]);
  assert.equal(now.find((x) => x.active).id, front.id);
  c.diagnostic(`20 tabs closed in ${Math.round(closeMs)} ms, brought back in ${Math.round(backMs)} ms`);
  assert.ok(closeMs < 1000, `${closeMs} ms`);
});

test('a tab that closed by itself does not keep the others open', async () => {
  const ids = (await openMany(4)).filter((x) => !x.active).map((x) => x.id);
  await t.app.ask('closeTab', { tabId: ids[1] });
  const result = await t.app.ask('closeTabs', { tabIds: ids });
  assert.equal(result.closed.length, 3);
  assert.equal((await list()).length, 1);
});

test('says when each tab was last used, and which are pinned or muted', async () => {
  const ids = (await openMany(3)).filter((x) => !x.active).map((x) => x.id);
  await t.app.ask('setTabs', { tabIds: [ids[0]], change: 'pin' });
  await t.app.ask('setTabs', { tabIds: [ids[1]], change: 'mute' });
  let tabs = await list();
  assert.equal(tabs.find((x) => x.id === ids[0]).pinned, true);
  assert.equal(tabs.find((x) => x.id === ids[1]).muted, true);
  assert.ok(tabs.every((x) => typeof x.idleMs === 'number'));
  await t.app.ask('setTabs', { tabIds: [ids[1], ids[2]], change: 'group' });
  tabs = await list();
  assert.ok(tabs.find((x) => x.id === ids[1]).groupId >= 0);
  assert.equal(tabs.find((x) => x.id === ids[1]).groupId, tabs.find((x) => x.id === ids[2]).groupId);
  await t.app.ask('setTabs', { tabIds: [ids[1], ids[2]], change: 'ungroup' });
  await t.app.ask('setTabs', { tabIds: [ids[1], ids[2]], change: 'newWindow' });
  tabs = await list();
  assert.equal(new Set(tabs.map((x) => x.windowId)).size, 2);
  await t.app.ask('closeTabs', { tabIds: ids });
});

test('finds typed text before it is lost, and says when a page would not go', async () => {
  const draft = await t.context.newPage();
  await draft.goto(`${t.base}/draft.html`);
  const plain = await t.context.newPage();
  await plain.goto(`${t.base}/draft.html`);
  await plain.fill('#q', 'mugs');
  await draft.fill('#message', 'Dear made-up person');
  await t.page.bringToFront();
  const ids = (await list()).filter((x) => x.title.startsWith('A form')).map((x) => x.id);
  assert.equal(ids.length, 2);
  assert.equal((await t.app.ask('unsavedTabs', { tabIds: ids })).tabIds.length, 1);
  const result = await t.app.ask('closeTabs', { tabIds: ids });
  assert.equal(result.closed.length + result.stayed.length, 2);
});

test('reads several tabs at once', async () => {
  const ids = (await openMany(3)).filter((x) => !x.active).map((x) => x.id);
  const { pages } = await t.app.ask('readTabs', { tabIds: [...ids, 999999], maxChars: 1000 });
  assert.deepEqual(pages.map((x) => x.id), [...ids, 999999]);
  assert.ok(pages.slice(0, 3).every((x) => x.title === 'Second page' && x.text.length));
  assert.equal(pages[3].error, 'no_tab');
});

test('bank tabs are named as such, never read, and stay open', async () => {
  await t.context.route('https://www.paypal.com/**', (r) => r.fulfill({ contentType: 'text/html', body: '<title>Bank</title><p>Balance</p>' }));
  const bank = await t.context.newPage();
  await bank.goto('https://www.paypal.com/home');
  await t.page.bringToFront();
  const tab = (await list()).find((x) => x.sensitive);
  assert.ok(tab);
  assert.equal((await t.app.ask('readTabs', { tabIds: [tab.id] })).pages[0].error, 'sensitive_site');
  assert.deepEqual((await t.app.ask('closeTabs', { tabIds: [tab.id] })).closed, []);
  assert.equal((await t.app.ask('closeTabs', { tabIds: [tab.id], sensitive: true })).closed.length, 1);
});

test('a new page can be read before its pictures are there', async (c) => {
  const measure = async (early) => {
    const { tabId } = await t.app.ask('openTab', { url: `${t.base}/slow.html` });
    const start = performance.now();
    await t.app.ask('waitSettled', { tabId, early, quietMs: 100, timeoutMs: 6000 });
    const ms = Math.round(performance.now() - start);
    const { text } = await t.app.ask('readText', { tabId, maxChars: 500 });
    assert.match(text, /The text is here at once/);
    await t.app.ask('closeTabs', { tabIds: [tabId] });
    return ms;
  };
  const late = await measure(false);
  const early = await measure(true);
  c.diagnostic(`ready to read after ${early} ms, was ${late} ms`);
  assert.ok(early < 1000 && early < late, `${early} ms, ${late} ms`);
});

test('searches with the browser\'s own engine, in a new tab when a page is in front', async () => {
  const before = await list();
  const result = await t.app.ask('search', { text: 'blue mugs' });
  assert.equal(result.reused, false);
  const now = await list();
  assert.equal(now.length, before.length + 1);
  const tab = now.find((x) => x.id === result.tabId);
  assert.equal(tab.active, true);
  // There may be no network here, so only where it went counts.
  let went = [];
  for (let i = 0; i < 40 && !went.some((x) => /blue(\+|%20)mugs/.test(x)); i++) {
    went = [...t.page.context().pages().map((x) => x.url()), ...(await list()).map((x) => x.url)];
    await new Promise((r) => setTimeout(r, 50));
  }
  assert.ok(went.some((x) => /blue(\+|%20)mugs/.test(x)), JSON.stringify(went));
  await t.app.ask('closeTabs', { tabIds: [result.tabId] });
});

test('a site opens in a window of its own when that was asked for, also when it is open already', async () => {
  const [tab] = await openMany(1);
  const url = `${t.base}/form.html`;
  const { tabId, reused } = await t.app.ask('openTab', { url, newWindow: true });
  const own = (await list()).find((x) => x.id === tabId);
  assert.equal(reused, false);
  assert.notEqual(own.windowId, tab.windowId);
  assert.equal((await list()).filter((x) => x.windowId === own.windowId).length, 1);
  assert.equal((await t.app.ask('state')).tab.id, tabId);
  await t.app.ask('closeTabs', { tabIds: [tabId] });
});

test('what a job opens comes in the window it works in, not the one its owner is in', async () => {
  const tabs = await openMany(1);
  const job = tabs.find((x) => x.active), theirs = tabs.find((x) => !x.active);
  // They go on in a window of their own meanwhile. Without a screen, only a new window gets the focus.
  await t.app.ask('setTabs', { tabIds: [theirs.id], change: 'newWindow' });
  const windowOf = async (id) => (await list()).find((x) => x.id === id).windowId;
  const owner = await windowOf(theirs.id);
  assert.notEqual(owner, job.windowId);
  assert.equal((await t.app.ask('state')).tab.id, theirs.id);
  const beside = { tabId: job.id };
  const one = await t.app.ask('openTab', { url: `${t.base}/shop.html`, ...beside });
  const found = await t.app.ask('search', { text: 'blue mugs', ...beside });
  const more = await t.app.ask('openTabs', { tabs: [{ url: `${t.base}/form.html` }], ...beside });
  assert.deepEqual([await windowOf(one.tabId), await windowOf(found.tabId), await windowOf(more.tabIds[0])], [job.windowId, job.windowId, job.windowId]);
  // Without a page of its own, or when that one is closed: where they are.
  for (const params of [{}, { tabId: 999999 }]) {
    const { tabId } = await t.app.ask('openTab', { url: `${t.base}/form.html`, ...params });
    assert.equal(await windowOf(tabId), owner);
  }
});
