// node --test browser-extension/test/e2e/real-pages.test.mjs
// What real pages are like: frames from other sites, slow servers, lists that shift, typed text in odd places.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';

let t, other;
before(async () => {
  t = await start();
  // The same server under another name is another site to the browser.
  other = t.base.replace('127.0.0.1', 'localhost');
}, { timeout: 60000 });
after(async () => { if (t) await t.close(); });

const read = (extra = {}) => t.app.ask('snapshot', { maxElements: 200, textChars: 4000, ...extra });
const status = () => t.page.textContent('#status');
const ref = (snap, el) => ({ tabId: snap.tab.id, id: el.id, docId: snap.docId, name: el.name, context: el.context });
const named = (snap, name, nth = 0) => {
  const el = snap.elements.filter((e) => e.name === name)[nth];
  assert.ok(el, `${name} is listed among: ${snap.elements.map((e) => e.name).join(', ')}`);
  return ref(snap, el);
};
const fails = async (promise, code) => assert.equal(await promise.then(() => 'worked', (e) => e.code), code);
const timed = async (work) => { const at = performance.now(); const result = await work(); return [Math.round(performance.now() - at), result]; };
const show = async (html, address = 'made-up.html') => {
  await t.page.goto(`${t.base}/${address}?html=${encodeURIComponent(html)}`);
};
const say = "const say = (s) => { document.getElementById('status').textContent = s };";

test('a page with an advert from another site still takes clicks', async () => {
  const ad = `${other}/ad.html?html=${encodeURIComponent('<button onclick="this.textContent=\'thanks\'">Look at this</button>')}`;
  await show(`<p id="status">idle</p><button onclick="document.getElementById('status').textContent='in the cart'">Add to cart</button><br><iframe src="${ad}" width="300" height="80"></iframe>`);
  await t.page.frameLocator('iframe').getByText('Look at this').waitFor();
  const first = await read();
  const cart = named(first, 'Add to cart');
  const inside = named(first, 'Look at this');
  await t.app.ask('click', cart);
  assert.equal(await status(), 'in the cart');
  const next = await read({ since: { docId: first.docId, seq: first.seq } });
  assert.equal(next.docId, first.docId);
  assert.equal(next.delta, true, 'only what changed');
  await t.app.ask('click', inside);
  await t.page.frameLocator('iframe').getByText('thanks').waitFor({ timeout: 1000 });
});

test('a slow frame does not hold up the page', async (c) => {
  await t.page.goto(`${t.base}/made-up.html?html=${encodeURIComponent(`<p id="status">idle</p><button>Pay attention</button><iframe src="${other}/x.html?trickle=2500" width="300" height="80"></iframe>`)}`, { waitUntil: 'commit' });
  await t.page.waitForSelector('button');
  const [ms, snap] = await timed(() => read());
  c.diagnostic(`${ms} ms`);
  named(snap, 'Pay attention');
  assert.ok(ms < 450, `${ms} ms`);
});

test('a link to a slow page says that the page is leaving', async () => {
  await show(`<a href="/second.html?wait=700">Slow page</a><button>Stay</button>`);
  const snap = await read();
  assert.ok(!(await t.app.ask('click', named(snap, 'Stay'))).leaving);
  const answer = await t.app.ask('click', named(snap, 'Slow page'));
  assert.equal(answer.leaving, true);
  await t.app.ask('waitSettled', { tabId: snap.tab.id, early: true, quietMs: 50, timeoutMs: 3000 });
  assert.equal((await read()).title, 'Second page');
});

test('going back to a slow page is seen at once', async (c) => {
  await t.page.goto(`${t.base}/second.html?wait=1200`);
  await t.page.goto(`${t.base}/mail.html`);
  const [ms, answer] = await timed(() => t.app.ask('back'));
  c.diagnostic(`${ms} ms`);
  assert.equal(answer.mutated, true);
  assert.ok(ms < 700, `${ms} ms`);
  await t.page.waitForFunction(() => document.title === 'Second page');
});

test('a button that does nothing is not taken for one that did', async () => {
  await show(`<style>button:focus{outline:2px solid}</style><button onfocus="this.classList.add('on')">Dead</button><a href="#">Dead link</a><button id="b">Works</button><p id="status">idle</p>
    <script>document.getElementById('b').onclick=()=>{setTimeout(()=>{document.getElementById('status').textContent='ok'},100)}</script>`);
  const snap = await read();
  assert.equal((await t.app.ask('click', named(snap, 'Dead'))).mutated, false);
  assert.equal((await t.app.ask('click', named(snap, 'Dead link'))).mutated, false);
  assert.equal((await t.app.ask('click', named(snap, 'Works'))).mutated, true);
});

test('Enter in a search does not wait for anything', async (c) => {
  await show(`<form action="/second.html"><input name="wait" type="search" value="600" aria-label="Search"></form>`);
  const snap = await read();
  await t.page.focus('input');
  const [ms, answer] = await timed(() => t.app.ask('press', { tabId: snap.tab.id, key: 'Enter' }));
  c.diagnostic(`${ms} ms`);
  assert.equal(answer.submitted, true);
  assert.ok(ms < 200, `${ms} ms`);
});

test('Enter goes only where the cursor was seen', async () => {
  await show(`<p id="status">nothing</p><input aria-label="Note"><button onclick="document.getElementById('status').textContent='deleted'">Delete</button>`);
  await t.page.focus('input');
  const snap = await read();
  await t.page.focus('button');
  await fails(t.app.ask('press', { ...named(snap, 'Note'), focused: true, key: 'Enter' }), 'stale_element');
  assert.equal(await status(), 'nothing');
  await t.app.ask('press', { ...named(snap, 'Delete'), focused: true, key: 'Enter' });
  assert.equal(await status(), 'deleted');
});

test('a row that took the place of another one is not deleted for it', async () => {
  // The page keeps its rows and only changes what is in them, as many do.
  await show(`<ul id="l"></ul><p id="status"></p><script>let all=['Alpha','Beta','Gamma','Delta'];const gone=[];const l=document.getElementById('l');
    function draw(){while(l.children.length>all.length)l.lastChild.remove();while(l.children.length<all.length){const li=document.createElement('li');li.innerHTML='<h3></h3><button>Delete</button>';l.append(li);
      li.querySelector('button').onclick=()=>{const i=[...l.children].indexOf(li);gone.push(all[i]);all.splice(i,1);draw()}}
      [...l.children].forEach((li,i)=>{li.querySelector('h3').textContent=all[i]});document.getElementById('status').textContent=gone.join(' ')}draw()</script>`);
  const snap = await read();
  const beta = named(snap, 'Delete', 1);
  assert.equal(beta.context, 'Beta');
  await t.app.ask('click', named(snap, 'Delete', 0));
  assert.equal(await status(), 'Alpha');
  await fails(t.app.ask('click', beta), 'stale_element');
  await fails(t.app.ask('click', { ...beta, real: true }), 'stale_element');
  const now = await read();
  await t.app.ask('click', named(now, 'Delete', 0));
  assert.equal(await status(), 'Alpha Beta');
});

test('a button that turned into another one is not pressed', async () => {
  await show(`<p id="status">nothing</p><button onclick="if(this.textContent==='Next')this.textContent='Place order';else document.getElementById('status').textContent='ordered'">Next</button>
    <label><input type="checkbox" onclick="document.querySelector('label span').textContent='I agree to pay'"><span>Updates</span></label>`);
  const snap = await read();
  await t.app.ask('click', named(snap, 'Next'));
  await fails(t.app.ask('click', named(snap, 'Next')), 'stale_element');
  assert.equal(await status(), 'nothing');
  await t.app.ask('type', { ...named(snap, 'Updates'), text: 'on' });
  await fails(t.app.ask('type', { ...named(snap, 'Updates'), text: 'off' }), 'stale_element');
});

test('no script while a password or card field is filled in, wherever it is', async () => {
  const run = (code, readOnly = true, extra = {}) => t.app.ask('evaluate', { code, readOnly, ...extra });
  const pages = {
    'on the page': '<input type="password">',
    'in a frame of the site': '<iframe srcdoc="<input type=password>"></iframe>',
    'in a part of its own': "<div></div><script>document.querySelector('div').attachShadow({mode:'open'}).innerHTML='<input type=password>'</script>",
    'a card number': '<input autocomplete="cc-number">'
  };
  for (const [where, html] of Object.entries(pages)) {
    await show(`<title>Form</title>${html}`);
    assert.equal((await run('document.title')).value, 'Form', where);
    const field = where === 'in a frame of the site' ? t.page.frameLocator('iframe').locator('input') : t.page.locator('input');
    await field.fill('ab"cd-secret');
    for (const code of ['document.title', "[...document.querySelectorAll('input')].map((i) => i.value)", "(() => { throw new Error([...document.querySelectorAll('input')].map((i) => i.value.split('').join('-')).join()) })()"]) {
      await fails(run(code), 'password_field');
    }
  }
  // Filled in while the script runs.
  await show('<title>Form</title><input type="password">');
  const late = run("new Promise((r) => setTimeout(() => r(document.querySelector('input').value), 500))", false);
  await t.page.fill('input', 'made-up-secret');
  await fails(late, 'password_field');
});

test('a script runs only on the page it was meant for', async () => {
  await show('<title>One</title>');
  const { docId, tab } = await read();
  assert.equal((await t.app.ask('evaluate', { tabId: tab.id, docId, code: 'document.title', readOnly: true })).value, 'One');
  await show('<title>Two</title>', 'other.html');
  await fails(t.app.ask('evaluate', { tabId: tab.id, docId, code: "document.title = 'changed'", readOnly: false }), 'stale_element');
  assert.equal(await t.page.title(), 'Two');
});

test('the text of several tabs has no card numbers', async () => {
  await show('<title>Receipt</title><p>Paid with 4242 4242 4242 4242, thank you</p>');
  const { tab } = await read();
  const { pages } = await t.app.ask('readTabs', { tabIds: [tab.id], maxChars: 1000 });
  assert.match(pages[0].text, /\[card number\]/);
  assert.ok(!pages[0].text.includes('4242'));
});

test('typed text is found in frames and parts of their own, and a busy page counts as not looked at', async () => {
  const ask = async () => {
    const { tab } = await t.app.ask('state');
    const { tabIds, unchecked } = await t.app.ask('unsavedTabs', { tabIds: [tab.id] });
    return [tabIds.length, unchecked.length];
  };
  await show("<div></div><script>document.querySelector('div').attachShadow({mode:'open'}).innerHTML='<textarea></textarea>'</script>");
  assert.deepEqual(await ask(), [0, 0]);
  await t.page.locator('textarea').fill('Dear made-up person');
  assert.deepEqual(await ask(), [1, 0]);
  await show('<iframe srcdoc="<textarea></textarea>" width="300" height="90"></iframe>');
  assert.deepEqual(await ask(), [0, 0]);
  await t.page.frameLocator('iframe').locator('textarea').fill('Dear made-up person');
  assert.deepEqual(await ask(), [1, 0]);
  await show('<textarea></textarea>');
  await t.page.fill('textarea', 'Dear made-up person');
  await t.page.evaluate(() => { setTimeout(() => { const end = Date.now() + 900; while (Date.now() < end); }, 20); });
  await new Promise((r) => setTimeout(r, 60));
  assert.deepEqual(await ask(), [0, 1]);
});
