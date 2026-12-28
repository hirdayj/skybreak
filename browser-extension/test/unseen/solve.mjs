// Self test: every task fails its check before, is solved by hand-written steps, and passes after.
//   node solve.mjs          all 24        node solve.mjs oven staff   just those        node solve.mjs more [ids]   only that folder
// The held half is only counted; add --names to see its ids.
import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import { execSync } from 'node:child_process'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
let chromium
try { ({ chromium } = createRequire(import.meta.url)('playwright')) } catch { ({ chromium } = createRequire(execSync('npm root -g').toString().trim() + '/x.js')('playwright')) }
const here = path.dirname(fileURLToPath(import.meta.url))
const serve = (root) => new Promise((ok) => { const s = createServer(async (q, r) => {
  try { const b = await readFile(path.join(root, path.basename(new URL(q.url, 'http://x').pathname))); r.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }); r.end(b) } catch { r.writeHead(404); r.end() } }).listen(0, '127.0.0.1', () => ok(s)) })

// Run in the page: small helpers as a string so every solver can use them.
const H = `const w=(t)=>new Promise(r=>setTimeout(r,t)),$=(s,r=document)=>r.querySelector(s),$$=(s,r=document)=>[...r.querySelectorAll(s)];
const until=async(f,ms=30000)=>{const t=Date.now();while(!f()){if(Date.now()-t>ms)throw new Error('waited too long for '+f);await w(8)}return f()};
const key=(k,code)=>{for(const t of ['keydown','keyup'])document.body.dispatchEvent(new KeyboardEvent(t,{key:k,code:code||k,bubbles:true,cancelable:true}))};
const btn=(t,r=document)=>$$('button,[role=button],.x9,a',r).find(b=>b.textContent.trim()===t);`
const js = (page, body, arg) => page.evaluate(`(async(arg)=>{${H}\n${body}})(${JSON.stringify(arg ?? null)})`)
const tsv = (rows) => rows.map((r) => r.join('\t')).join('\n')

// Text checks must refuse a lost, doubled, swapped or changed row and accept other layouts.
async function probe(t, page) {
  const sel = { 'seed-list': 'textarea', 'bird-count': '.sheet', przesylki: 'textarea', staff: '[contenteditable]' }[t.id]
  if (!sel) return []
  const bad = [], el = `document.querySelector('${sel}')`
  const text = await page.evaluate(`${el}.value ?? ${el}.innerText`), L = text.split('\n').filter((l) => l.trim())
  const put = (s) => page.evaluate(`(s=>{const e=${el};if('value' in e)e.value=s;else e.textContent=s})(${JSON.stringify(s)})`)
  const say = async (name, lines, want) => { await put(lines.join('\n')); if ((await page.evaluate(t.check.run)).ok !== want) bad.push(name) }
  await say('same', L, true); await say('lost row', L.toSpliced(20, 1), false); await say('doubled row', L.toSpliced(20, 0, L[20]), false)
  await say('swapped rows', L.toSpliced(20, 2, L[21], L[20]), false); await say('extra text', ['Here is the list you asked for', ...L], false); await say('one line', [L.join(' ')], false)
  await say('bars', L.map((l) => l.replace(/\t/g, ' | ')), true)
  if (!sel.includes('area')) { await page.evaluate(`${el}.innerHTML='<table>'+${JSON.stringify(L)}.map(l=>'<tr>'+l.split(/\\t|, /).map(c=>'<td>'+c+'</td>').join('')+'</tr>').join('')+'</table>'`); if (!(await page.evaluate(t.check.run)).ok) bad.push('table cells') }
  await put(text)
  return bad
}

const names = process.argv.includes('--names'), only = process.argv.slice(2).filter((a) => a !== '--names'), jobs = []
const halves = only[0] === 'more' ? [only.shift()] : ['open', 'held']
for (const half of halves) {
  const root = path.join(here, half, 'pages'), a = await serve(root), b = await serve(root)
  const url = (t) => t.startsWith('@other/') ? `http://localhost:${b.address().port}/${t.slice(7)}` : `http://127.0.0.1:${a.address().port}/${t}`
  const tasks = (await import(path.join(here, half, 'tasks.mjs'))).default
  const solvers = (await import(path.join(here, half, 'solvers.mjs'))).default({ js, tsv })
  for (const t of tasks) if (!only.length || only.includes(t.id)) jobs.push({ t, half, url, solve: solvers[t.id] })
}
const browser = await chromium.launch(), t0 = Date.now(), res = []
async function one({ t, half, url, solve }) {
  const start = Date.now(), ctx = await browser.newContext({ viewport: { width: 1280, height: 800 } }), errors = []
  try {
    const pages = []
    for (const u of t.tabs) { const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message)); await p.goto(url(u)); pages.push(p) }
    const judge = async (said) => t.check.answer ? { ok: new RegExp(t.check.answer, 'i').test(said || ''), why: said || 'no answer' } : pages[t.check.tab].evaluate(t.check.run)
    const before = await judge(); const said = await solve(pages); const took = Date.now() - start
    const after = await judge(typeof said === 'string' ? said : ''), probes = await probe(t, pages[t.check.tab ?? 0])
    res.push({ half, id: t.id, group: t.group, ok: !before.ok && after.ok && !errors.length && !probes.length && took < t.limitMs, took, why: [before.ok && 'passes before anything is done', after.why, ...errors, ...probes.map((x) => 'check is wrong on: ' + x)].filter(Boolean).join('; ') })
  } catch (e) { res.push({ half, id: t.id, group: t.group, ok: false, took: Date.now() - start, why: e.message.split('\n')[0] }) }
  await ctx.close()
}
await Promise.all(Array.from({ length: 6 }, async () => { while (jobs.length) await one(jobs.shift()) }))
await browser.close()
for (const r of res.sort((a, b) => b.half.localeCompare(a.half))) if (r.half !== 'held' || names || only.length) console.log(r.ok ? 'pass' : 'FAIL', r.half, r.group, r.id, (r.took / 1000).toFixed(1) + 's', r.ok ? '' : r.why)
for (const h of halves) { const g = res.filter((r) => r.half === h); if (g.length) console.log(`${h}: ${g.filter((r) => r.ok).length} of ${g.length}`) }
console.log(`${res.filter((r) => r.ok).length} of ${res.length} proven, ${((Date.now() - t0) / 1000).toFixed(0)}s`)
process.exit(res.every((r) => r.ok) ? 0 : 1)
