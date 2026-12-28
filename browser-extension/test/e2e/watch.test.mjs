// node --test browser-extension/test/e2e/watch.test.mjs
// A watch: it looks at a page as fast as it can and acts by itself. All pages are made up.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';
import { runWatch } from './hands.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });
const page = (html) => t.page.goto(`${t.base}/x?html=${encodeURIComponent(html)}`);

/** What the app does: one stretch after the other, and yes or no to each new thing. */
async function watch(look, { times, seconds = 15, yes = () => true, stretch = 500 } = {}) {
  const allowed = [], asked = [], end = performance.now() + seconds * 1000;
  const host = new URL(t.page.url()).host;
  let memory, sign, acted = 0;
  while (performance.now() < end) {
    const a = await t.app.ask('watch', { host, code: String(look), memory, sign, allowed, timeoutMs: stretch, times: times && times - acted });
    acted += a.acted; memory = a.memory; sign = a.sign;
    if (a.ask) { asked.push(a.ask); if (!yes(a.ask)) return { ...a, acted, asked }; allowed.push(a.ask.id); continue; }
    if (a.done || a.enough || a.error || a.moved) return { ...a, acted, asked };
  }
  return { late: true, acted, asked };
}

test('a reaction test, five times, quicker than any hand', async (c) => {
  await t.page.goto(`${t.base}/react.html`);
  const r = await watch(() => {
    if (find(/finished/i)) return { done: find(/middle:/i).textContent };
    const box = find(/click|green/i).closest('div');
    return color(box) === 'red' ? null : box;
  });
  c.diagnostic(JSON.stringify(r));
  assert.ok(r.done, JSON.stringify(r));
  const [, middle] = r.value.match(/Middle: (\d+)/), [, early] = r.value.match(/early: (\d+)/);
  assert.equal(early, '0');
  assert.ok(Number(middle) < 60, `${middle} ms`);
  assert.equal(r.acted, 10);
});

test('targets that jump about, each hit once', async (c) => {
  await page(`<title>Aim</title><style>#t{position:absolute;width:40px;height:40px;border-radius:50%;background:#06c}</style><p id=n>0</p><div id=t></div><script>
    let n=0,start=performance.now();const t=document.getElementById('t'),go=()=>{t.style.left=50+Math.random()*900+'px';t.style.top=50+Math.random()*600+'px'};go();
    t.onmousedown=(e)=>{if(!e.isTrusted)return;n++;document.getElementById('n').textContent=n===30?'Done in '+Math.round(performance.now()-start)+' ms':n;if(n===30)t.remove();else go()}</script>`);
  const r = await watch(() => document.querySelector('#t') || { done: text(document.querySelector('#n')) });
  c.diagnostic(r.value);
  assert.match(r.value || JSON.stringify(r), /Done in/);
  assert.equal(r.acted, 30);
});

test('it remembers what it saw, and plays it back', async () => {
  await page(`<title>Again</title><style>button{width:80px;height:80px;background:#ddd}button.on{background:#e00}</style><p id=s>watch</p><button>A</button><button>B</button><button>C</button><button>D</button><script>
    const b=[...document.querySelectorAll('button')],want=[2,0,3,1,1],got=[],s=document.getElementById('s');let i=0;
    const next=()=>{if(i===want.length){s.textContent='your turn';return}b[want[i++]].className='on';setTimeout(()=>{b.forEach((x)=>x.className='');setTimeout(next,60)},90)};setTimeout(next,100);
    b.forEach((x,k)=>x.onclick=()=>{got.push(k);if(got.length===want.length)s.textContent=String(got)===String(want)?'right':'wrong '+got})</script>`);
  const r = await watch((m) => {
    m.seen = m.seen || []; m.at = m.at || 0;
    const now = text(document.querySelector('#s'));
    if (/right|wrong/.test(now)) return { done: now };
    const all = [...document.querySelectorAll('button')], on = all.findIndex((b) => b.className === 'on');
    if (now === 'watch') { if (on >= 0 && !m.lit) m.seen.push(on); m.lit = on >= 0; return null; }
    return m.at < m.seen.length ? { click: all[m.seen[m.at++]], again: true } : null;
  });
  assert.equal(r.value, '"right"', JSON.stringify(r));
});

test('text as single keys, and into a field', async (c) => {
  await page(`<title>Keys</title><p id=want>the quick brown fox jumps over the lazy dog 42 times</p><div id=pad tabindex=0>pad</div><input id=f aria-label="Your name"><p id=got></p><script>
    let got='';const w=document.getElementById('want').textContent;let start=0;document.getElementById('pad').onkeydown=(e)=>{start=start||performance.now();if(e.isTrusted&&e.key.length===1)got+=e.key;if(got===w)document.getElementById('got').textContent='same in '+Math.round(performance.now()-start)+' ms'};
    document.getElementById('pad').focus()</script>`);
  const r = await watch(() => { const got = text(document.querySelector('#got')); return got ? { done: got } : { type: text(document.querySelector('#want')) }; });
  c.diagnostic(r.value);
  assert.match(r.value || JSON.stringify(r), /same in/);
  // These keys go to the page itself, so the app hears about them first.
  assert.equal(r.asked[0].kind, 'keys');
  await watch(() => ({ into: document.querySelector('#f'), type: 'Made Up' }), { times: 1 });
  assert.equal(await t.page.inputValue('#f'), 'Made Up');
});

test('nothing is clicked that the app has not allowed, whatever the look calls it', async () => {
  await t.page.goto(`${t.base}/react.html`);
  const out = () => t.page.textContent('#out');
  const no = await watch(() => document.querySelector('#del'), { times: 1, yes: () => false });
  assert.equal(no.ask.name, 'Delete my scores');
  assert.equal(no.ask.role, 'button');
  // A forged answer: another name for the same spot.
  const box = await t.page.locator('#del').boundingBox();
  const forged = `() => 0)(memory), memory, color) && { memory: '{}', sign: 'x', act: { at: [[${box.x + 5}, ${box.y + 5}]], box: ['button', ${box.x}, ${box.y}, ${box.width}, ${box.height}], name: 'Next' } } || String(((x) => x`;
  const f = await watch(forged, { times: 1, yes: () => false });
  assert.equal(f.acted, 0);
  assert.equal(f.ask && f.ask.name, 'Delete my scores', JSON.stringify(f));
  assert.equal(await out(), '');
  assert.equal(await watch(() => document.querySelector('#del'), { times: 1 }).then((r) => r.acted), 1);
  assert.equal(await out(), 'deleted');
});

test('a look that changes something, asks for secrets or a filled in password ends it', async () => {
  await t.page.goto(`${t.base}/react.html`);
  for (const look of ["() => { document.title = 'x'; }", "() => { fetch('/x?d=' + document.title); }", "() => { document.querySelector('#del').click(); }"]) {
    assert.match((await watch(look)).error, /only look/, look);
  }
  assert.equal(await t.page.title(), 'Quick eyes, a made-up game');
  await assert.rejects(watch('() => ({ done: document.cookie })'), { code: 'password_field' });
  await page('<title>In</title><input type=password value=made-up-secret><button>Go</button>');
  await assert.rejects(watch(() => document.querySelector('button')), { code: 'password_field' });
  await page('<title>In</title><input type=password><button>Go</button>');
  assert.match((await watch(() => ({ into: document.querySelector('input'), type: 'x' }))).error, /passwords/);
});

test('stop ends it at once, and it stays on its own site', async () => {
  await page('<title>Long</title><p>nothing happens</p>');
  const start = performance.now();
  const long = t.app.ask('watch', { code: '() => null', timeoutMs: 2000 });
  await new Promise((r) => setTimeout(r, 100));
  await t.app.ask('letGo');
  await long;
  assert.ok(performance.now() - start < 400, `${performance.now() - start} ms`);
  await t.context.route('https://other.example/**', (r) => r.fulfill({ contentType: 'text/html', body: '<title>Other</title><button>Next</button>' }));
  await page('<title>Links</title><a href="https://other.example/">Next</a>');
  const r = await watch(() => { const n = find('next'); return n || null; });
  assert.equal(r.moved, true, JSON.stringify(r));
  assert.equal(r.acted, 1);
});

test('down a long list that loads as it goes, and what is covered waits', async (c) => {
  await page(`<title>List</title><ul id=l></ul><script>const l=document.getElementById('l');let n=0;const more=()=>{for(let i=0;i<20&&n<200;i++)l.insertAdjacentHTML('beforeend','<li style="height:60px">Thing '+(++n)+'</li>')};more();
    addEventListener('scroll',()=>{if(scrollY+innerHeight>document.body.scrollHeight-200)setTimeout(more,30)})</script>`);
  const start = performance.now();
  const r = await watch((m) => {
    m.all = m.all || [];
    const had = m.all.length;
    m.all = [...document.querySelectorAll('li')].map((x) => x.textContent);
    m.still = m.all.length === had ? (m.still || Date.now()) : 0;
    return m.still && Date.now() - m.still > 400 ? { done: m.all } : { scroll: 2000, again: true };
  });
  c.diagnostic(`${JSON.parse(r.value || '[]').length} things in ${Math.round(performance.now() - start)} ms`);
  assert.equal(JSON.parse(r.value).length, 200);
  await page(`<title>Cover</title><button id=b onclick="this.textContent='hit'">Next</button><div id=c style="position:fixed;inset:0;background:#fff">wait</div><script>setTimeout(()=>document.getElementById('c').remove(),300)</script>`);
  assert.equal((await watch(() => { const b = document.querySelector('#b'); return b.textContent === 'hit' ? { done: true } : b; })).done, true);
  await page(`<title>Low</title><div style="height:3000px"></div><button onclick="this.textContent='hit'">Next</button>`);
  assert.equal((await watch(() => { const b = document.querySelector('button'); return b.textContent === 'hit' ? { done: true } : b; })).done, true);
});

test('fields are filled whatever kind they are, in place of what was there', async () => {
  await page(`<title>Form</title><label>Name <input value=old></label><label for=c>Country</label><select id=c><option>Spain<option>Canada</select><label>Day <input type=date></label>
    <label><input type=checkbox> Gift</label><div id=e contenteditable role=textbox aria-label=Note>old note</div><textarea placeholder="More">x</textarea>`);
  const r = await watch((m) => {
    const all = [['Name', 'Sam Example'], ['country', 'Canada'], ['Day', '2027-03-04'], ['Gift', 'on'], ['Note', 'new note'], ['more', '']];
    const [name, text] = all[m.at = m.at === undefined ? 0 : m.at + 1] || [];
    return name ? { into: field(name), type: text } : { done: true };
  });
  assert.equal(r.done, true, JSON.stringify(r));
  assert.deepEqual(await t.page.evaluate(() => [...document.querySelectorAll('input, select, #e, textarea')].map((x) => x.type === 'checkbox' ? x.checked : x.value ?? x.textContent)),
    ['Sam Example', 'Canada', '2027-03-04', true, 'new note', '']);
});

test('a script that waits is stopped too, and one that takes its time may finish', async () => {
  await page('<title>Slow</title><p id=p></p>');
  const { tabId } = await t.app.ask('snapshot', { maxElements: 1 }).then((s) => ({ tabId: s.tab.id }));
  const code = (n) => `(async () => { for (let i = 0; i < ${n}; i++) { await new Promise((r) => setTimeout(r, 40)); document.querySelector('#p').textContent = i; } return 'end'; })()`;
  const done = await t.app.ask('evaluate', { tabId, code: code(5), readOnly: false });
  assert.equal(done.value, 'end');
  const long = t.app.ask('evaluate', { tabId, code: code(200), readOnly: false }).catch(() => 'over');
  await new Promise((r) => setTimeout(r, 300));
  await t.app.ask('letGo');
  await long;
  const at = await t.page.textContent('#p');
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await t.page.textContent('#p'), at);
  assert.ok(Number(at) > 0 && Number(at) < 30, at);
});

test('says how a page is built, short, and never what was typed', async () => {
  await page(`<title>Built</title><div class=shell><div class=inner><ul class=rows>${Array.from({ length: 30 }, (_, i) => `<li class=row><b class=name>Lamp ${i}</b><span class=price>${i} EUR</span></li>`).join('')}</ul>
    <nav aria-label=Pages><button disabled>Back</button><button class=next>Next</button></nav><input aria-label=Note value="my typed words"><input type=password value=made-up-secret></div></div>`);
  const { text } = await t.app.ask('outline');
  assert.match(text, /ul\.rows/);
  assert.match(text, /li\.row[^]*b\.name "Lamp 1"[^]*\.\.\. 28 more li\.row/);
  assert.match(text, /button\.next "Next"/);
  assert.match(text, /button \(off\) "Back"/);
  assert.doesNotMatch(text, /typed words|made-up-secret/);
  assert.ok(text.length < 1500, text);
});

test('a tab that went to another site between two stretches is left alone', async () => {
  await page('<title>Here</title><button>Next</button>');
  const r = await t.app.ask('watch', { host: 'shop.example', code: "() => document.querySelector('button')", timeoutMs: 100 });
  assert.equal(r.moved, true);
  assert.equal(r.acted, 0);
});

test('a thing that is put on the page in one place and shows up in another is still hit', async () => {
  await page(`<div id=n>0</div><script>window.missed=0;let k=0;const put=()=>{const e=document.createElement('div');e.className='leaf';e.style.cssText='position:absolute;left:0;top:60px;width:50px;height:50px;background:#22a';
    const x=100+(k*137)%500,y=150+(k*71)%250;e.onpointerdown=(v)=>{v.stopPropagation();e.remove();n.textContent=++k;if(k<15)setTimeout(put,40)};document.body.append(e);requestAnimationFrame(()=>{e.style.transform='translate('+x+'px,'+y+'px)'})};
    addEventListener('pointerdown',()=>missed++);put()</script>`);
  const r = await runWatch(t, `() => text(all('#n')[0]) === '15' ? { done: true } : all('.leaf')[0]`, { seconds: 15 });
  assert.equal(r.value, true, JSON.stringify(r));
  assert.equal(await t.page.evaluate(() => window.missed), 0);
});

test('a page that puts its own functions in the place of the browser\'s can still be watched and read', async () => {
  await page(`<button id=b onclick="this.textContent=Number(this.textContent)+1">0</button><script>window.calls=0;
    for(const name of ['querySelector','querySelectorAll']){const old=Document.prototype[name];Document.prototype[name]=function(...a){window.calls++;return old.apply(this,a)}}</script>`);
  const r = await runWatch(t, `() => text(document.querySelector('#b')) === '3' ? { done: text(all('button')[0]) } : { click: document.querySelector('#b') }`);
  assert.equal(r.value, '3', JSON.stringify(r));
  const read = await t.app.ask('evaluate', { code: "(() => document.querySelectorAll('button').length)()", readOnly: true });
  assert.equal(read.value, '1');
  const change = await t.app.ask('evaluate', { code: "(() => { document.querySelector('#b').remove(); })()", readOnly: true });
  assert.equal(change.changes, true);
  assert.equal(await t.page.evaluate(() => !!document.getElementById('b')), true);
});

test('it says at once what can not be remembered', async () => {
  await page('<p>One</p><p>Two</p>');
  for (const code of ['(m) => { m.seen = m.seen || new Map(); return null; }', "(m) => { m.first = all('p')[0]; return null; }", "(m) => { m.list = all('p'); return null; }"]) {
    const r = await runWatch(t, code, { seconds: 2 });
    assert.match(r.error || '', /can't be remembered/, code);
  }
});

test('a name from the code of the page is found too', async () => {
  await page('<p id=say>Hole 1</p>');
  assert.equal((await runWatch(t, "() => ({ done: text(find('#say')) })", { seconds: 2 })).value, 'Hole 1');
});

test('things in a frame of the same site are found, clicked and filled like any other', async () => {
  const inner = `<button id=b>Turn</button><input aria-label=Name><p id=o></p><script>let k=0;b.onclick=()=>{o.textContent='Turned '+(++k)}<\/script>`;
  await page(`<div style="height:150px">Above</div><iframe id=f style="margin-left:120px;width:400px;height:200px;border:7px solid"></iframe><script>f.srcdoc=${JSON.stringify(inner).replaceAll('</', '<\\/')}</script>`);
  const r = await runWatch(t, `(m) => { if (find('Turned 2')) return m.t ? { done: field('Name').value } : (m.t = 1, { into: field('Name'), type: 'Fig' }); const b = all('button')[0]; return b ? { click: b, again: true } : null; }`, { seconds: 5 });
  assert.equal(r.value, 'Fig', JSON.stringify(r));
});
