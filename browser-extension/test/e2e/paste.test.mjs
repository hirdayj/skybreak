// node --test browser-extension/test/e2e/paste.test.mjs
// Pasting a lot at once, the way a hand would, and counting what arrived. All pages are made up.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';

let t, board;
before(async () => {
  t = await start();
  await t.context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: t.base });
  // Stands in for the Mac's clipboard, which the app fills.
  board = await t.context.newPage();
  await board.goto(`${t.base}/shop.html`);
}, { timeout: 60000 });
after(async () => { if (t) await t.close(); });
const page = async (html) => { await t.page.bringToFront(); await t.page.goto(`${t.base}/x?html=${encodeURIComponent(html)}`); };
const rows = Array.from({ length: 1240 }, (_, i) => [`${i + 1}`, `Item ${i % 9}`, `${i * 3}.50`]);
const put = async (rows, before = '') => {
  await board.bringToFront();
  await board.evaluate(async ([rows, before]) => {
    const text = before + rows.map((r) => r.join('\t')).join('\n'), html = '<table>' + rows.map((r) => '<tr>' + r.map((c) => `<td>${c}</td>`).join('') + '</tr>').join('') + '</table>';
    await navigator.clipboard.write([new ClipboardItem({ 'text/plain': new Blob([text], { type: 'text/plain' }), 'text/html': new Blob([html], { type: 'text/html' }) })]);
  }, [rows, before]);
  await t.page.bringToFront();
};
const ends = [rows[0].join(''), rows.at(-1).join('')];

test('a big table lands in an editor, complete', async (c) => {
  await page('<div contenteditable style="width:600px;height:300px;overflow:auto"><p>Notes</p></div><input value="search">');
  await t.app.ask('pasteSpot').then((s) => { assert.equal(s.kind, 'editor'); assert.equal(s.newLine, true); });
  await put(rows);
  const start = performance.now(), r = await t.app.ask('paste', { ends });
  c.diagnostic(`1,240 rows in ${Math.round(performance.now() - start)} ms`);
  assert.deepEqual([r.changed, r.rows, r.ends], [true, 1240, true]);
  assert.match(await t.page.evaluate(() => document.querySelector('[contenteditable]').innerText), /^Notes/);
});

test('and in a plain field, after what is there', async () => {
  await page('<textarea style="width:400px;height:200px">First</textarea>');
  const spot = await t.app.ask('pasteSpot');
  assert.deepEqual([spot.kind, spot.newLine], ['text', true]);
  await put(rows, '\n');
  const r = await t.app.ask('paste', { ends });
  assert.deepEqual([r.lines, r.ends], [1240, true]);
  assert.ok((await t.page.evaluate(() => document.querySelector('textarea').value)).startsWith('First\n1\tItem 0'));
});

test('a page that does something else with it is noticed', async () => {
  await page('<textarea style="width:400px;height:200px"></textarea><script>document.querySelector("textarea").onpaste=(e)=>{e.preventDefault();e.target.value=e.clipboardData.getData("text").split("\\n").slice(0,100).join("\\n")}</script>');
  await t.app.ask('pasteSpot'); await put(rows);
  const short = await t.app.ask('paste', { ends });
  assert.deepEqual([short.changed, short.lines, short.ends], [true, 100, false]);
  await page('<textarea style="width:400px;height:200px"></textarea><script>document.querySelector("textarea").onpaste=(e)=>e.preventDefault()</script>');
  await t.app.ask('pasteSpot');
  assert.equal((await t.app.ask('paste', { ends })).changed, false);
});

test('one line, no place, and never a password', async () => {
  await page('<input id=a autofocus style="width:300px;height:30px">');
  await t.page.focus('#a');
  assert.equal((await t.app.ask('pasteSpot')).kind, 'line');
  await page('<p>Nothing here</p>');
  await assert.rejects(t.app.ask('pasteSpot'), /no big field/);
  await page('<input type=password id=p><textarea style="width:400px;height:200px"></textarea>');
  await t.page.focus('#p');
  await assert.rejects(t.app.ask('pasteSpot'), /password/);
  await assert.rejects(t.app.ask('paste', {}), /password/);
});

test('a page that draws its own text gives it away by copying', async () => {
  await page(`<canvas id=c width=1100 height=700></canvas><div id=k contenteditable style="position:absolute;width:1px;height:1px;opacity:0"></div><script>
    c.getContext('2d').fillText('drawn',50,50);let all=false;k.focus();document.addEventListener('keydown',(e)=>{if((e.ctrlKey||e.metaKey)&&e.key==='a'){all=true;e.preventDefault()}});
    document.addEventListener('copy',(e)=>{e.clipboardData.setData('text/plain',all?'a\\tb\\n1\\t2':'one');e.preventDefault()});document.addEventListener('paste',(e)=>{window.got=e.clipboardData.getData('text/plain');e.preventDefault()})</script>`);
  assert.equal((await t.app.ask('pasteSpot')).kind, 'drawn');
  await t.app.ask('copyAll');
  assert.equal(await t.page.evaluate(() => navigator.clipboard.readText()), 'a\tb\n1\t2');
  await t.page.evaluate(() => document.getElementById('k').focus());
  assert.equal((await t.app.ask('paste', {})).unseen, true);
  assert.equal(await t.page.evaluate(() => window.got), 'a\tb\n1\t2');
});

test('writing into a page that draws its own text works without a click in it first', async () => {
  // Built as big editors are: a picture of the text, and a tiny field in a frame that catches the keys.
  await page(`<input id=title value=Letter><canvas id=c width=1100 height=700></canvas><iframe id=f style="position:absolute;top:-9000px;width:1px;height:1px"></iframe><script>
    c.getContext('2d').fillText('drawn',50,50);const d=f.contentDocument;d.body.innerHTML='<div contenteditable style="width:1px;height:1px"></div>';
    d.addEventListener('paste',(e)=>{window.got=[e.clipboardData.getData('text/plain'),e.clipboardData.getData('text/html').includes('<li>')];e.preventDefault()})</script>`);
  await t.page.evaluate(async () => {
    document.activeElement.blur();
    const item = (type, words) => new Blob([words], { type });
    await navigator.clipboard.write([new ClipboardItem({ 'text/plain': item('text/plain', '1. Milk'), 'text/html': item('text/html', '<ol><li>Milk</li></ol>') })]);
  });
  assert.equal((await t.app.ask('pasteSpot')).kind, 'drawn');
  assert.equal((await t.app.ask('paste', {})).unseen, true);
  assert.deepEqual(await t.page.evaluate(() => window.got), ['1. Milk', true]);
});
