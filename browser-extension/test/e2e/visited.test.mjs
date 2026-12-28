// node --test browser-extension/test/e2e/visited.test.mjs
// "Open Slack" goes where they usually go, out of a real Chromium's history.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });

const visit = (list) => t.context.serviceWorkers()[0].evaluate(async (list) => {
  for (const [url, times] of list) for (let i = 0; i < times; i++) await chrome.history.addUrl({ url });
}, list);

test('finds it by its name in a full history, within a few milliseconds', async (c) => {
  await visit([['https://slack.com/', 2], ['https://app.slack.com/client/T012AB34C/C056DE78F', 12], ['https://outlook.office.com/mail/', 9], ['https://www.chase.com/', 20],
    ...Array.from({ length: 400 }, (_, i) => [`https://shop.example/slack/${i}`, 1])]);
  assert.deepEqual(await t.app.ask('visited', { name: 'Slack' }), { url: 'https://app.slack.com/client/T012AB34C/C056DE78F' });
  assert.deepEqual(await t.app.ask('visited', { name: 'outlook' }), { url: 'https://outlook.office.com/mail/' });
  assert.deepEqual(await t.app.ask('visited', { name: 'chase' }), {});
  assert.deepEqual(await t.app.ask('visited', { name: 'never been there' }), {});
  await assert.rejects(t.app.ask('visited', {}), { code: 'bad_request' });
  const times = [];
  for (let i = 0; i < 9; i++) {
    const start = performance.now();
    await t.app.ask('visited', { name: 'slack' });
    times.push(performance.now() - start);
  }
  const middle = times.sort((a, b) => a - b)[4];
  c.diagnostic(`${Math.round(middle)} ms, the slowest ${Math.round(times[8])} ms`);
  assert.ok(middle < 100, `${middle} ms`);
});
