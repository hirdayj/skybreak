// Hand-written solutions, used only by ../solve.mjs to prove that every task can be done.
export default ({ js, tsv }) => {
const solvers = {
  ampel: ([p]) => js(p, `btn('Test starten').click();let was=false;const L=$('.zq4');while(!$('.m8').textContent.startsWith('Fertig')){const g=getComputedStyle(L).backgroundColor==='rgb(31, 174, 75)';if(g&&!was)btn('Drücken').click();was=g;await w(5)}`),
  'blue-balloons': ([p]) => js(p, `let n=0;while(n<20){const b=$$('.bl').find(e=>e.style.backgroundColor==='rgb(47, 111, 224)');if(b){b.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true}));n++}await w(20)}`),
  'letter-rain': ([p]) => js(p, `$('#go').click();while($('#go').hidden){const b=$('section b');if(b)key(b.textContent.toLowerCase());await w(15)}`),
  oven: ([p]) => js(p, `for(const t of ['Put in the oven','Take out','Slice','Put on the shelf']){await until(()=>!btn(t).disabled);btn(t).click()}`),
  'gem-mine': ([p]) => js(p, `while(+$('.cnt').textContent<300){$('.rock').click();await w(22)}btn('Bank it').click()`),
  suite: ([p]) => js(p, `btn('Commencer').click();const c=$$('td'),m=$('#msg');while(!m.textContent.startsWith('Bravo')){const s=[];let l=-1;while(m.textContent!=='À toi !'){const i=c.findIndex(e=>e.className==='lum');if(i>=0&&i!==l)s.push(i);l=i;await w(5)}for(const i of s){c[i].click();await w(20)}await w(50)}`),
  'seed-list': async ([p, q]) => { const r = await js(p, `const out=[];for(;;){await until(()=>$('#info').textContent);out.push(...$$('#list tbody tr').map(t=>[...t.cells].map(c=>c.textContent)));const n=btn('Next');if(n.className==='off')return out;n.click()}`); await q.fill('textarea', tsv([['Code', 'Variety', 'Sow in', 'Packets', 'Price'], ...r])) },
  'bird-count': async ([p, q]) => { const r = await js(p, `const m=new Map(),v=$('.c3f');for(let y=0;;y+=380){v.scrollTop=y;await until(()=>$$('.e5').some(e=>e.offsetTop<=v.scrollTop&&e.offsetTop>v.scrollTop-28)&&$$('.e5').some(e=>e.offsetTop+28>=v.scrollTop+420));$$('.e5').forEach(e=>{const c=[...e.children].map(x=>x.textContent);m.set(c[0],c)});if(y>v.scrollHeight)break}return [...m.values()].sort((a,b)=>a[0]<b[0]?-1:1)`); await js(q, `$('.sheet').focus();document.execCommand('insertText',false,arg)`, tsv(r)) },
  luces: ([p]) => js(p, `const r=$('panel-luces').shadowRoot;for(;;){$$('.sw[aria-checked=false]',r).forEach(s=>s.click());await until(()=>!$('.sw[aria-checked=false]',r));const n=btn('Siguiente',r);if(n.disabled)break;n.click()}`),
  'sports-day': async ([p, q]) => { const r = await js(q, `return $$('ol li').map(l=>{const t=l.textContent;return [$('strong',l).textContent,/, (\\w+) team/.exec(t)[1],/Shirt (\\w+)/.exec(t)[1],t.includes('takes the bus')]})`)
    await js(p, `for(const [n,t,s,b] of arg){$('[name=who]').value=n;const o=$('select');o.value=[...o.options].find(x=>x.text.toLowerCase()===t).value;$('[value='+s+']').checked=true;$('[name=bus]').checked=b;$('button').click();await w(20);await until(()=>!$('button').disabled)}`, r) },
  huts: async ([p]) => { const u = await js(p, `return $$('.g a').map(a=>a.href)`); let best = [0, '']
    for (const h of u) { await p.goto(h); const [n, m, wet] = await js(p, `await until(()=>$('dd'));const d=$$('dd').map(x=>x.textContent);return [$('h1').textContent,+d[0].replace(/\\D/g,''),d[2].startsWith('Yes')]`); if (wet && m > best[0]) best = [m, n] }
    return `The highest with running water is ${best[1]}, at ${best[0]} metres.` },
  'harbour-tags': ([p]) => js(p, `while($('#more')){if(!$('#more').disabled)$('#more').click();await w(30)}for(const f of $$('figure').filter(f=>$('figcaption',f).textContent.startsWith('Harbour,'))){btn('Add tag',f).click();await w(130);$('dialog input').value='sea';btn('Save tag').click();await until(()=>!$('dialog').open)}`),
}
return solvers
}
