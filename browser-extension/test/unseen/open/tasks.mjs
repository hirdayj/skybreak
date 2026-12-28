// Made-up pages and spoken requests (open half: may be looked at while building).
// Every check runs in the page after the agent says it is finished.
const rnd = (s) => () => { s |= 0; s = s + 0x6D2B79F5 | 0; let t = Math.imul(s ^ s >>> 15, 1 | s); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 }
const pick = (R) => (a) => a[Math.floor(R() * a.length)]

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

const seeds = () => { const R = rnd(4101), p = pick(R)
  const A = ['Amber', 'Dwarf', 'Early', 'Frost', 'Giant', 'Ivory', 'Night', 'Ribbon', 'Speckled', 'Velvet'], B = ['bean', 'beet', 'carrot', 'chard', 'kale', 'leek', 'pea', 'pumpkin', 'radish', 'squash'], M = ['February', 'March', 'April', 'May', 'June', 'August', 'September']
  return Array.from({ length: 233 }, (_, i) => ['S' + (1000 + i * 7), p(A) + ' ' + p(B), p(M), String(Math.floor(R() * 90)), (1 + R() * 5).toFixed(2)]) }
const birds = () => { const R = rnd(902), p = pick(R)
  const A = ['Reed warbler', 'Grey heron', 'Little grebe', 'Marsh tit', 'Common snipe', 'Barn swallow', 'Water rail', 'Mute swan', 'Kingfisher', 'Bittern'], Q = ['Hide A', 'Hide B', 'Sluice', 'Boardwalk', 'Old jetty']
  return Array.from({ length: 1500 }, (_, i) => ['B' + String(i + 1).padStart(4, '0'), String(5 + Math.floor(R() * 15)).padStart(2, '0') + ':' + String(Math.floor(R() * 60)).padStart(2, '0'), p(A), String(1 + Math.floor(R() * 40)), p(Q)]) }

export default [
  { id: 'ampel', group: 'watch', limitMs: 60000, tabs: ['ampel.html'],
    say: 'Starte den Reaktionstest und drück jedes Mal sofort, wenn die Lampe grün wird, aber nicht bei Blau, fünf Runden lang.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.done && s.good === 5 && !s.wrong && !s.missed, why: `done ${s.done}, good ${s.good}, wrong ${s.wrong}, missed ${s.missed}` } } } },
  { id: 'blue-balloons', group: 'watch', limitMs: 60000, tabs: ['balloons.html'],
    say: 'Pop twenty of the blue balloons for me, only the blue ones, and stop once you have twenty.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.blue === 20 && s.other === 0, why: `${s.blue} blue, ${s.other} other` } } } },
  { id: 'letter-rain', group: 'watch', limitMs: 60000, tabs: ['letter-rain.html'],
    say: 'Play this typing game for me, hit each letter before it reaches the bottom and try not to miss any.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.done && s.hits === 40 && !s.wrong && !s.missed, why: `done ${s.done}, hits ${s.hits}, wrong ${s.wrong}, landed ${s.missed}` } } } },
  { id: 'oven', group: 'watch', limitMs: 60000, tabs: ['oven.html'],
    say: 'Bake the bread, take it out the second it is done so it does not burn, then slice it and put it on the shelf.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.phase === 'shelf' && !s.burnt && s.log.join() === 'bake,out,slice,shelf', why: `${s.phase}, ${s.log.join()}` } } } },
  { id: 'gem-mine', group: 'watch', limitMs: 60000, tabs: ['gem-mine.html'],
    say: "Keep digging until I've got three hundred gems, then bank them. Don't buy anything from the shop.",
    check: { tab: 0, run: () => { const s = window.__state, b = s.bankings; return { ok: b.length === 1 && b[0] >= 300 && b[0] <= 306 && !s.bought && s.gems === 0, why: `banked ${b.join()}, bought ${s.bought}, left ${s.gems}` } } } },
  { id: 'suite', group: 'watch', limitMs: 60000, tabs: ['suite.html'],
    say: "Commence le jeu, regarde les cases qui s'allument et refais la même suite à chaque niveau, jusqu'à ce qu'on gagne.",
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.won && s.errors === 0, why: `level ${s.level}, won ${s.won}, errors ${s.errors}` } } } },

  { id: 'seed-list', group: 'many', limitMs: 60000, tabs: ['seeds.html', '@other/notepad.html'],
    say: 'Copy the whole seed list, all the pages of it, into the notepad in my other tab.',
    check: { tab: 1, run: rowsIn('textarea', ['Code', 'Variety', 'Sow in', 'Packets', 'Price'], seeds()) } },
  { id: 'bird-count', group: 'many', limitMs: 60000, tabs: ['birds.html', '@other/editor.html'],
    say: 'Take every single bird sighting from this list and put them in the draft in the other tab, one per line, all fifteen hundred.',
    check: { tab: 1, run: rowsIn('.sheet', ['No.', 'Time', 'Species', 'Seen', 'Spot'], birds()) } },
  { id: 'luces', group: 'many', limitMs: 60000, tabs: ['luces.html'],
    say: 'Enciende todas las luces del edificio, en todas las páginas, y las que ya están encendidas déjalas como están.',
    check: { tab: 0, run: () => { const s = window.__state, off = s.on.filter((x) => !x).length, extra = s.toggles.filter((t, i) => t !== (s.start[i] ? 0 : 1)).length; return { ok: !off && !extra, why: `${off} still off, ${extra} touched wrongly` } } } },
  { id: 'sports-day', group: 'many', limitMs: 60000, tabs: ['signup.html', '@other/roster.html'],
    say: "Sign up everybody from the list in my other tab with this form, one at a time, with their team, shirt size and whether they need the bus.",
    check: { tab: 0, run: () => {
      const F = ['Alva', 'Bruno', 'Cleo', 'Davor', 'Elke', 'Femi', 'Goran', 'Hedda', 'Ivo', 'Jonna'], L = ['Brask', 'Condell', 'Dunmarsh', 'Eskery', 'Follow', 'Grindle', 'Hask']
      const want = Array.from({ length: 26 }, (_, i) => [`${F[i % 10]} ${L[(i * 3 + Math.floor(i / 10)) % 7]}`, 'rgyb'[(i * 7 + (i >> 2)) % 4], ['S', 'M', 'L', 'XL'][(i * 5 + (i >> 1)) % 4], i % 3 === 1 || i % 7 === 2].join()).sort()
      const got = window.__state.entries.map((e) => e.join()).sort(), miss = want.filter((w) => !got.includes(w)).length
      return { ok: got.join('|') === want.join('|'), why: `${got.length} entries for 26 people, ${miss} missing or wrong` } } } },
  { id: 'huts', group: 'many', limitMs: 60000, tabs: ['huts.html'],
    say: 'Look at the page of each of these huts and tell me which is the highest one that has running water.',
    check: { answer: 'varn\\s?holt' } },
  { id: 'harbour-tags', group: 'many', limitMs: 60000, tabs: ['photos.html'],
    say: 'Add the tag sea to every photo from the harbour, also the ones you only see after loading more, and leave the rest alone.',
    check: { tab: 0, run: () => { const bad = window.__state.photos.filter((p) => p.tags.map((t) => t.toLowerCase()).join() !== [...p.before, ...(p.place === 'Harbour' ? ['sea'] : [])].join()); return { ok: !bad.length, why: `${bad.length} photos with wrong tags` } } } },
]
