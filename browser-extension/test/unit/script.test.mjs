// The language scripts are written in: the part of ScriptRunner.swift between its two marks, run in Node's own JavaScript.
// On the Mac the same text runs in JavaScriptCore.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const swift = fs.readFileSync(new URL('../../../Sources/SkybreakPage/ScriptRunner.swift', import.meta.url), 'utf8');
const prelude = swift.split('// PRELUDE START')[1].split('// PRELUDE END')[0].split('#"""')[1].split('"""#')[0];

const TABS = [
  { id: 1, title: 'Mugs', site: 'shop.example', front: true, minutes: 0 }, { id: 2, title: 'Shoes', site: 'shop.example', front: false, minutes: 90 },
  { id: 3, title: 'News', site: 'news.example', front: false, minutes: 300 }
];
function run(code, answers = {}) {
  const calls = [];
  const context = vm.createContext({
    __call: (name, input) => {
      calls.push([name, ...JSON.parse(input)]);
      const answer = answers[name];
      if (answer === 'stop') return '{"stop":true}';
      if (answer instanceof Error) return JSON.stringify({ ok: false, error: answer.message });
      return JSON.stringify({ ok: true, value: answer === undefined ? null : answer });
    }
  }, { microtaskMode: 'afterEvaluate' });
  vm.runInContext(prelude, context);
  context.__code = code;
  vm.runInContext('__run(__code)', context);
  return { calls, result: JSON.parse(vm.runInContext('__result()', context)), context };
}

test('one line closes a whole list in one call', () => {
  for (const code of ['closeTabs(tabs().filter(t => !t.front))', 'closeTabs(tabs.filter((t) => !t.front));', 'const old = tabs().filter(t => t.minutes > 30)\ncloseTabs(old)',
    'return closeTabs(tabs().filter(t => !t.front))', 'await closeTabs((await tabs()).filter(t => !t.front).map(t => t.id))', 'closeTabs(new Set(tabs().filter(t => !t.front)))']) {
    const { calls, result } = run(code, { tabs: TABS });
    assert.deepEqual(calls.filter((c) => c[0] === 'closeTabs'), [['closeTabs', [2, 3]]], code);
    assert.ok(!result.error, `${code}: ${result.error}`);
  }
});

test('a value comes back, an empty list calls nothing', () => {
  assert.equal(run('tabs().map(t => t.title)', { tabs: TABS }).result.value, '["Mugs","Shoes","News"]');
  assert.equal(run('let n = 0; for (const t of tabs()) n += t.minutes; n', { tabs: TABS }).result.value, '390');
  assert.equal(run('async function f() { return tabs().length } return await f()', { tabs: TABS }).result.value, '3');
  assert.deepEqual(run('closeTabs(tabs().filter(t => t.minutes > 9000))', { tabs: TABS }).calls.map((c) => c[0]), ['tabs']);
  assert.equal(run('closeTabs([2])').result.value, null);
});

test('things on a page keep the tab they are from', () => {
  const page = { title: 'Shop', controls: [{ id: 'e4', role: 'link', name: 'Mug', href: 'https://shop.example/1', tab: 7 }, { id: 'e5', role: 'textbox', name: 'Note', tab: 7 }] };
  const { calls } = run("const p = page(); type(p.controls.find(c => c.name === 'Note'), 'hi'); click('e4'); openTabs(p.controls.filter(c => c.href)); clickAll([p.controls[0]])", { page });
  assert.deepEqual(calls.slice(1), [['type', 'e5', 'hi', 7], ['click', 'e4', null, null], ['openTabs', ['https://shop.example/1']], ['clickAll', ['e4'], null, 7]]);
  assert.deepEqual(run("inPage(() => document.title, 'reads')", { inPage: '["a"]' }).calls, [['inPage', '(() => document.title)()', 'reads']]);
  assert.equal(run('inPage(() => 1)[0]', { inPage: '["a"]' }).result.value, 'a');
});

test('a stop ends it, also when the script tries to catch it, and errors are said plainly', () => {
  assert.deepEqual(run('tabs(); say("no")', { tabs: 'stop' }).result, { stopped: true });
  const stubborn = run('try { tabs() } catch (e) {} try { closeTabs([1]) } catch (e) {} "done"', { tabs: 'stop', closeTabs: 'stop' });
  assert.equal(stubborn.calls.length, 2);
  assert.equal(run('click("e1")', { click: new Error('that is not on the page') }).result.error, 'that is not on the page');
  assert.match(run('closeTabs(tabs(').result.error, /./);
  assert.equal(run('closeTabs(tabs(').calls.length, 0);
});

test('nothing but the tools is there', () => {
  for (const name of ['fetch', 'XMLHttpRequest', 'require', 'process', '__call', 'WebSocket']) assert.equal(run(`typeof ${name}`).result.value, 'undefined', name);
});

test('a watch and a script in the page get what they need along', () => {
  const { calls } = run("watch((memory, names) => find(names[0]), 'Finds them', { times: 3, data: ['a\\'b'] }); inPage((n) => n.length, 'counts', { data: [1, 2] }); outline()", { inPage: '2', watch: 3 });
  assert.equal(calls[0][0], 'watch');
  assert.deepEqual(calls[0].slice(2), ['Finds them', { times: 3 }]);
  const look = vm.runInNewContext(calls[0][1], { find: (x) => x });
  assert.equal(look({}), "a'b");
  assert.equal(vm.runInNewContext(calls[1][1]), 2);
  assert.deepEqual(calls[2], ['outline']);
});

test('long lists are cut into parts, and what a page gives back stays in the script', () => {
  const list = Array.from({ length: 450 }, (_, i) => [`Fern ${i}`]);
  const { calls, result } = run(`const rows = collect({ rows() { return all('tr') }, next: 'a.next' }, 'Collect'); const r = each(${JSON.stringify(list)}, (item, i) => [() => find(item[0]), () => ({take: i})], 'Water'); paste(rows); paste([{a: 1, b: null}]); paste('one'); [rows.note, r.done, r.left.length, r.taken.length]`,
    { collect: { rows: [['a', 2]], note: 'more' }, each: { count: 10, left: [3], rows: [1] } });
  assert.equal(result.value, '["more",30,3,3]', JSON.stringify(result));
  assert.deepEqual(calls.map((c) => c[0]), ['collect', 'each', 'each', 'each', 'paste', 'paste', 'paste']);
  assert.deepEqual(calls.slice(1, 4).map((c) => [c[3].items.length, c[3].of, c[3].chain]), [[200, 450, '1'], [200, 450, '1'], [50, 450, '1']]);
  assert.deepEqual(calls.slice(4).map((c) => c[1]), [[['a', '2']], [['1', '']], 'one']);
  const seen = vm.runInNewContext(calls[0][1], { collecting: (how) => how, all: (x) => [x] })({});
  assert.equal(seen.rows()[0], 'tr'); assert.equal(seen.next(), 'a.next');
  const steps = vm.runInNewContext(calls[2][1], { stepping: (how) => how, find: (x) => x })({});
  assert.deepEqual([steps.from, steps.of, steps.steps(steps.items[0], 200)[0]()], [200, 450, 'Fern 200']);
});

test('a passage can be held across scripts without echoing it or sending it', () => {
  const body = 'Review Δ\n\n' + 'Long feedback '.repeat(800);
  const page = { text: 'Other reply\nPI\n' + body + '\nEarlier' };
  const saved = run("hold(page().text.split('PI\\n')[1].split('\\nEarlier')[0]); switchTo(8)", { page });
  assert.deepEqual(saved.calls, [['page'], ['hold', body], ['switchTo', 8]]);
  assert.equal(saved.result.value, null);
  assert.deepEqual(run('pasteHeld()').calls, [['pasteHeld']]);
  assert.deepEqual(run('pasteHeld(); press("Enter")', { pasteHeld: 'stop' }).calls, [['pasteHeld']]);
});
