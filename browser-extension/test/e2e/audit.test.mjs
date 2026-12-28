// node --test browser-extension/test/e2e/audit.test.mjs
// What the audit for 0.2.0 found in the extension. Every one of these went wrong before. See docs/audit-0.2.0.md for the numbers.
import assert from 'node:assert/strict';
import http from 'node:http';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';

let t, other, otherBase, worker, sent = 0;
before(async () => {
  t = await start();
  worker = t.context.serviceWorkers()[0] || await t.context.waitForEvent('serviceworker');
  // A second site, for frames from somewhere else, and one that counts what is sent to it.
  other = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://x');
    if (url.pathname === '/sent') sent += 1;
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    res.end('<!doctype html>' + (url.searchParams.get('html') || '<title>Sent</title><p>Thank you'));
  });
  await new Promise((done) => other.listen(0, '127.0.0.1', done));
  otherBase = `http://localhost:${other.address().port}`;
}, { timeout: 60000 });
after(async () => { if (other) { other.closeAllConnections(); other.close(); } if (t) await t.close(); });

/** A page made up on the spot. The one before may still be on its way. */
const show = async (html) => {
  const url = `${t.base}/made?html=${encodeURIComponent(html)}`;
  for (let i = 0; ; i++) {
    await t.page.waitForLoadState().catch(() => {});
    try { return await t.page.goto(url); } catch (err) { if (i > 4) throw err; await wait(200); }
  }
};
const read = (extra = {}) => t.app.ask('snapshot', { maxElements: 200, textChars: 4000, ...extra });
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const at = (snap, name) => {
  const el = snap.elements.find((e) => e.name === name);
  assert.ok(el, `${name} is listed among: ${snap.elements.map((e) => e.name).join(', ')}`);
  return { tabId: snap.tab.id, id: el.id, docId: snap.docId };
};

test('13: a script that sent something and left the page is not "try again"', async () => {
  sent = 0;
  await show(`<title>Order</title><form action="${otherBase}/sent"><button>Go</button></form>`);
  const snap = await read();
  const answer = await t.app.ask('evaluate', {
    tabId: snap.tab.id, docId: snap.docId, readOnly: false, timeoutMs: 3000,
    code: '(async () => { document.forms[0].requestSubmit(); await new Promise((r) => setTimeout(r, 2000)); return "done"; })()'
  }).catch((e) => ({ code: e.code }));
  assert.equal(sent, 1);
  assert.deepEqual([answer.code, answer.left], [undefined, true]);
});

test('13: a script that takes longer than the quiet time is not cut off', { timeout: 40000 }, async () => {
  await show('<title>Slow</title><p>slow');
  const snap = await read();
  await t.app.ask('evaluate', { tabId: snap.tab.id, docId: snap.docId, readOnly: true, code: '1' });
  const going = t.app.send('evaluate', { tabId: snap.tab.id, docId: snap.docId, readOnly: false, code: '(async () => { await new Promise((r) => setTimeout(r, 22000)); return "all of it"; })()' });
  // The made-up app gives up after ten seconds, the real one after thirty.
  let answer = await going.catch(() => null);
  if (!answer) answer = await new Promise((done) => { t.app.waiting.set(t.app.next - 1, done); });
  assert.equal(answer.ok && answer.result.value, 'all of it', JSON.stringify(answer));
});

test('14: secret fields are known by their label and by names written together', async () => {
  const secret = {
    a: '<label for=":r3:">Security code</label><input id=":r3:" value="secret-a">',
    b: '<label>Card number <input id="x1" value="secret-b"></label>',
    c: '<input name="userPassword" value="secret-c">', d: '<input name="newPassword" value="secret-d">',
    e: '<input name="cardCvv" value="secret-e">', f: '<input id="otpCode" value="secret-f">',
    g: '<span id="l7">One-time code</span><input aria-labelledby="l7" value="secret-g">', h: '<input name="pwd" value="secret-h">',
    i: '<input placeholder="6-digit code" value="secret-i">', j: '<input name="smsCode" value="secret-j">', k: '<input name="totp" value="secret-k">'
  };
  const fine = '<label>Discount code <input value="fine-1"></label><label>Postal code <input name="postalCode" value="fine-2"></label><label>Country code <input name="countryCode" value="fine-3"></label><label>Passenger <input name="passenger" value="fine-4"></label><label>Card holder’s city <input name="city" value="fine-5"></label><textarea aria-label="Code">fine-6</textarea><label>Subject <input name="subject" value="fine-7"></label><label>Account name <input name="accountName" value="fine-8"></label>';
  await show(`<title>Fields</title>${Object.values(secret).join('<br>')}<br>${fine}`);
  // Without the address, which holds this whole made-up page.
  const { elements, text } = await read();
  const all = JSON.stringify([elements, text]);
  assert.deepEqual(Object.keys(secret).filter((k) => all.includes(`secret-${k}`)), []);
  assert.deepEqual([1, 2, 3, 4, 5, 6, 7, 8].filter((n) => !all.includes(`fine-${n}`)), []);
});

test('16: Enter sends once on a page that listens to keypress', async () => {
  await show(`<title>Chat</title><form onsubmit="event.preventDefault(); window.count = (window.count || 0) + 1"><input aria-label="Message"><button>Send</button></form>
    <script>document.querySelector('input').onkeypress = (e) => { if (e.key === 'Enter') { window.count = (window.count || 0) + 1; e.preventDefault(); } }</script>`);
  const snap = await read();
  await t.app.ask('type', { ...at(snap, 'Message'), text: 'hello' });
  await t.app.ask('press', { tabId: snap.tab.id, key: 'Enter' });
  assert.equal(await t.page.evaluate(() => window.count), 1);
});

test('17: a frame that loaded again is not the one that was read', async () => {
  await show(`<title>Editor</title><iframe src="${t.base}/made?html=${encodeURIComponent('<input aria-label="Note"><select aria-label="Size"><option>Small<option>Big</select>')}" width=400 height=200></iframe>`);
  await wait(200);
  const snap = await read();
  await t.page.evaluate(() => new Promise((done) => { const f = document.querySelector('iframe'); f.onload = done; f.contentWindow.location.reload(); }));
  assert.equal(await t.app.ask('type', { ...at(snap, 'Note'), text: 'lost' }).then(() => 'worked', (e) => e.code), 'stale_element');
  assert.equal(await t.app.ask('select', { ...at(snap, 'Size'), option: 'Big' }).then(() => 'worked', (e) => e.code), 'stale_element');
});

const video = (name, more = '') => `<iframe src="${otherBase}/${name}?html=${encodeURIComponent(`<title>${name}</title><style>*{margin:0}</style><button style="margin:40px">Play ${name}</button>${more}`)}" width=560 height=315></iframe>`;
test('18: of two videos of the same size it lists the one in view', async () => {
  // Videos go on to another address by themselves, so that doesn't tell which one it is.
  const moved = "<script>history.replaceState(0, '', '/moved-on')</script>";
  await show(`<title>Videos</title>${video('first', moved)}<div style="height:2000px"></div>${video('second', moved)}<div style="height:2000px">`);
  await wait(300);
  const play = async (y) => { await t.page.evaluate((to) => scrollTo(0, to), y); await wait(150); return (await read()).elements.map((e) => e.name).filter((n) => /^Play/.test(n)); };
  assert.deepEqual([await play(2300), await play(0)], [['Play second'], ['Play first']]);
});

test('38: what is in a frame is listed where it really is, also when the frame is partly out of view', async () => {
  await show(`<title>Frame</title><style>*{margin:0}</style><div style="height:300px"></div>${video('one', '<br><input type=password style="margin-top:40px">').replace('<iframe', '<iframe style="border:10px solid;padding:5px"')}<div style="height:2000px">`);
  await wait(300);
  await t.page.evaluate(() => scrollTo(0, 330));
  await wait(150);
  const snap = await read();
  const { rect } = snap.elements.find((e) => e.name === 'Play one');
  // 300 above it, 15 of border and padding, 40 inside, and 330 scrolled away.
  assert.deepEqual([Math.round(rect[0]), Math.round(rect[1])], [55, 25]);
  assert.deepEqual(snap.secureRects.map((r) => r.slice(0, 2).map(Math.round)), [[15, 126]]);
});

test('19: "Cancel" on the debugging bar ends the watch and stays that way', async () => {
  await show('<title>Watch</title><p id=n>0');
  const snap = await read();
  // What Chrome tells the extension when the owner presses Cancel.
  await worker.evaluate(() => { globalThis.attaches = 0; const real = chrome.debugger.attach.bind(chrome.debugger); chrome.debugger.attach = (...a) => { globalThis.attaches += 1; return real(...a); }; });
  const going = t.app.send('watch', { tabId: snap.tab.id, code: '(memory) => ({ memory })', host: new URL(t.base).host, timeoutMs: 1500 });
  await wait(400);
  const before = await worker.evaluate(() => globalThis.attaches);
  await worker.evaluate(async (tabId) => { await chrome.debugger.detach({ tabId }); chrome.debugger.onDetach.dispatch({ tabId }, 'canceled_by_user'); }, snap.tab.id);
  const answer = await going;
  assert.deepEqual([await worker.evaluate(() => globalThis.attaches) - before, answer.ok ? answer.result.canceled : answer.error.code], [0, 'canceled']);
});

test('20: a text that the field cut off says how much is there', async () => {
  await show('<title>Short</title><input aria-label="Title" maxlength=10>');
  const snap = await read();
  const answer = await t.app.ask('type', { ...at(snap, 'Title'), text: 'A title that is much too long for this field' });
  assert.deepEqual([answer.length, answer.cut], [10, true]);
  await show('<title>Phone</title><input aria-label="Phone" oninput="this.value = this.value.replace(/ /g, \'\')">');
  const phone = await read();
  assert.equal((await t.app.ask('type', { ...at(phone, 'Phone'), text: '06 12 34 56 78' })).cut, undefined);
});

test('22: a heavy page goes on after "Stay"', async () => {
  await show(`<title>Heavy</title><input><script>onbeforeunload = (e) => { e.preventDefault(); return 'x' }</script>`);
  await read();
  await t.page.mouse.click(20, 20);
  await t.page.keyboard.type('abc');
  await t.page.evaluate(() => { for (let i = 0; i < 7000; i++) { const b = document.createElement('div'); b.innerHTML = `<button>b${i}</button>`; b.style.cssText = `position:absolute;left:${i % 37 * 20}px;top:${i % 700}px`; document.body.append(b); } });
  const began = performance.now();
  await read();
  assert.ok(performance.now() - began > 250, 'reading it takes long enough for this test');
  const question = new Promise((done) => { t.page.once('dialog', done); });
  await t.page.evaluate(() => { setTimeout(() => { location.href = '/second.html'; }, 0); });
  const dialog = await question;
  assert.equal(await read().then(() => 'read', (e) => e.code), 'page_asks');
  await dialog.dismiss();
  await wait(300);
  assert.equal(await read().then(() => 'read', (e) => e.code), 'read');
  t.page.once('dialog', (d) => d.accept());
});

test('23: a tab that Chrome keeps open is not called closed', async () => {
  const page = await t.context.newPage();
  await page.goto(`${t.base}/second.html`);
  const { tab } = await read();
  await worker.evaluate(() => { globalThis.realRemove = chrome.tabs.remove; chrome.tabs.remove = async () => { throw new Error('Tabs cannot be edited right now (user may be dragging a tab).'); }; });
  const answer = await t.app.ask('closeTabs', { tabIds: [tab.id] });
  await worker.evaluate(() => { chrome.tabs.remove = globalThis.realRemove; });
  await page.close();
  assert.deepEqual([answer.closed.length, answer.stayed], [0, [tab.id]]);
});

test('24: of two options with the same value it takes the named one', async () => {
  await show('<title>Colors</title><select aria-label="Color"><option value="">Pick one<option value="">Red</select>');
  const snap = await read();
  await t.app.ask('select', { ...at(snap, 'Color'), option: 'Red' });
  assert.equal(await t.page.evaluate(() => document.querySelector('select').selectedOptions[0].text), 'Red');
});

// The last one: after it nobody is connected any more.
test('21: the arrow goes when the app does', async () => {
  await show('<title>Guide</title><button>Here</button>');
  const snap = await read();
  const outside = () => t.page.evaluate(() => [...document.documentElement.children].filter((n) => !['HEAD', 'BODY'].includes(n.tagName)).length + document.querySelectorAll('[data-skybreak], skybreak-guide').length);
  const bare = await outside();
  await t.app.ask('guide', { ...at(snap, 'Here'), text: 'Press this' });
  await wait(200);
  assert.ok(await outside() > bare, 'it shows');
  t.app.socket.destroy();
  await wait(1500);
  assert.equal(await outside(), bare);
});
