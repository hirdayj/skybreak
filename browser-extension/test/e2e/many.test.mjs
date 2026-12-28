// node --test browser-extension/test/e2e/many.test.mjs
// Long lists: rows collected page after page, and the same steps for each thing. All pages are made up.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';
import { runWatch } from './hands.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });
const page = (html) => t.page.goto(`${t.base}/x?html=${encodeURIComponent(html)}`);
const collect = (how, seconds = 40) => runWatch(t, `(memory) => collecting({ ${Object.entries(how).map(([k, v]) => `${k}: ${typeof v === 'function' ? v : JSON.stringify(v)}`).join(', ')} }, memory)`, { seconds });
const each = (items, steps, seconds = 30) => runWatch(t, `(memory) => stepping({ items: ${JSON.stringify(items)}, steps: ${steps}, from: 0, of: ${items.length} }, memory)`, { seconds });
const numbers = (r) => (r.rows || []).map((x) => Number(String(Array.isArray(x) ? x[0] : x).match(/\d+/)));
const upTo = (n) => Array.from({ length: n }, (_, i) => i + 1);
const row = 'const row=(n)=>`<tr><td>${n}</td><td>Item ${n%7}</td><td>${(n*37%900)/10}</td></tr>`;';

test('thirty pages, with a server that takes its time and comes in two steps', async (c) => {
  await page(`<table><thead><tr><th>No</th><th>Name</th><th>Price</th></tr></thead><tbody id=b></tbody></table><nav><button id=p>Back</button> <span id=s></span> <button id=n>Next</button></nav><script>
    ${row} let at=1;const b=document.getElementById('b'),n=document.getElementById('n');
    const show=()=>{document.getElementById('s').textContent='Page '+at+' of 30';b.innerHTML='';const from=(at-1)*20,rows=Array.from({length:at===30?7:20},(_,i)=>row(from+i+1));
      setTimeout(()=>{b.innerHTML=rows.slice(0,12).join('');setTimeout(()=>{b.innerHTML=rows.join('');n.disabled=at===30},at%5?0:250)},40)};show();n.onclick=()=>{at++;show()}</script>`);
  const r = await collect({ rows: 'table tr', next: () => find('Next', 'button') });
  c.diagnostic(`${r.rows.length} rows in ${Math.round(r.ms)} ms, ${r.progress}`);
  assert.deepEqual(numbers({ rows: r.rows.slice(1) }), upTo(587));
  assert.deepEqual(r.rows[0], ['No', 'Name', 'Price'], 'the headline once');
  assert.equal(r.progress, 'page 30 of 30');
  assert.equal(r.value.note, undefined);
});

test('the same words on two pages are still two pages, and equal rows are all kept', async () => {
  await page(`<ul id=u></ul><a href="#" aria-label="more" id=n>\u203a</a><b id=c aria-current=page>1</b><script>let at=1;const show=()=>{u.innerHTML='<li>Paid</li>'.repeat(5);c.textContent=at;n.className=at===3?'disabled':''};show();n.onclick=(e)=>{e.preventDefault();at++;show()}</script>`);
  const r = await collect({ rows: 'li', next: () => document.querySelector('#n') });
  assert.equal(r.rows.length, 15);
});

test('real pages, one address after the other', async () => {
  await t.page.goto(`${t.base}/pages.html?p=1`);
  const r = await collect({ rows: '.row', next: () => document.querySelector('a.next') });
  assert.deepEqual(numbers(r), upTo(48));
});

test('more rows below: a button, scrolling, and a list that only keeps what is in view', async (c) => {
  await page(`<ul id=u></ul><button id=m>Load more</button><script>let k=0;const add=()=>{for(let i=0;i<25&&k<130;i++)u.insertAdjacentHTML('beforeend','<li>Row '+(++k)+'</li>');if(k>=130)m.remove()};add();m.onclick=()=>setTimeout(add,60)</script>`);
  assert.deepEqual(numbers(await collect({ rows: 'li', next: () => find('Load more') })), upTo(130));
  await page(`<style>li{height:60px}</style><ul id=u></ul><script>let k=0,busy=0;const add=()=>{for(let i=0;i<30&&k<200;i++)u.insertAdjacentHTML('beforeend','<li>Row '+(++k)+'</li>')};add();onscroll=()=>{if(!busy&&innerHeight+scrollY>document.body.scrollHeight-200){busy=1;setTimeout(()=>{add();busy=0},300)}}</script>`);
  assert.deepEqual(numbers(await collect({ rows: 'li' })), upTo(200));
  const recycled = (marks) => `<div id=v style="height:400px;overflow:auto;width:300px"><div id=h style="position:relative;height:${900 * 32}px"></div></div><script>
    const draw=()=>{const a=Math.max(0,Math.floor(v.scrollTop/32)-2);h.innerHTML='';for(let i=a;i<Math.min(900,a+18);i++)h.insertAdjacentHTML('beforeend','<div class=r ${marks ? "data-index='+i+'" : ''} style="position:absolute;height:32px;top:'+i*32+'px">'+(i%3?'Same':'Row '+(i+1))+'</div>')};draw();v.onscroll=()=>requestAnimationFrame(draw)</script>`;
  for (const marks of [true, false]) {
    await page(recycled(marks));
    const r = await collect({ rows: '.r' });
    c.diagnostic(`${r.rows.length} rows that come and go in ${Math.round(r.ms)} ms`);
    assert.equal(r.rows.length, 900);
    assert.deepEqual(numbers({ rows: r.rows.filter((x) => x !== 'Same') }), upTo(300).map((n) => (n - 1) * 3 + 1));
  }
});

test('it says when something may be missing', async () => {
  await page('<ul><li>One</li><li>Two</li></ul><p>1 - 2 of 40 <button>More</button></p>');
  const r = await collect({ rows: 'li', next: () => find('More') });
  assert.equal(r.rows.length, 2);
  assert.match(r.value.note, /may be more/);
  assert.match(r.value.note, /40, but 2/);
  await page('<ul><li>One</li><li>Two</li></ul><button>Next</button>');
  assert.match((await collect({ rows: 'li' })).value.note, /more pages/);
  await page('<p>nothing</p>');
  assert.match((await collect({ rows: 'li' })).error, /no rows/);
});

test('it goes on where it was stopped, and never from another page', async () => {
  const html = `<ul id=u></ul><button id=n>Next</button><script>${'let at=1;const show=()=>{u.innerHTML=Array.from({length:10},(_,i)=>"<li>Row "+((at-1)*10+i+1)+"</li>").join("");n.disabled=at===12};show();n.onclick=()=>{at++;setTimeout(show,40)}'}</script>`;
  const code = "(memory) => collecting({ rows: 'li', next: () => find('Next') }, memory)";
  // After so many clicks, or whenever it happens to be.
  for (const how of [{ times: 1 }, { times: 6 }, { seconds: 0.8 }]) {
    await page(html);
    const part = await runWatch(t, code, { stretch: 50, ...how });
    assert.ok(!part.done && part.rows.length > 0 && part.rows.length < 120, JSON.stringify(part));
    const rest = await runWatch(t, code, { memory: JSON.stringify({ ...JSON.parse(part.memory), resumed: true }), sign: part.sign });
    assert.deepEqual(numbers({ rows: part.rows.concat(rest.rows) }), upTo(120));
    assert.equal(rest.value.count, 120);
    // On its first page there is no wrong one yet.
    if (part.rows.length <= 10) continue;
    await page(html);
    const wrong = await runWatch(t, code, { memory: JSON.stringify({ ...JSON.parse(part.memory), resumed: true }), sign: part.sign });
    assert.match(wrong.error || '', /not where it was/);
  }
});

test('a stop in the middle leaves nothing out, and skipped pages are noticed', async (c) => {
  const html = `<p>594 orders</p><table><tbody id=b></tbody></table><p id=s></p><button id=n>Next</button><script>${row} let at=1;const show=()=>{b.innerHTML=Array.from({length:20},(_,i)=>row((at-1)*20+i+1)).join('');s.textContent='Page '+at+' of 30';n.disabled=at===30};show();n.onclick=()=>{n.disabled=true;setTimeout(()=>{at++;show()},40)}</script>`;
  const code = "(memory) => collecting({ rows: 'tr', next: () => find('Next') }, memory)";
  const goOn = (part) => runWatch(t, code, { memory: JSON.stringify({ ...JSON.parse(part.memory), resumed: true }), sign: part.sign, seconds: 40 });
  for (const stopAfter of [610, 1240]) {
    await page(html);
    const part = await runWatch(t, code, { stretch: 500, stopAfter });
    assert.ok(!part.done && !part.error && part.rows.length > 0 && part.rows.length < 600, JSON.stringify(part).slice(0, 300));
    const rest = await goOn(part);
    c.diagnostic(`stopped after ${stopAfter} ms with ${part.rows.length} rows`);
    assert.deepEqual(numbers({ rows: part.rows.concat(rest.rows) }), upTo(600));
    assert.equal(rest.value.note, undefined);
  }
  // Someone went on by hand in between.
  await page(html);
  const part = await runWatch(t, code, { times: 3 });
  await t.page.waitForTimeout(100);
  for (let i = 0; i < 3; i++) { await t.page.click('#n'); await t.page.waitForTimeout(80); }
  assert.match((await goOn(part)).error || '', /more than one page/);
});
