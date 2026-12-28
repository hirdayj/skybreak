// node --test browser-extension/test/e2e/each.test.mjs
// The same steps for each thing. All pages are made up.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';
import { runWatch } from './hands.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });
const page = (html) => t.page.goto(`${t.base}/x?html=${encodeURIComponent(html)}`);
const each = (items, steps, seconds = 30) => runWatch(t, `(memory) => stepping({ items: ${JSON.stringify(items)}, steps: ${steps}, from: 0, of: ${items.length} }, memory)`, { seconds });
const upTo = (n) => Array.from({ length: n }, (_, i) => i + 1);

test('the same steps for each thing, with a window that opens late, and one that is left out', async (c) => {
  await page(`<div id=l></div><dialog id=d><label>Label <input id=i></label><button id=s>Save</button></dialog><script>const done=[];window.done=done;
    for(let i=1;i<=40;i++)l.insertAdjacentHTML('beforeend','<p><b>Plant '+i+'</b> <button>Rename</button></p>');let now;
    l.onclick=(e)=>{if(e.target.localName==='button'){now=e.target.parentNode;setTimeout(()=>{i.value='old';d.showModal()},30)}};s.onclick=()=>{done.push(now.querySelector('b').textContent+'='+i.value);setTimeout(()=>d.close(),20)}</script>`);
  const items = upTo(40).map((n) => [`Plant ${n}`, `Bed ${n}`]).concat([['Plant 99', 'x']]);
  const r = await each(items, `(item) => [
    () => { const p = all('p').find((p) => text(p.querySelector('b')) === item[0]); return p ? p.querySelector('button') : 'skip'; },
    () => ({ into: field('Label'), type: item[1] }), () => find('Save'), () => !field('Label')]`);
  c.diagnostic(`40 windows in ${Math.round(r.ms)} ms`);
  assert.deepEqual(await t.page.evaluate(() => window.done), upTo(40).map((n) => `Plant ${n}=Bed ${n}`));
  assert.deepEqual(r.value, { count: 40, left: [40] });
});

test('a page for each thing, read and carried back', async (c) => {
  await t.page.goto(`${t.base}/pages.html?p=1`);
  const r = await each(upTo(12), `(n) => [{ open: 'pages.html?item=' + n }, () => ({ take: [n, text(document.querySelector('h1'))] })]`);
  c.diagnostic(`12 pages in ${Math.round(r.ms)} ms`);
  assert.ok(r.value, JSON.stringify(r));
  assert.deepEqual(r.rows, upTo(12).map((n) => [n, `Item ${n}`]));
  assert.ok(r.asked.every((a) => a.kind === 'open'));
  await t.page.goto(`${t.base}/pages.html?p=1`);
  const links = await each(upTo(5), `(n) => [() => all('.row a')[n - 1], () => ({ take: text(document.querySelector('h1')) }), { open: 'pages.html?p=1' }]`);
  assert.deepEqual(links.rows, upTo(5).map((n) => `Item ${n}`), 'never the page before');
  assert.match((await each([1], "() => [{ open: 'https://other.example/' }]")).error, /same site/);
});

test('a step that never works says where', async () => {
  await page('<button>A</button>');
  const r = await each(['a', 'b'], "(x) => [() => find('Nothing like it')]");
  assert.match(r.error, /step 1 .* number 1 of 2/);
});

test('a window that only takes clicks once it has faded in, and saves a moment later', async () => {
  await page(`<style>dialog{opacity:0;transition:opacity .15s}dialog.in{opacity:1}</style><div id=l></div><dialog id=d><input id=i aria-label=Tag><button id=s>Save</button></dialog><script>window.done=[];let now,ready;
    for(let i=1;i<=6;i++)l.insertAdjacentHTML('beforeend','<p><b>Jar '+i+'</b> <button>Label it</button></p>');
    l.onclick=(e)=>{if(e.target.localName!=='button'||d.open)return;now=e.target;ready=false;i.value='';d.showModal();setTimeout(()=>{d.classList.add('in');ready=true},120)};
    s.onclick=()=>{if(!ready)return;ready=false;setTimeout(()=>{done.push(now.parentNode.querySelector('b').textContent+'='+i.value);d.classList.remove('in');setTimeout(()=>d.close(),150)},130)}</script>`);
  const r = await each(upTo(6), `(n) => [() => all('p')[n - 1].querySelector('button'), () => ({ into: field('Tag'), type: 'plum' }), () => find('Save')]`);
  assert.ok(r.value, JSON.stringify(r));
  // It ends when the last one is really there, not when the last click was made.
  assert.deepEqual(await t.page.evaluate(() => [window.done, document.querySelector('dialog').open]), [upTo(6).map((n) => `Jar ${n}=plum`), false]);
});

test('a form that saves for a moment and then empties itself, with and without saying so', async () => {
  for (const says of [true, false]) {
    await page(`<form id=f><label>Name <input name=who></label><label><input type=radio name=size value=S> Small</label><label><input type=radio name=size value=L> Large</label><button id=b>Add</button></form><script>window.done=[];
      f.onsubmit=(e)=>{e.preventDefault();const x=[f.who.value,f.size.value];if(!x[0]||!x[1]){done.push('refused');return}${says ? "b.disabled=true;b.textContent='Saving…';" : ''}setTimeout(()=>{done.push(x.join(' '));f.reset();b.disabled=false;b.textContent='Add'},120)}</script>`);
    const r = await each(upTo(8), `(n) => [() => ({ into: field('Name'), type: 'Fern ' + n }), () => field(n % 2 ? 'Small' : 'Large'), () => find('Add')]`);
    assert.ok(r.value, JSON.stringify(r));
    assert.deepEqual(await t.page.evaluate(() => window.done), upTo(8).map((n) => `Fern ${n} ${n % 2 ? 'S' : 'L'}`), says ? 'says so' : 'says nothing');
  }
});
