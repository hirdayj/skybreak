// node --test browser-extension/test/e2e/debug.test.mjs
// Scripts, real keys and pictures through Chrome's debugger connection, on made-up pages.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';

let t;
/** Nothing runs while a password is filled in, so most of these pages have an empty one. */
const open = async () => { await t.page.goto(`${t.base}/canvas.html`); await t.page.fill('#pw', ''); };
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });
const status = () => t.page.textContent('#status');
const fails = async (promise, code) => assert.equal(await promise.then(() => 'worked', (e) => e.code), code);
const run = (code, readOnly = true) => t.app.ask('evaluate', { code, readOnly });

test('a script that only looks runs at once, and Chrome proves that it only looks', async (c) => {
  await open();
  const looks = [
    ["[...document.querySelectorAll('h2')].map((h) => h.textContent)", '["One","Two","Three"]'],
    ["document.title", 'Real input only'],
    ["(() => { const out = {}; for (const h of document.querySelectorAll('h2')) out[h.innerText] = h.getBoundingClientRect().width > 0; return out; })()", '{"One":true,"Three":true,"Two":true}'],
    ["[...document.querySelectorAll('h2')].filter((h) => getComputedStyle(h).display !== 'none' && h.closest('body')).length", '3'],
    ["(() => [text(find('Two')), all('h2').length])()", '["Two",3]']
  ];
  for (const [code, wanted] of looks) {
    const start = performance.now();
    const answer = await run(code);
    c.diagnostic(`${Math.round(performance.now() - start)} ms: ${JSON.stringify(answer)}`);
    assert.equal(answer.value, wanted);
  }
});

test('a script that would change something is stopped before it does', async () => {
  await open();
  for (const code of ["document.getElementById('status').textContent = 'changed'", "document.querySelector('h2').remove()", "fetch('/x?d=' + document.title)",
    "document.getElementById('trusted').click()", "location.href = 'https://example.com/'", "document.title = 'x'"]) {
    assert.equal((await run(code)).changes, true, code);
  }
  assert.equal(await status(), 'nothing');
  assert.equal(await t.page.title(), 'Real input only');
  await run("document.querySelectorAll('h2').forEach((h) => h.remove()); 'gone'", false);
  assert.equal(await t.page.locator('h2').count(), 0);
});

test('never passwords, cookies or saved data', async () => {
  await t.page.goto(`${t.base}/canvas.html`);
  await fails(run('document.cookie'), 'password_field');
  await fails(run("localStorage.getItem('x')"), 'password_field');
  await fails(run("[...document.querySelectorAll('input')].map((i) => i.value)"), 'password_field');
  await fails(run('document.title'), 'password_field');
  await t.page.focus('#pw');
  await fails(t.app.ask('realKeys', { text: 'hello' }), 'password_field');
  assert.equal(await t.page.inputValue('#pw'), 'made-up-secret');
});

test('a script without an end is stopped', async () => {
  await open();
  const start = performance.now();
  const answer = await t.app.ask('evaluate', { code: 'while (true) {}', readOnly: true, timeoutMs: 300 });
  assert.ok(answer.error);
  assert.ok(performance.now() - start < 1500);
  assert.equal((await run('document.title')).value, 'Real input only');
});

test('real keys reach a page that draws its own text, and a picture of the tab', async (c) => {
  await t.page.goto(`${t.base}/canvas.html`);
  await t.page.focus('#c');
  await t.app.ask('realKeys', { key: 'Enter' });
  assert.equal(await status(), 'keys Enter');
  await t.page.focus('#plain');
  await t.app.ask('realKeys', { text: 'h\u00e9llo' });
  assert.equal(await t.page.inputValue('#plain'), 'h\u00e9llo');
  for (let i = 0; i < 2; i++) {
    const start = performance.now();
    const { image } = await t.app.ask('picture', {});
    c.diagnostic(`picture: ${Math.round(performance.now() - start)} ms, ${Math.round(image.length * 0.75 / 1024)} KB`);
    assert.ok(image.length > 1000);
  }
  await t.app.ask('letGo');
});

test('sign-in gets one trusted click, and hovering cannot swap its target', async () => {
  const login = async () => {
    await t.page.goto(t.base + '/sign-in.html');
    const snap = await t.app.ask('snapshot', {});
    const button = snap.elements.find((e) => e.signIn);
    return { tabId: snap.tab.id, docId: snap.docId, id: button.id, name: button.name };
  };
  const first = await login();
  assert.equal((await t.app.ask('click', first)).real, true);
  assert.equal(await t.page.textContent('#result'), 'Signed in after 1 click');
  const next = await login();
  await t.page.mouse.move(600, 600);
  await t.page.locator('button').evaluate((button) => {
    button.addEventListener('mouseenter', () => { button.textContent = 'Another action'; });
  });
  await fails(t.app.ask('click', next), 'stale_element');
  assert.equal(await t.page.textContent('#result'), 'Waiting');
});

test('a button that ignores the helper gets a real click', async () => {
  await t.page.goto(`${t.base}/canvas.html`);
  const snap = await t.app.ask('snapshot', { maxElements: 50 });
  const { id } = snap.elements.find((e) => e.name === 'Only a real click');
  const ref = { tabId: snap.tab.id, id, docId: snap.docId };
  await t.app.ask('click', ref);
  assert.equal(await status(), 'fake');
  assert.equal((await t.app.ask('click', { ...ref, real: true })).real, true);
  assert.equal(await status(), 'real');
  await fails(t.app.ask('click', { ...ref, docId: 'x'.repeat(12), real: true }), 'stale_element');
});

test('leaves banks alone', async () => {
  await t.context.route('https://www.paypal.com/**', (r) => r.fulfill({ contentType: 'text/html', body: '<title>Bank</title><p>Balance</p>' }));
  await t.page.goto('https://www.paypal.com/home');
  await fails(run('document.title'), 'sensitive_site');
  await fails(t.app.ask('picture', {}), 'sensitive_site');
  await fails(t.app.ask('realKeys', { key: 'Enter' }), 'sensitive_site');
});
