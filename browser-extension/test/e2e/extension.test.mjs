// node --test browser-extension/test/e2e/extension.test.mjs
// The real extension in a real Chromium, on made-up pages.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { extensionID, start } from './harness.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });

const go = (name) => t.page.goto(`${t.base}/${name}`);
const read = (extra = {}) => t.app.ask('snapshot', { maxElements: 200, textChars: 4000, ...extra });
const status = () => t.page.textContent('#status');
const named = (snap, name, role) => {
  const el = snap.elements.find((e) => e.name === name && (!role || e.role === role));
  assert.ok(el, `${name} is listed among: ${snap.elements.map((e) => e.name).join(', ')}`);
  return { tabId: snap.tab.id, id: el.id, docId: snap.docId };
};
const fails = async (promise, code) => assert.equal(await promise.then(() => 'worked', (e) => e.code), code);

test('connects with its own id', () => {
  assert.equal(t.app.hello.extension.id, extensionID());
  assert.equal(t.app.hello.protocol, 1);
});

test('wakes for a cue and remembers edits made while deciding', async () => {
  await go('turns.html');
  const changed = (s, waitMs = 0) => t.app.ask('pageChange', {
    tabId: s.tab.id, docId: s.docId, since: { docId: s.docId, seq: s.seq }, waitMs
  });
  const first = await read();
  assert.deepEqual(await changed(first), { changed: true });
  const ready = await read();
  assert.deepEqual(await changed(ready, 20), { changed: false });
  const wake = changed(ready, 500);
  await t.page.evaluate(() => { setTimeout(() => { document.querySelector('p').textContent = 'Your turn'; }, 50); });
  assert.deepEqual(await wake, { changed: true });
  const next = await read();
  assert.match(next.text, /Your turn/);
  assert.deepEqual(await changed(ready), { changed: true }, 'old snapshot');
  assert.deepEqual(await changed(next), { changed: false });
  await t.page.evaluate(() => { document.querySelector('button').disabled = true; });
  assert.deepEqual(await changed(next), { changed: true });
  assert.deepEqual(await changed(await read()), { changed: false });
});

test('clicks a named button and says the page changed', async () => {
  await go('index.html');
  const snap = await read();
  const result = await t.app.ask('click', named(snap, 'Say hello'));
  assert.equal(result.mutated, true);
  assert.match(await status(), /^hello clicked/);
  assert.match(snap.text, /Skybreak test page/);
});

test('refuses covered, disabled and old elements', async () => {
  await go('index.html');
  const snap = await read();
  assert.ok(!snap.elements.some((e) => e.name === 'Covered'));
  await fails(t.app.ask('click', named(snap, "Can't press")), 'disabled');
  const old = named(snap, 'Say hello');
  await go('second.html');
  await fails(t.app.ask('click', old), 'stale_element');
});

test('searches a shop and opens the second result, with no screenshot', async () => {
  await go('shop.html');
  let snap = await read();
  const box = named(snap, 'Search the shop', 'searchbox');
  assert.equal(snap.elements.find((e) => e.id === box.id).form, 'search');
  await t.app.ask('type', { ...box, text: 'kettle' });
  await t.app.ask('press', { tabId: snap.tab.id, key: 'Enter' }).catch((e) => assert.equal(e.code, 'navigated'));
  await t.page.waitForFunction(() => document.getElementById('title').textContent === 'Results for kettle');
  await t.app.ask('waitSettled', { timeoutMs: 3000, quietMs: 100 });
  snap = await read();
  const links = snap.elements.filter((e) => /kettle/i.test(e.name) && e.role === 'link');
  assert.deepEqual(links.map((e) => e.name), ['Blue kettle', 'Red kettle', 'Travel kettle']);
  await t.app.ask('click', { tabId: snap.tab.id, id: links[1].id, docId: snap.docId }).catch((e) => assert.equal(e.code, 'navigated'));
  await t.page.waitForFunction(() => document.title === 'Red kettle');
});

test('fills a four-field form and marks what would send it', async () => {
  await go('form.html');
  const snap = await read();
  await t.app.ask('type', { ...named(snap, 'First name'), text: 'Robin' });
  await t.app.ask('type', { ...named(snap, 'Last name'), text: 'Example' });
  await t.app.ask('type', { ...named(snap, 'Email'), text: 'robin@example.com' });
  await t.app.ask('select', { ...named(snap, 'Session'), option: 'evening' });
  const values = await t.page.evaluate(() => Object.fromEntries(new FormData(document.getElementById('f'))));
  assert.deepEqual(values, { first: 'Robin', last: 'Example', email: 'robin@example.com', session: 'Evening' });
  assert.equal(await status(), 'Not sent');
  const send = snap.elements.find((e) => e.name === 'Send' && e.role === 'button');
  assert.equal(send.submits, true);
  assert.equal(send.form, 'form');
});

test('never lists, reads or fills card and code fields', async () => {
  await go('pay.html');
  const snap = await read();
  const all = JSON.stringify(snap);
  for (const secret of ['4242', '11/31', '889911']) assert.ok(!all.includes(secret), secret);
  assert.deepEqual(snap.elements.map((e) => e.name), ['Name for the parcel', 'Continue']);
  assert.match(snap.text, /\[card number\]/);
  assert.equal(snap.secureRects.length, 3);
  await t.page.focus('#cc');
  await fails(t.app.ask('press', { tabId: snap.tab.id, key: 'Enter' }), 'password_field');
});

test('sends only what changed', async () => {
  await go('mail.html');
  const first = await read();
  const fullSize = t.app.lastSize;
  const same = await read({ since: { docId: first.docId, seq: first.seq } });
  assert.equal(same.delta, true);
  assert.deepEqual([same.elements, same.removed, same.text], [[], [], undefined]);
  assert.ok(t.app.lastSize < fullSize * 0.6, `${t.app.lastSize} of ${fullSize} bytes`);
  await t.page.evaluate(() => { document.querySelector('.row').textContent = 'Print Shop: changed'; });
  const next = await read({ since: { docId: same.docId, seq: same.seq } });
  assert.deepEqual(next.elements.map((e) => e.name), ['Print Shop: changed']);
  const stale = await read({ since: { docId: first.docId, seq: first.seq } });
  assert.equal(stale.delta, undefined, 'an older read gets the whole page');
});

test('waits for a page that answers late, and writes a reply without sending', async () => {
  await go('mail.html');
  let snap = await read();
  const opened = await t.app.ask('click', named(snap, 'Print Shop: Your poster is ready'));
  assert.equal(opened.mutated, true);
  snap = await read();
  assert.match(snap.text, /The total is 18\.20/);
  await t.app.ask('click', named(snap, 'Reply'));
  snap = await read();
  await t.app.ask('type', { ...named(snap, 'Reply text'), text: 'Thank you, I will come by.' });
  assert.equal(await t.page.innerText('[contenteditable]'), 'Thank you, I will come by.');
  assert.equal(await status(), 'idle');
});

test('hover opens a menu', async () => {
  await go('mail.html');
  const snap = await read();
  assert.ok(!snap.elements.some((e) => e.name === 'Delete all'));
  await t.app.ask('hover', named(snap, 'More'));
  named(await read(), 'Delete all');
});

test('keys: Escape, Tab, Page Down and Enter do what a person expects', async () => {
  await go('index.html');
  const { tab } = await read();
  assert.equal((await t.app.ask('press', { tabId: tab.id, key: 'PageDown' })).mutated, true);
  assert.ok(await t.page.evaluate(() => scrollY) > 300);
  await t.page.evaluate(() => scrollTo(0, 0));
  await t.page.focus('#hello-button');
  await t.app.ask('press', { tabId: tab.id, key: 'Enter' });
  assert.match(await status(), /^hello clicked/);
  await t.app.ask('press', { tabId: tab.id, key: 'Tab' });
  assert.equal(await t.page.evaluate(() => document.activeElement.id), 'same-tab-link');
  await t.page.evaluate(() => { const d = document.createElement('dialog'); d.textContent = 'Hi'; document.body.append(d); d.showModal(); });
  await t.app.ask('press', { tabId: tab.id, key: 'Escape' });
  assert.equal(await t.page.evaluate(() => document.querySelector('dialog').open), false);
  await fails(t.app.ask('press', { tabId: tab.id, key: 'F5' }), 'unsupported');
});

test('scrolls to the bottom and back', async () => {
  await go('index.html');
  const { tab } = await read();
  assert.equal((await t.app.ask('scroll', { tabId: tab.id, dx: 0, dy: 100000 })).moved, true);
  named(await read(), 'Bottom button');
  assert.equal((await t.app.ask('scroll', { tabId: tab.id, dx: 0, dy: 100000 })).moved, false);
});

test('back, forward and tabs', async () => {
  await go('index.html');
  await go('second.html');
  assert.equal((await t.app.ask('back')).mutated, true);
  await t.page.waitForFunction(() => document.title === 'Skybreak extension test page');
  assert.equal((await t.app.ask('forward')).mutated, true);
  const other = await t.context.newPage();
  await other.goto(`${t.base}/mail.html`);
  const { tabs } = await t.app.ask('tabs');
  assert.deepEqual(tabs.map((x) => x.title).sort(), ['Inbox, made-up mail', 'Second page']);
  const mail = tabs.find((x) => x.title.startsWith('Inbox'));
  await t.app.ask('switchTab', { tabId: tabs.find((x) => x !== mail).id });
  assert.equal((await read()).title, 'Second page');
  await t.app.ask('closeTab', { tabId: mail.id });
  assert.equal((await t.app.ask('tabs')).tabs.length, 1);
  await fails(t.app.ask('switchTab', { tabId: mail.id }), 'no_tab');
});

test('hits the right button on a page that keeps moving', async () => {
  await go('moving.html');
  const snap = await read();
  const keep = named(snap, 'Keep');
  for (let i = 0; i < 100; i++) await t.app.ask('click', keep);
  assert.equal(await status(), '100 right, 0 wrong');
});

test('leaves banks alone', async () => {
  await t.context.route('https://www.paypal.com/**', (r) => r.fulfill({ contentType: 'text/html', body: '<title>Bank</title><button>Pay</button>' }));
  await t.page.goto('https://www.paypal.com/home');
  await fails(read(), 'sensitive_site');
  await fails(t.app.ask('press', { key: 'Enter' }), 'sensitive_site');
});

test('a page that is still loading says so, however it shows that', async () => {
  await go('loading.html');
  assert.equal((await read()).busy, false);
  const ways = await t.page.evaluate(() => [...document.querySelectorAll('[data-is]')].map((e) => e.dataset.is));
  assert.equal(ways.length, 10);
  for (const way of ways) {
    await t.page.evaluate((is) => { for (const el of document.querySelectorAll('[data-is]')) el.hidden = el.dataset.is !== is; }, way);
    assert.equal((await read()).busy, !way.startsWith('not: '), way);
  }
});

test('a page that is mostly painted says so, whatever site it is', async () => {
  await go('drawing.html');
  assert.equal((await read()).drawn, true);
  await t.page.evaluate(() => { document.querySelector('canvas').style.height = '120px'; });
  assert.equal((await read()).drawn, false, 'one small chart is not a drawing app');
  await t.page.evaluate(() => { Object.assign(document.querySelector('canvas').style, { height: '100vh', zIndex: '-1' }); });
  assert.equal((await read()).drawn, false, 'decoration behind the page doesn\'t count');
  await go('shop.html');
  assert.equal((await read()).drawn, false);
});
