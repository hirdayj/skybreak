// node --test browser-extension/test/e2e/mine.test.mjs
// Who is signed in, as a page says it, in a real Chromium on made-up pages.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { start } from './harness.mjs';

let t;
before(async () => { t = await start(); }, { timeout: 60000 });
after(async () => { if (t) await t.close(); });

async function account(head, body) {
  await t.page.goto(`${t.base}/second.html?${Math.random()}`);
  await t.page.evaluate(([head, body]) => { document.head.innerHTML += head; document.body.innerHTML = body; }, [head, body]);
  return (await t.app.ask('snapshot', { textChars: 0 })).account;
}

test('says who is signed in, and never takes somebody on the page for it', async () => {
  const theirs = '<main style="margin:200px"><a href="/torvane" aria-label="User profile: torvane">torvane</a></main>';
  assert.equal(await account('<meta name="user-login" content="larkfen">', theirs), 'larkfen');
  assert.equal(await account('<meta name="user-login" content="">', theirs), undefined, 'nobody is signed in');
  assert.equal(await account('', `<header><button aria-label="Google Account: Lark Fen (lark@example.com)">L</button></header>${theirs}`), 'Lark Fen (lark@example.com)');
  assert.equal(await account('', `<header><button aria-label="Open user navigation menu"><img data-login="larkfen" alt="" width="20" height="20"></button></header>${theirs}`), 'larkfen');
  assert.equal(await account('', `<header><button aria-label="Account menu">x</button></header>${theirs}`), undefined, 'it has no name');
  assert.equal(await account('', theirs), undefined);
});
