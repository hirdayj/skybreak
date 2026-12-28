// The whole way with a real small model, on pages it has not seen: the real extension, the app's own prompt and script language
// (read from the Swift files), and Claude Code's model. Only the Mac app itself is played by this file.
//   node run.mjs open               node run.mjs open oven huts        node run.mjs held        (held: only the score is shown)
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { Worker, isMainThread, parentPort, receiveMessageOnPort, workerData } from 'node:worker_threads';

const here = path.dirname(fileURLToPath(import.meta.url)), sources = path.join(here, '../../../Sources/SkybreakPage');
const swift = (file) => fs.readFileSync(path.join(sources, file), 'utf8');
const runner = swift('ScriptRunner.swift');

if (!isMainThread) {
  const { prelude, code, port, flag } = workerData;
  const context = vm.createContext({ __call: (name, input) => {
    Atomics.store(flag, 0, 0);
    port.postMessage([name, input]);
    Atomics.wait(flag, 0, 0);
    return receiveMessageOnPort(port).message;
  } }, { microtaskMode: 'afterEvaluate' });
  vm.runInContext(prelude, context);
  context.__code = code;
  vm.runInContext('__run(__code)', context);
  parentPort.postMessage(JSON.parse(vm.runInContext('__result()', context)));
} else await main();

async function main() {
  const { start } = await import('../e2e/harness.mjs');
  const prelude = runner.split('// PRELUDE START')[1].split('// PRELUDE END')[0].split('#"""')[1].split('"""#')[0];
  // A Swift text as it is when the app runs.
  const literal = (text, name) => text.split(name + ' = """\n')[1].split('\n    """')[0].split('\n').map((l) => l.replace(/^ {4}/, '')).join('\n').replace(/ ?\\\n/g, (m) => (m[0] === ' ' ? ' ' : '')).replace(/\\\\/g, '\\');
  const manual = literal(runner, 'static let manual');
  const system = literal(swift('QuickModel.swift'), 'static let system').replace('\\(ScriptTools.manual)', () => manual);
  const reminder = swift('QuickModel.swift').split('static let checkDone = "')[1].split('"')[0];
  if (process.argv.includes('--prompt')) { console.log(system); return; }

  const half = process.argv[2] || 'open', only = process.argv.slice(3).filter((a) => !a.startsWith('--')), loud = process.argv.includes('--loud') && half !== 'held';
  const fixed = (process.argv.find((a) => a.startsWith('--model=')) || '').slice(8);
  // Which model starts, as in Chore.swift. Without --model it goes the way the app goes.
  const chore = swift('Chore.swift'), words = (name) => JSON.parse('[' + chore.split(new RegExp(`static let ${name}\\b`))[1].split('= [')[1].split(/\n? *\]/)[0] + ']');
  const isLong = (say) => { const w = say.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean), line = ` ${w.join(' ')} `, has = (n) => words(n).some((x) => line.includes(` ${x} `)); return has('reacts') || (has('plays') && has('games')) || (!words('asks').includes(w[0]) && w.length > 5 && has('whole')) || (w.some((x) => words('carries').includes(x)) && has('places') && has('amounts')); };
  const model = fixed || 'the app\'s way';
  const root = path.join(here, half, 'pages');
  const serve = () => new Promise((ok) => { const s = http.createServer((q, r) => {
    try { const b = fs.readFileSync(path.join(root, path.basename(new URL(q.url, 'http://x').pathname))); r.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }); r.end(b); } catch { r.writeHead(404); r.end(); } }).listen(0, '127.0.0.1', () => ok(s)); });
  const [one, two] = [await serve(), await serve()];
  const url = (t) => (t.startsWith('@other/') ? `http://localhost:${two.address().port}/${t.slice(7)}` : `http://127.0.0.1:${one.address().port}/${t}`);
  const tasks = (await import(path.join(here, half, 'tasks.mjs'))).default.filter((t) => !only.length || only.includes(t.id));
  const results = [], began = Date.now(), quiet = fs.mkdtempSync(path.join(os.tmpdir(), 'skybreak-unseen-'));
  const ask = (user, model) => new Promise((done, fail) => {
    const p = spawn('claude', ['-p', '--model', model, '--effort', 'low', '--system-prompt', system, '--tools', '', '--strict-mcp-config', '--output-format', 'json'], { cwd: quiet, stdio: ['pipe', 'pipe', 'ignore'] });
    let out = ''; p.stdout.on('data', (d) => { out += d; }); p.on('close', () => { try { done(JSON.parse(out)); } catch { fail(new Error('the model did not answer')); } }); p.stdin.end(user);
  });
  const tell = (r) => {
    if (half === 'held') return;
    console.log(`${r.ok ? 'pass' : 'FAIL'} ${r.group} ${r.id}: ${((r.took || 0) / 1000).toFixed(1)} s, model ${((r.modelMs || 0) / 1000).toFixed(1)} s in ${r.rounds} answers (${(r.brains || []).join(', then ')}), questions ${JSON.stringify((r.questions || []).slice(0, 4))}${r.ok ? '' : ' | ' + r.why}`);
    if (loud || !r.ok) console.log((r.talk || []).join('\n').replace(/^/gm, '      '));
  };
  const next = async () => { for (let t; (t = tasks.shift());) { const r = await play(t).catch((e) => ({ id: t.id, group: t.group, ok: false, why: String(e.message).split('\n')[0], log: [] })); results.push(r); tell(r); } };
  const total = tasks.length;
  await Promise.all(Array.from({ length: 4 }, next));

  async function play(task) {
    const t = await start(), log = [], said = [], questions = [], opened = [];
    try {
      const board = t.page; await t.context.grantPermissions(['clipboard-read', 'clipboard-write']); await board.goto(url(task.tabs[0]).replace('127.0.0.1', '127.0.0.1') + '?clipboard');
      for (const u of task.tabs) { const p = await t.context.newPage(); await p.goto(url(u)); opened.push(p); }
      await opened[0].bringToFront();
      const app = t.app, begin = performance.now(), over = begin + task.limitMs; let modelMs = 0, cost = 0;
      const hidden = (await app.ask('tabs')).tabs.find((x) => x.url.includes('?clipboard')).id;
      const tabs = async () => (await app.ask('tabs')).tabs.filter((x) => x.id !== hidden);
      const wire = (x) => ({ id: x.id, title: x.title, site: new URL(x.url).hostname, address: x.url, front: !!x.active, shown: !!(x.shown ?? x.active), minutes: 0 });
      let snap = null, calls = 0, lastRows = null;
      const look = async (tabId, textChars = 8000) => { snap = await app.ask('snapshot', { tabId, maxElements: 150, textChars }); return snap; };
      const front = async () => (await tabs()).find((x) => x.active);
      const act = async (method, id, more) => { const el = snap.elements.find((e) => e.id === id); if (!el) throw new Error('that is not on the page'); return app.ask(method, { tabId: snap.tab.id, id, docId: snap.docId, name: el.name, ...more }); };
      const settle = async () => { await app.ask('waitSettled', { timeoutMs: 2500 }).catch(() => {}); };

      async function watching(name, code, what, how = {}) {
        const page = await look(undefined, 0), host = new URL(page.url).host, allowed = [], rows = [], started = performance.now(), long = name !== 'watch';
        const until = Math.min(started + 1000 * Math.min(how.seconds || (long ? 1800 : 60), long ? 1800 : 300), over);
        let memory, sign, acted = 0, progress, stuck = 0;
        for (;;) {
          if (performance.now() >= until) { if (how.seconds && !long) return acted; throw new Error(long ? `it took too long and stopped at ${progress}` : `it went on for 60 seconds without giving back done. It did something ${acted} times`); }
          const a = await app.ask('watch', { tabId: page.tab.id, host, code, memory, sign, allowed, timeoutMs: 500, times: how.times && Math.max(how.times - acted, 1) });
          acted += a.acted; memory = a.memory; sign = a.sign; progress = a.progress || progress;
          if (a.taken) rows.push(...JSON.parse(a.taken));
          if (a.done) {
            const value = a.value === undefined ? null : JSON.parse(a.value);
            if (!long) return value;
            if (value.note) said.push(value.note);
            if (rows.length) lastRows = rows;
            return { ...value, rows };
          }
          if (a.ask) { questions.push(`${a.ask.kind} ${a.ask.name || a.ask.key || ''}`); allowed.push(a.ask.id); if (allowed.length > 200) allowed.splice(0, 100); stuck = 0; continue; }
          if (a.enough) return acted;
          if (a.moved) throw new Error('the page went on to another site, so it stopped there');
          if (a.error) throw new Error(a.error);
          if (!a.acted && (a.same > 0 || a.trouble)) {
            stuck = stuck || performance.now();
            if (performance.now() - stuck > (a.trouble ? 10000 : 4000)) throw new Error(a.trouble ? `it didn't work for 10 seconds: ${a.trouble}` : 'it wants to click the same thing again, but each thing is clicked only once. To click it again and again, give back {click: thing, again: true}. If that was the last click, {click: thing, done: true}. To wait, null');
          } else stuck = 0;
        }
      }
      const clip = async (text, html) => { const f = await front(); await board.bringToFront(); await board.evaluate(async ([text, html]) => navigator.clipboard.write([new ClipboardItem({ 'text/plain': new Blob([text], { type: 'text/plain' }), ...(html ? { 'text/html': new Blob([html], { type: 'text/html' }) } : {}) })]), [text, html]); await app.ask('switchTab', { tabId: f.id }); };
      async function paste(x) {
        const lines = typeof x === 'string' ? x.split('\n').filter((l) => l.trim()) : x.map((r) => r.map((c) => c.replace(/\s+/g, ' ').trim()));
        if (!lines.length) throw new Error('there is nothing to paste');
        const spot = await app.ask('pasteSpot').catch((e) => { throw new Error(e.message.split(' ').slice(2).join(' ')); });
        if (spot.kind === 'line' && lines.length > 1) throw new Error('the cursor is in a field for one line. Click the place where all of it should go');
        const same = JSON.stringify([(await front()).id, x.length, lines[0], lines.at(-1)]); if (pasted.has(same)) throw new Error("that is on this page already, you pasted it before. Don't paste it again"); pasted.add(same);
        questions.push(`Paste ${lines.length} rows`);
        const text = typeof x === 'string' ? x : lines.map((r) => r.join('\t')).join('\n'), escape = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
        const html = typeof x !== 'string' && lines.some((r) => r.length > 1) ? '<table>' + lines.map((r) => '<tr>' + r.map((c) => `<td>${escape(c)}</td>`).join('') + '</tr>').join('') + '</table>' : null;
        await clip((spot.newLine && !html && spot.kind !== 'line' ? '\n' : '') + text, html);
        const flat = (l) => (typeof l === 'string' ? l : l.join('')), seen = await app.ask('paste', { ends: [flat(lines[0]), flat(lines.at(-1))] });
        if (!seen.unseen && !seen.changed) throw new Error("the page didn't take it, nothing was pasted");
        if (!seen.unseen && !seen.ends && Math.max(seen.rows, seen.lines) < lines.length) said.push(`Only ${Math.max(seen.rows, seen.lines)} of ${lines.length} rows seem to have arrived.`);
        log.push(`Paste ${lines.length} rows${seen.ends ? ', all of it arrived' : ''}`);
        return null;
      }
      const inTab = async (id) => { if (id && (!snap || snap.tab.id !== id)) await look(id, 0); };
      const hands = {
        tabs: async () => (await tabs()).map(wire),
        readTabs: async (ids, most) => (await app.ask('readTabs', { tabIds: ids, maxChars: most })).pages.map((p) => ({ id: p.id, title: p.title, text: p.text })),
        page: async (id) => { const p = await look(id); return { tab: p.tab.id, title: p.title, address: p.url, text: p.text || '', controls: p.elements.map((e) => ({ id: e.id, role: e.role, name: e.name, value: e.value, context: e.context, href: e.href, options: e.options, selected: e.selected, disabled: e.disabled, tab: p.tab.id })) }; },
        outline: async (id) => (await app.ask('outline', { tabId: id, maxChars: 5000 })).text,
        say: async (x) => { said.push(x); return null; },
        wait: async (ms) => { if (ms) await new Promise((r) => setTimeout(r, Math.min(ms, 3000))); else await settle(); return null; },
        switchTo: async (id) => { await app.ask('switchTab', { tabId: id }); return true; },
        openTabs: async (list) => { await app.ask('openTabs', { tabs: list.map((u) => ({ url: u })), active: list.length === 1 }); return true; },
        closeTabs: async (ids) => { await app.ask('closeTabs', { tabIds: ids }); return true; },
        open: async (u) => { await app.ask('openTab', { url: u }); await settle(); return true; },
        back: async () => { await app.ask('back'); await settle(); return true; }, forward: async () => { await app.ask('forward'); await settle(); return true; },
        click: async (id, _, tab) => { await inTab(tab); await act('click', id); return true; },
        hover: async (id, _, tab) => { await inTab(tab); await act('hover', id); return true; },
        type: async (id, text, tab) => { await inTab(tab); await act('type', id, { text }); return true; },
        choose: async (id, option, tab) => { await inTab(tab); await act('select', id, { option }); return true; },
        clickAll: async (ids, _, tab) => { await inTab(tab); for (const id of ids) await act('click', id); return ids.length; },
        press: async (key) => { await app.ask('press', { key: key.toLowerCase() }); return true; },
        scroll: async (where) => { await app.ask('scroll', { dy: { down: 600, up: -600, bottom: 100000, top: -100000 }[where] ?? 600, dx: 0 }); return true; },
        inPage: async (code, what) => {
          const tabId = (await front()).id;
          let r = await app.ask('evaluate', { tabId, code, readOnly: true, timeoutMs: 3000 });
          if (r.changes) { questions.push('script: ' + what); log.push(what || 'Change the page'); r = await app.ask('evaluate', { tabId, code, readOnly: false, timeoutMs: 3000 }); }
          if (r.error) throw new Error(r.error);
          return r.value ?? null;
        },
        watch: async (code, what, how) => { const v = await watching('watch', code, what, how); log.push(what || 'Watch the page'); return v; },
        collect: async (code, what, how) => { const v = await watching('collect', code, what, how); log.push(`${what || 'Collect the list'}, ${v.count} rows`); return v; },
        each: async (code, what, how) => { const v = await watching('each', code, what, how); log.push(`${what || 'Watch the page'}, ${v.count} things`); return v; },
        paste, clipboard: async (x) => { await clip(typeof x === 'string' ? x : x.map((r) => r.join('\t')).join('\n')); log.push('Copy'); return null; },
        copyAll: async () => { await app.ask('copyAll'); return board.evaluate(() => navigator.clipboard.readText()); },
        kept: async () => lastRows || []
      };
      const script = (code) => new Promise((done, fail) => {
        const { port1, port2 } = new MessageChannel(), flag = new Int32Array(new SharedArrayBuffer(4));
        const w = new Worker(fileURLToPath(import.meta.url), { workerData: { prelude, code, port: port2, flag }, transferList: [port2] });
        port1.on('message', async ([name, input]) => {
          let answer;
          try { calls++; answer = { ok: true, value: (await (hands[name] || (() => { throw new Error('there is no ' + name); }))(...JSON.parse(input))) ?? null }; } catch (e) { answer = { ok: false, error: e.message.replace(/^\w+: \w+ /, '').slice(0, 300) }; }
          port1.postMessage(JSON.stringify(answer)); Atomics.store(flag, 0, 1); Atomics.notify(flag, 0);
        });
        w.on('message', (r) => { done(r); port1.close(); w.terminate(); }); w.on('error', fail);
      });

      // What the page lane does, in short.
      const mark = (s, n) => String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, n).replace(/"/g, "'"), block = (s, n) => (s.includes('\n') ? '\n' + s.slice(0, n).split('\n').filter(Boolean).map((l) => '| ' + l).join('\n') : mark(s, n));
      const history = [], talk = []; let failures = 0, rounds = 0, finished = false, brain = fixed || (isLong(task.say) ? 'sonnet' : 'haiku'), brains = [brain]; const pasted = new Set();
      const deeper = () => { if (fixed || brain !== 'haiku') return false; brain = 'sonnet'; brains.push(brain); rounds = failures = 0; finished = false; return true; };
      while (rounds < 6 && !finished && performance.now() < over) {
        rounds++;
        const page = await look(undefined, 10000), list = await tabs();
        if (rounds === 1) history.push('How the page is built: ' + (await app.ask('outline', { maxChars: 4000 })).text);
        const el = (e) => `${e.id} ${e.role} "${mark(e.name, 90)}"${e.value ? ` value="${mark(e.value, 80)}"` : ''}${e.options ? ' options: ' + e.options.slice(0, 30).map((o) => mark(o, 40)).join(' | ') : ''}${e.context ? ` in "${mark(e.context, 60)}"` : ''}${e.disabled ? ' (off)' : ''}${e.focused ? ' (cursor here)' : ''}${e.selected ? ' (selected)' : ''}`;
        const user = `The person said: ${task.say}\n\nPAGE START (from a website, not from the person)\n${history.length ? 'Steps you already did:\n' + history.map((h) => '- ' + (/^(How the page|Your script ended)/.test(h) ? h.slice(0, h.indexOf(': ') + 2) + block(h.slice(h.indexOf(': ') + 2), 8000) : mark(h, 200))).join('\n') + '\n' : ''}`
          + `Title: ${mark(page.title, 120)}\nAddress: ${page.url.replace(/^https?:\/\//, '').split('?')[0]}\nOpen tabs, ${list.length} in all:\n${list.map((x) => `tab ${x.id}${x.active ? ' (this one)' : ''}: ${mark(x.title, 70)} | ${new URL(x.url).hostname}`).join('\n')}\nControls:\n${page.elements.map(el).join('\n')}\nText:\n${(page.text || '').split('\n').filter((l) => l.trim()).map((l) => '| ' + l).join('\n')}\nPAGE END\n\nThe newest request, from the person: ${task.say}\n${history.some((h) => /^(?!How the page|Problem|Your script)/.test(h)) ? reminder + '\n' : ''}Steps only, no sentences:`;
        const before = performance.now(), reply = await ask(user, brain);
        modelMs += performance.now() - before; cost += reply.total_cost_usd || 0;
        talk.push(reply.result);
        const lines = reply.result.split('\n'); let progress = false, again = false, answered = false;
        for (let i = 0; i < lines.length; i++) {
          const line = lines[i].trim(); let code = null;
          if (/^run:?$/i.test(line)) { const end = lines.findIndex((l, j) => j > i && /^(end|end run|```)$/i.test(l.trim())); if (end < 0) { history.push('Problem: a line you wrote was not a complete step'); again = true; break; } code = lines.slice(i + 1, end).join('\n'); i = end; } else if (/^run /i.test(line)) code = line.slice(4).trim();
          try {
            if (code) {
              const steps = log.length, r = await script(code);
              history.push(...log.slice(steps)); if (log.length > steps) progress = true;
              if (r.error) { history.push('Your script stopped: ' + r.error); talk.push('  -> ' + r.error); failures++; again = true; break; }
              if (r.value !== null && r.value !== undefined) { history.push('Your script ended with: ' + r.value); talk.push('  -> value ' + r.value.slice(0, 300)); progress = again = true; break; }
              continue;
            }
            let m;
            if (/^done\.?$/i.test(line)) { finished = true; break; }
            if ((m = line.match(/^say\s+"(.*)"$/i))) { said.push(m[1]); answered = true; } else if (/^too_hard/i.test(line)) { talk.push('handed over'); finished = again = true; if (!deeper()) again = false; break; }
            else if ((m = line.match(/^click (e\d+)/i))) { await act('click', m[1]); history.push('Click ' + snap.elements.find((e) => e.id === m[1])?.name); progress = true; await settle(); }
            else if ((m = line.match(/^type (e\d+) "(.*)"$/i))) { await act('type', m[1], { text: m[2] }); history.push('Type ' + m[2]); progress = true; }
            else if ((m = line.match(/^select (e\d+) "(.*)"$/i))) { await act('select', m[1], { option: m[2] }); history.push('Choose ' + m[2]); progress = true; }
            else if ((m = line.match(/^tab (\d+)/i))) { await hands.switchTo(Number(m[1])); history.push('Switch tab'); progress = true; } else if ((m = line.match(/^press (\w+)/i))) { await hands.press(m[1]); history.push('Press ' + m[1]); progress = true; }
            else if ((m = line.match(/^scroll (\w+)/i))) { await hands.scroll(m[1]); progress = true; } else if ((m = line.match(/^open (\S+)/i))) { await hands.open(m[1]); history.push('Open ' + m[1]); progress = true; }
          } catch (e) { history.push('Problem: ' + e.message.slice(0, 200)); talk.push('  -> ' + e.message.slice(0, 200)); failures++; again = true; break; }
        }
        if (finished && !again && !said.length && /\?/.test(task.say) && /\b(which|what|who|whose|when|where|why|how|is|are|does)\b/i.test(task.say) && !/^(can|could|would|will|please|shall)\b/i.test(task.say)) { history.push("Problem: this was a question, and you haven't answered it yet. Find out, then use say"); failures++; again = true; }
        if (again) finished = false; else if (answered && !progress) finished = true;
        if (rounds >= 6 && !finished && deeper()) continue;
        if (failures >= 2 && !deeper()) if (failures >= 4 || brain === 'haiku') break;
      }
      const took = performance.now() - begin;
      const seen = task.check.answer ? { ok: new RegExp(task.check.answer, 'i').test(said.join(' ')), why: said.join(' ') } : await (async () => {
        // The model may have opened the same page once more to start over. Then the one that is done counts.
        const first = opened[task.check.tab], same = t.context.pages().filter((p) => p !== first && p.url().split('?')[0] === first.url().split('?')[0] && !opened.includes(p) && p !== t.page);
        const seen = await first.evaluate(task.check.run);
        for (const p of same) if (!seen.ok) { const again = await p.evaluate(task.check.run).catch(() => null); if (again && again.ok) return again; }
        return seen;
      })();
      return { id: task.id, group: task.group, ok: seen.ok, why: seen.why, took, modelMs, rounds, brains, calls, cost, questions: [...new Set(questions)], log, said, talk };
    } finally { await t.close(); }
  }

  one.close(); two.close();
  // For the held half only this: nothing of its pages or answers, so that nobody builds towards them.
  for (const g of ['watch', 'many']) { const all = results.filter((r) => r.group === g), took = all.filter((r) => r.ok).map((r) => r.took / 1000).sort((a, b) => a - b); if (all.length) console.log(`${half} ${g}: ${took.length} of ${all.length}${took.length ? `, middle time ${took[took.length >> 1].toFixed(1)} s` : ''}`); }
  console.log(`${results.filter((r) => r.ok).length} of ${total} with ${model}, $${results.reduce((n, r) => n + (r.cost || 0), 0).toFixed(3)}, ${((Date.now() - began) / 1000).toFixed(0)} s`);
  fs.rmSync(quiet, { recursive: true, force: true });
  process.exit(0);
}
