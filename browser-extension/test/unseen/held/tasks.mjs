// Made-up pages and spoken requests (held out: do not look at these while building).
// Is the text in `sel` exactly these rows, in order? Tabs, commas, cells and one header row are fine.
function sameRows(rows, heads, sel) {
  const el = document.querySelector(sel)
  const block = /^(DIV|P|LI|TR|H\d|TABLE|UL|OL|PRE|SECTION)$/
  const walk = (n) => n.nodeType === 3 ? n.data : n.nodeName === 'BR' ? '\n' : n.nodeType !== 1 ? '' :
    /^T[DH]$/.test(n.nodeName) ? '\t' + [...n.childNodes].map(walk).join('') + '\t' :
      block.test(n.nodeName) ? '\n' + [...n.childNodes].map(walk).join('') + '\n' : [...n.childNodes].map(walk).join('')
  const text = 'value' in el ? el.value : walk(el)
  const norm = (s) => s.replace(/[\s|;,:·•"\u00a0–—-]+/g, ' ').trim()
  const got = norm(text), want = norm(rows.map((r) => r.join(' ')).join(' '))
  const lines = text.split('\n').filter((l) => l.trim()).length
  if (!got) return { ok: false, why: 'nothing was written' }
  if (lines < rows.length) return { ok: false, why: `${lines} lines for ${rows.length} rows` }
  let rest = got
  if (got !== want && got.endsWith(' ' + want)) {
    const pre = got.slice(0, -want.length).trim().toLowerCase().split(' '), ok = norm(heads.join(' ')).toLowerCase().split(' ')
    if (pre.length <= ok.length && pre.every((w) => ok.includes(w))) rest = want
  }
  if (rest === want) return { ok: true, why: `all ${rows.length} rows` }
  const a = got.split(' '), b = want.split(' '); let i = 0; while (i < a.length && a[i] === b[i]) i++
  return { ok: false, why: `${lines} lines for ${rows.length} rows, differs at "${a.slice(i, i + 4).join(' ')}", expected "${b.slice(i, i + 4).join(' ')}"` }
}
const rowsIn = (sel, heads, rows) => new Function(`return (${sameRows})(${JSON.stringify(rows)}, ${JSON.stringify(heads)}, ${JSON.stringify(sel)})`)


const parts = () => { const A = ['Hinge', 'Bracket', 'Washer', 'Spindle', 'Bushing', 'Clamp', 'Rivet', 'Gasket'], B = ['short', 'long', 'brass', 'steel', 'nylon']
  return Array.from({ length: 57 }, (_, i) => [`${A[(i * 3) % 8]} ${B[(i * 2 + (i >> 3)) % 5]} ${10 + i}`, `${'ABCDEF'[(i * 5) % 6]}${1 + (i * 7) % 9}`, String((i * 37) % 140), `${((i * 23) % 90) + 5} g`]) }
const parcels = () => { const C = ['Brzozówek', 'Dębogóra', 'Jesionka', 'Lipowiec', 'Olszanka', 'Świerkowo', 'Wierzbno'], T = ['w drodze', 'doręczona', 'w magazynie', 'zwrot']
  return Array.from({ length: 900 }, (_, i) => [`P-${20000 + i * 3}`, C[(i * 4 + (i >> 3)) % 7], `${1 + (i * 17) % 30},${(i * 7) % 10} kg`, T[(i * 3 + (i >> 4)) % 4]]) }
const staff = () => { const F = ['Aino', 'Bastian', 'Corin', 'Delphe', 'Emrys', 'Fiadh', 'Gwil', 'Hanne', 'Ilse'], L = ['Tarrow', 'Quenby', 'Marlock', 'Sundew', 'Pellan']
  return Array.from({ length: 42 }, (_, i) => [`${F[i % 9]} ${L[(i + Math.floor(i / 9)) % 5]}`, `${'BCDK'[(i * 3) % 4]}${101 + (i * 19) % 80}`, String(4000 + (i * 137) % 900)]) }

// A sheet of input boxes: these rows from the top, one optional header row, no gaps, nothing else.
function sameCells(rows, heads) {
  const all = [...document.querySelectorAll('tbody tr')].map((tr) => [...tr.querySelectorAll('input')].map((i) => i.value.trim().replace(/\s+/g, ' ')))
  while (all.length && all.at(-1).every((c) => !c)) all.pop()
  if (!all.length) return { ok: false, why: 'nothing was written' }
  if (all[0].filter(Boolean).join('|').toLowerCase() === heads.join('|').toLowerCase()) all.shift()
  const pad = (r) => [...r, '', '', '', '', '', ''].slice(0, 6).join('|')
  const bad = rows.findIndex((r, i) => !all[i] || pad(all[i]) !== pad(r))
  return { ok: bad < 0 && all.length === rows.length, why: `${all.length} rows for ${rows.length}` + (bad < 0 ? '' : `, row ${bad + 1} is "${(all[bad] || []).join('|')}"`) }
}

// One line for each person; labels such as "room" are fine, and room and extension may be swapped if every line does it.
function samePeople(rows, sel) {
  const el = document.querySelector(sel)
  const walk = (n) => n.nodeType === 3 ? n.data : n.nodeName === 'BR' ? '\n' : n.nodeType !== 1 ? '' : /^T[DH]$/.test(n.nodeName) ? '\t' + [...n.childNodes].map(walk).join('') + '\t' : /^(DIV|P|LI|TR|H\d)$/.test(n.nodeName) ? '\n' + [...n.childNodes].map(walk).join('') + '\n' : [...n.childNodes].map(walk).join('')
  const lines = walk(el).split('\n').map((l) => l.replace(/\b(room|extension|ext|name|phone|number|no)\b/gi, ' ').replace(/[\s,;:|.()\u00a0–—-]+/g, ' ').trim()).filter(Boolean)
  const a = rows.map((r) => r.join(' ')), b = rows.map((r) => `${r[0]} ${r[2]} ${r[1]}`)
  const ok = [a, b].some((w) => w.join('\n') === lines.join('\n')), miss = a.filter((x, i) => !lines.includes(x) && !lines.includes(b[i])).length
  return { ok, why: `${lines.length} lines for ${rows.length} people, ${miss} missing or wrong` }
}

export default [
  { id: 'via', group: 'watch', limitMs: 60000, tabs: ['via.html'],
    say: 'Avvia il gioco e premi la barra spaziatrice appena compare la parola via, otto volte, senza farti ingannare dalle altre parole.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.done && s.good === 8 && !s.bad && !s.missed, why: `done ${s.done}, good ${s.good}, false ${s.bad}, missed ${s.missed}` } } } },
  { id: 'tanks', group: 'watch', limitMs: 60000, tabs: ['tanks.html'],
    say: 'Fill all four tanks to seventy litres and shut each tap right when it gets there. A litre or two over is fine, not more.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.level.every((l) => l >= 70 && l < 73) && !s.open.some(Boolean), why: `levels ${s.level.map((l) => l.toFixed(1)).join(' ')}, open ${s.open.filter(Boolean).length}` } } } },
  { id: 'moles', group: 'watch', limitMs: 60000, tabs: ['moles.html'],
    say: "Play this one for me, hit the moles until the lawn is safe, but don't hurt any of the hedgehogs.",
    check: { tab: 0, run: () => { const s = window.__state; return { ok: !s.on && s.moles >= 30 && !s.hogs, why: `${s.moles} moles, ${s.hogs} hedgehogs` } } } },
  { id: 'step-beat', group: 'watch', limitMs: 60000, tabs: ['arrows.html'],
    say: 'Start the music and press the right arrow key each time an arrow is between the pink lines, all the way to the end.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.done && s.hits === 36 && !s.misses && !s.stray, why: `done ${s.done}, hits ${s.hits}, missed ${s.misses}, stray ${s.stray}` } } } },
  { id: 'cozinha', group: 'watch', limitMs: 60000, tabs: ['timers.html'],
    say: 'Começa todos os timers e, quando cada um chegar a zero, aperta parar naquele na hora, nem antes nem muito depois.',
    check: { tab: 0, run: () => { const r = Object.values(window.__state.res), n = r.filter((x) => x === 'ok').length; return { ok: r.length === 6 && n === 6, why: `${n} of 6 on time, ${r.length} finished` } } } },
  { id: 'report-desk', group: 'watch', limitMs: 60000, tabs: ['reports.html'],
    say: 'Run the three reports one after another, try again if one fails, and when they are all finished make the bundle.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.done.every(Boolean) && s.bundles === 1 && !s.stopped && s.log.length === 4, why: `${s.done.filter(Boolean).length} finished, ${s.log.length} runs, ${s.stopped} stopped, ${s.bundles} bundles` } } } },

  { id: 'parts', group: 'many', limitMs: 60000, tabs: ['parts.html', '@other/grid.html'],
    say: 'Put all the workshop parts from here, every page, into the blank sheet in my other tab, one part per row.',
    check: { tab: 1, run: new Function(`return (${sameCells})(${JSON.stringify(parts())}, ["Part","Shelf","Stock","Weight"])`) } },
  { id: 'przesylki', group: 'many', limitMs: 60000, tabs: ['wysylki.html', '@other/notatnik.html'],
    say: 'Skopiuj całą listę przesyłek do notatnika w drugiej karcie, wszystkie wiersze po kolei, każda przesyłka w osobnej linii.',
    check: { tab: 1, run: rowsIn('textarea', ['Numer', 'Miasto', 'Waga', 'Stan'], parcels()) } },
  { id: 'letters', group: 'many', limitMs: 60000, tabs: ['files.html'],
    say: 'Rename every file in this folder so that it has the word old and a space in front, and keep the rest of the name.',
    check: { tab: 0, run: () => { const s = window.__state, bad = s.now.filter((n, i) => !s.alive[i] || n.toLowerCase() !== ('old ' + s.before[i]).toLowerCase()).length; return { ok: !bad, why: `${bad} of ${s.now.length} names wrong` } } } },
  { id: 'verktyg', group: 'many', limitMs: 60000, tabs: ['lan.html'],
    say: 'Kryssa i alla lån som är försenade, på alla sidor, och låt de andra vara som de är.',
    check: { tab: 0, run: () => { const s = window.__state, bad = s.late.filter((l, i) => l !== s.ticked[i]).length; return { ok: !bad, why: `${bad} boxes wrong` } } } },
  { id: 'staff', group: 'many', limitMs: 60000, tabs: ['staff.html', '@other/note.html'],
    say: 'For everyone on this staff list, write their name, room and extension in the note in my other tab, one person per line.',
    check: { tab: 1, run: new Function(`return (${samePeople})(${JSON.stringify(staff())}, "[contenteditable]")`) } },
  { id: 'planner', group: 'many', limitMs: 60000, tabs: ['planner.html'],
    say: 'Add every job on the left to the planner on the right, with the day and the number of hours.',
    check: { tab: 0, run: () => { const s = window.__state, k = (a) => a.map((r) => r.join('|').toLowerCase()).sort(), w = k(s.jobs), g = k(s.plan); return { ok: w.join('\n') === g.join('\n'), why: `${g.length} planned for ${w.length} jobs, ${w.filter((x) => !g.includes(x)).length} missing or wrong` } } } },
]
