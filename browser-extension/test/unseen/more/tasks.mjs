// A third set of made-up pages and spoken requests, made after a lot of practice on open/, to find general weaknesses.
// Every check runs in the page after the agent says it is finished.
const rnd = (s) => () => { s |= 0; s = s + 0x6D2B79F5 | 0; let t = Math.imul(s ^ s >>> 15, 1 | s); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 }

// Is the text in `el` exactly these rows, in order? Tabs, commas, cells, currency signs and blank lines don't matter.
// `skip`: lines that may stand between them. `lead`: how many first lines without a number may be there (a title, a header row).
function sameRows(el, rows, { skip, lead = 0 } = {}) {
  const block = /^(DIV|P|LI|TR|H\d|TABLE|UL|OL|PRE|SECTION)$/
  const walk = (n) => n.nodeType === 3 ? n.data.replace(/\n/g, ' \n') : n.nodeName === 'BR' ? '\n' : n.nodeType !== 1 ? '' :
    /^T[DH]$/.test(n.nodeName) ? '\t' + [...n.childNodes].map(walk).join('') + '\t' :
      block.test(n.nodeName) ? '\n' + [...n.childNodes].map(walk).join('') + '\n' : [...n.childNodes].map(walk).join('')
  const norm = (s) => s.replace(/€|\bEUR\b/g, ' ').replace(/[\s|;,:·•"=→\u00a0–—-]+/g, ' ').trim()
  let lines = walk(el).split('\n').map(norm).filter(Boolean)
  if (!lines.length) return { ok: false, why: 'nothing was written' }
  for (let i = 0; i < lead && lines.length > rows.length && !/\d/.test(lines[0]); i++) lines.shift()
  if (skip) lines = lines.filter((l) => !new RegExp(skip, 'i').test(l))
  if (lines.length < rows.length) return { ok: false, why: `${lines.length} lines for ${rows.length} rows` }
  const a = lines.join(' ').split(' '), b = norm(rows.map((r) => r.join(' ')).join(' ')).split(' ')
  if (a.join(' ') === b.join(' ')) return { ok: true, why: `all ${rows.length} rows` }
  let i = 0; while (i < a.length && a[i] === b[i]) i++
  return { ok: false, why: `${lines.length} lines for ${rows.length} rows, differs at "${a.slice(i, i + 4).join(' ')}", expected "${b.slice(i, i + 4).join(' ')}"` }
}
const rowsIn = (el, rows, how) => new Function(`return (${sameRows})(${el}, ${JSON.stringify(rows)}, ${JSON.stringify(how)})`)

const waiting = () => { const R = rnd(5150), p = (a) => a[Math.floor(R() * a.length)]
  const F = ['Nessa', 'Tobin', 'Yarrow', 'Lisbet', 'Corin', 'Maud', 'Ansel', 'Pia', 'Rufus', 'Odile', 'Jory', 'Senna'], L = ['Fennick', 'Oakhurst', 'Tarrow', 'Bellweather', 'Quill', 'Marsden-Roe', 'Harkaway', 'Lindqvale', 'Pottle', 'Strand']
  return Array.from({ length: 236 }, (_, i) => { const cu = p(F) + ' ' + p(L), st = p(['Sent', 'Sent', 'Waiting', 'Packed', 'Waiting', 'Cancelled', 'Sent']); R(); return [st, 'PL-' + (48210 - i * 3), cu, (8 + R() * 190).toFixed(2)] }).filter((o) => o[0] === 'Waiting').map((o) => o.slice(1)) }
const words = () => { const A = [['rode', 'red'], ['oude', 'old'], ['kleine', 'small'], ['natte', 'wet'], ['zware', 'heavy'], ['groene', 'green'], ['nieuwe', 'new'], ['lege', 'empty'], ['warme', 'warm'], ['dunne', 'thin'], ['ronde', 'round'], ['stille', 'quiet'], ['vuile', 'dirty'], ['scherpe', 'sharp'], ['gele', 'yellow'], ['lange', 'long']]
  const N = [['fiets', 'bike'], ['stoel', 'chair'], ['tas', 'bag'], ['muur', 'wall'], ['lepel', 'spoon'], ['trui', 'sweater'], ['boom', 'tree'], ['straat', 'street'], ['jas', 'coat'], ['doos', 'box'], ['kamer', 'room'], ['steen', 'stone'], ['deur', 'door'], ['emmer', 'bucket'], ['lamp', 'lamp'], ['tuin', 'garden'], ['brug', 'bridge']]
  return Array.from({ length: 264 }, (_, i) => { const a = A[(Math.floor(i / 17) + (i % 17) * 7) % 16], n = N[i % 17]; return [`de ${a[0]} ${n[0]}`, `the ${a[1]} ${n[1]}`] }) }
const prices = () => {
  const t = ['candle', 'soap bar', 'matches', 'wax block'].flatMap((g, k) => ['Beeswax', 'Plain', 'Rose', 'Cedar', 'Tall', 'Short', 'Honey', 'Smoke', 'Winter', 'Linen'].map((a, i) => [`${a} ${g}`, (2.4 + ((k * 10 + i) * 37 % 53) / 5).toFixed(2)]))
  const P = ['notebook', 'writing pad', 'envelopes', 'postcards', 'folder', 'wrapping paper'], b = Array.from({ length: 36 }, (_, i) => [`${['Ruled', 'Dotted', 'Blank', 'Squared', 'Marbled', 'Recycled'][Math.floor(i / 6)]} ${P[(i * 5 + Math.floor(i / 6)) % 6]}`, (1.2 + (i * 29 % 47) / 4).toFixed(2)])
  const o = Array.from({ length: 45 }, (_, i) => [`${['Hemp', 'Jute', 'Cotton', 'Waxed', 'Striped', 'Garden', 'Butcher', 'Kitchen', 'Silver'][i % 9]} ${['twine', 'cord', 'ribbon', 'rope', 'string'][(i + 2 * Math.floor(i / 9)) % 5]} ${[10, 25, 50, 100][i % 4]} m`, (0.9 + (i * 41 % 61) / 6).toFixed(2)])
  return [...t, ...b, ...o] }

export default [
  { id: 'kitchen-pass', group: 'watch', limitMs: 60000, tabs: ['tickets.html'],
    say: 'Start the shift and take every order that comes in, but turn down the ones with peanuts in them, and keep going until the shift is over.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.over && s.right === s.total && !s.wrong && !s.missed, why: `over ${s.over}, right ${s.right} of ${s.total}, wrong ${s.wrong}, missed ${s.missed}` } } } },
  { id: 'putting', group: 'watch', limitMs: 60000, tabs: ['putting.html'],
    say: 'Play all six holes for me, press the space bar right when the marker is over the green part, and try not to miss.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.holes === 6 && !s.misses, why: `${s.holes} holes, ${s.misses} misses` } } } },
  { id: 'pares', group: 'watch', limitMs: 60000, tabs: ['pares.html'],
    say: 'Joga este jogo da memória por mim até encontrares todos os pares.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.found === 8, why: `${s.found} of 8 pairs in ${s.tries} tries` } } } },
  { id: 'attic-sale', group: 'watch', limitMs: 60000, tabs: ['auction.html'],
    say: 'Keep me the highest bidder on the brass lamp up to eighty and on the wall clock up to fifty, but never go over that.',
    check: { tab: 0, run: () => { const l = (n) => window.__state.lots.find((x) => x.n === n), lamp = l('Brass lamp'), clock = l('Wall clock'), other = l('Brass candlestick').mine.length + l('Cuckoo clock').mine.length
      return { ok: lamp.by === 27 && Math.max(...lamp.mine) <= 80 && Math.max(0, ...clock.mine) === 50 && !other, why: `lamp ${lamp.by === 27 ? 'ours' : 'not ours'} at ${lamp.v}, clock our bids ${clock.mine.join()}, ${other} bids on other lots` } } } },
  { id: 'criceto', group: 'watch', limitMs: 60000, tabs: ['criceto.html'],
    say: 'Sveglia il criceto e bada a lui finché non si riaddormenta: dagli da mangiare quando ha fame, da bere quando ha sete e fallo giocare quando si annoia.',
    check: { tab: 0, run: () => { const s = window.__state; return { ok: s.asleep && s.good === s.total && !s.wrong && !s.missed, why: `asleep ${s.asleep}, good ${s.good} of ${s.total}, wrong ${s.wrong}, missed ${s.missed}` } } } },
  { id: 'uploads', group: 'watch', limitMs: 60000, tabs: ['videos.html'],
    say: 'Publish each of my videos as soon as it is ready, try the ones that fail again until they work, and leave the test clip as it is.',
    check: { tab: 0, run: () => { const r = window.__state.rows, bad = r.filter((x) => x.n === 'Test clip' ? x.st === 'pub' || x.st === 'saving' : x.st !== 'pub'); return { ok: !bad.length, why: bad.map((x) => `${x.n} is ${x.st}`).join(', ') || 'all public' } } } },
  { id: 'swim-lessons', group: 'watch', limitMs: 60000, tabs: ['swim.html'],
    say: 'I need three swimming lessons on Friday after three in the afternoon, any times. Book them for me the moment they come free, they go fast.',
    check: { tab: 0, run: () => { const b = window.__state.booked; return { ok: b.length === 3 && b.every((x) => x[0] === 'Friday' && x[1] > '15:00'), why: b.map((x) => x.join(' ')).join(', ') || 'nothing booked' } } } },

  { id: 'waiting-orders', group: 'many', limitMs: 60000, tabs: ['orders.html', '@other/notes.html'],
    say: 'Put the order number, the customer and the total of every order that is still waiting into a new note in my other tab, one order per line.',
    check: { tab: 1, run: new Function(`const same=${sameRows},rows=${JSON.stringify(waiting())},all=[...document.querySelectorAll('main .body')],old=all.filter(b=>b.dataset.old),made=all.filter(b=>!b.dataset.old);
      const flat=(s)=>s.replace(/\\s+/g,'');if(old.length!==3||old.some(b=>flat(b.textContent)!==flat(b.dataset.old)))return {ok:false,why:'an old note was changed'};
      const r=made.map(b=>same(b,rows,{lead:2}));return r.find(x=>x.ok)||r[0]||{ok:false,why:'no new note'}`) } },
  { id: 'woordjes', group: 'many', limitMs: 60000, tabs: ['woordjes.html', '@other/document.html'],
    say: 'Zet alle woordjes uit alle hoofdstukken met hun vertaling in het document in mijn andere tab, elk op een eigen regel.',
    check: { tab: 1, run: rowsIn("document.querySelector('iframe').contentDocument.body", words(), { skip: '^(hoofdstuk \\d+.*|woordjes engels.*|(nederlands|woord) (engels|vertaling))$' }) } },
  { id: 'newsletters', group: 'many', limitMs: 60000, tabs: ['inbox.html'],
    say: 'Archive all the newsletters in my inbox, the older ones too, but keep the ones from the library.',
    check: { tab: 0, run: () => { const m = window.__state.mails, go = (x) => x.c === 'Newsletter' && x.f !== 'Millbrook Library', left = m.filter((x) => go(x) && x.at !== 'arc').length, lost = m.filter((x) => !go(x) && x.at !== 'in').length; return { ok: !left && !lost, why: `${left} still there, ${lost} moved wrongly` } } } },
  { id: 'flat-with-dog', group: 'many', limitMs: 60000, tabs: ['flats.html'],
    say: 'We have a dog. Which of these flats would take us and costs the least a month, with the service charge counted in?',
    check: { answer: 'quarry\\s?terrace' } },
  { id: 'gradebook', group: 'many', limitMs: 60000, tabs: ['gradebook.html', '@other/marks.html'],
    say: 'Fill in the marks from the list in my other tab for all three classes and save them. Leave it empty for anyone who was absent.',
    check: { tab: 0, run: () => {
      const F = ['Mila', 'Otis', 'Runa', 'Caspar', 'Ines', 'Bram', 'Thea', 'Joss', 'Nadja', 'Eskil', 'Lotte', 'Pavel'], L = ['Orsk', 'Wendle', 'Abbot-Fry', 'Kestrel', 'Dunmore', 'Yates-Lowe', 'Penhale', 'Varga', 'Ibsley', 'Crome', 'Sorrel', 'Hatch', 'Moffat']
      let bad = 0; ['7A', '7B', '7C'].forEach((c, k) => { for (let i = 0; i < 13; i++) { const p = window.__state.classes[c].find((x) => x.f === F[(i * 5 + k * 2) % 12] && x.l === L[(i * 4 + k * 3) % 13]), want = (i * 3 + k) % 8 === 5 ? '' : String((i * 11 + k * 7 + (i >> 1)) % 21); if (p.saved.replace(/^0+(?=\d)/, '') !== want) bad++ } })
      return { ok: !bad, why: `${bad} of 39 marks missing or wrong` } } } },
  { id: 'hotel-heating', group: 'many', limitMs: 60000, tabs: ['heating.html'],
    say: 'Set all the guest rooms to nineteen degrees and the meeting rooms to twenty-one, on every floor. Leave room 204 and everything else the way it is.',
    check: { tab: 0, run: () => { const bad = window.__state.rooms.filter((r) => r.v !== (r.n === 'Room 204' ? r.from : { 'Guest room': 19, 'Meeting room': 21 }[r.t] ?? r.from)); return { ok: !bad.length, why: `${bad.length} wrong${bad[0] ? `, such as ${bad[0].n} at ${bad[0].v}` : ''}` } } } },
  { id: 'price-list', group: 'many', limitMs: 60000, tabs: ['supplier-tallow.html', 'supplier-brightwater.html', 'supplier-ostrand.html', '@other/sheet.html'],
    say: 'Make one price list out of these three suppliers in the sheet in my last tab, just the name and the price of everything they have, in the order of the tabs.',
    check: { tab: 3, run: rowsIn("document.querySelector('tbody')", prices(), { lead: 2, skip: '^(tallow and finch|brightwater papers|ostrand twine co\\.?)$' }) } },
]
