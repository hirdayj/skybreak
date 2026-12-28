// What the app does with a watch, for tests: one stretch after the other, and yes or no to each new thing.
export async function runWatch(t, code, { times, seconds = 15, yes = () => true, stretch = 500, tabId, memory, sign, stopAfter } = {}) {
  const allowed = [], asked = [], taken = [], start = performance.now(), end = start + seconds * 1000;
  const host = new URL(t.page.url()).host;
  let acted = 0, progress;
  const out = (a) => ({ ...a, acted, asked, progress, rows: taken.flat(), ms: performance.now() - start, value: a.value && JSON.parse(a.value) });
  // A stop in the middle of a stretch, as the app does it.
  let stopped = false;
  if (stopAfter) setTimeout(() => { stopped = true; t.app.ask('letGo', {}); }, stopAfter);
  while (performance.now() < end && !stopped) {
    const a = await t.app.ask('watch', { tabId, host, code: String(code), memory, sign, allowed, timeoutMs: stretch, times: times && times - acted });
    acted += a.acted; memory = a.memory; sign = a.sign; progress = a.progress || progress;
    if (a.taken) taken.push(JSON.parse(a.taken));
    if (a.ask) { asked.push(a.ask); if (!yes(a.ask)) return out(a); allowed.push(a.ask.id); continue; }
    if (a.done || a.enough || a.error || a.moved) return out(a);
  }
  return out({ late: true, memory, sign });
}
