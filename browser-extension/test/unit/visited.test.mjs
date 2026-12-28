// node --test browser-extension/test/unit
import assert from 'node:assert/strict';
import test from 'node:test';
import { searchesFor, usualPlace } from '../../extension/lib/visited.js';

const now = Date.UTC(2026, 11, 28);
/** Address, title, how often it was typed, how often visited, and how many days ago. */
const at = (url, title = '', typed = 0, visits = 1, days = 1) => ({ url, title, typedCount: typed, visitCount: visits, lastVisitTime: now - days * 86400000 });
const go = (name, ...items) => usualPlace(name, items, now);

test('goes to their own Slack, and not to the front page of its maker', () => {
  assert.equal(go('slack',
    at('https://slack.com/', 'Slack: where work happens', 0, 6),
    at('https://slack.com/intl/en-gb/pricing', 'Pricing | Slack'),
    at('https://en.wikipedia.org/wiki/Slack_(software)', 'Slack (software) - Wikipedia', 0, 9),
    at('https://app.slack.com/client/T012AB34C/C056DE78F', 'general (Channel) - Acme - Slack', 4, 40),
    at('https://app.slack.com/client/T012AB34C/C099ZZ11A', 'design (Channel) - Acme - Slack', 0, 12)), 'https://app.slack.com/client/T012AB34C/C056DE78F');
  assert.equal(go('Slack', at('https://acme.slack.com/', 'Acme - Slack', 9, 9), at('https://slack.com/', 'Slack', 0, 3)), 'https://acme.slack.com/');
});

test('finds a site under another name by what its pages say', () => {
  assert.equal(go('gmail', at('https://mail.google.com/mail/u/1/#inbox', 'Inbox (3) - sam@example.com - Gmail', 0, 90), at('https://mail.google.com/mail/u/0/#inbox', 'Inbox - me@example.com - Gmail', 0, 20)), 'https://mail.google.com/mail/u/1/');
  assert.equal(go('jira', at('https://acme.atlassian.net/jira/your-work', 'Your work - Jira', 0, 30)), 'https://acme.atlassian.net/jira/your-work');
  assert.equal(go('gmail', at('https://blog.example.com/tips', 'Ten tips - Gmail', 0, 2)), null, 'a title is not a habit');
});

test('their work Outlook or their own, whichever they use', () => {
  const work = at('https://outlook.office.com/mail/', 'Mail - Sam - Outlook', 2, 50), own = at('https://outlook.live.com/mail/0/', 'Mail - Sam - Outlook', 1, 9);
  assert.equal(go('outlook', work, own), 'https://outlook.office.com/mail/');
  assert.equal(go('outlook', { ...work, lastVisitTime: now - 170 * 86400000 }, { ...own, visitCount: 40 }), 'https://outlook.live.com/mail/0/', 'an old job');
  assert.equal(go('microsoft outlook', work), 'https://outlook.office.com/mail/');
});

test('the front page when they use it, and never one document', () => {
  assert.equal(go('github', at('https://github.com/', 'GitHub', 3, 30), at('https://github.com/acme/shop/pulls', 'Pull requests', 0, 60)), 'https://github.com/');
  assert.equal(go('google docs', at('https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWx/edit', 'Budget - Google Docs', 0, 80), at('https://docs.google.com/document/u/0/', 'Google Docs', 0, 14)), 'https://docs.google.com/document/u/0/');
  assert.equal(go('amazon', at('https://www.amazon.com/s?k=mug', 'Amazon.com : mug', 0, 5), at('https://www.amazon.com/dp/B000', 'Mug', 0, 1)), 'https://www.amazon.com/');
  assert.equal(go('chat gpt', at('https://chatgpt.com/', 'ChatGPT', 5, 50)), 'https://chatgpt.com/');
});

test('never a login, a bank, a search or something that is not a web page', () => {
  assert.equal(go('slack', at('https://acme.slack.com/signin', 'Sign in | Slack', 3, 20)), null);
  assert.equal(go('okta', at('https://login.okta.com/', 'Okta', 3, 20)), null);
  assert.equal(go('chase', at('https://www.chase.com/', 'Chase', 9, 90)), null);
  assert.equal(go('slack', at('https://www.google.com/search?q=slack', 'slack - Google Search', 0, 40)), null);
  assert.equal(go('files', at('file:///Users/sam/files', 'files', 9, 90)), null);
  assert.equal(usualPlace('money', [at('https://money.example/', 'Money', 9, 90)], now, ['money.example']), null, 'the owner added it');
  assert.equal(go('slack', at('https://app.slack.com/client/T1/C1?token=abc', 'Slack', 1, 9)), 'https://app.slack.com/', 'nothing after the question mark');
});

test('once is not a habit, and nonsense is nothing', () => {
  assert.equal(go('notion', at('https://www.notion.so/', 'Notion', 0, 1)), null);
  assert.equal(go('notion', at('https://www.notion.so/', 'Notion', 1, 1)), 'https://www.notion.so/');
  assert.equal(usualPlace('', [], now), null);
  assert.equal(usualPlace('slack', null, now), null);
  assert.equal(go('slack', { url: 'not a url' }, {}), null);
  assert.deepEqual(searchesFor('Google  Docs!'), ['google docs', 'googledocs', 'docs']);
  assert.deepEqual(searchesFor(' ?'), []);
});

test('a long history takes no time', () => {
  const items = Array.from({ length: 3000 }, (_, i) => at(`https://app.slack.com/client/T1/C${i}`, 'x - Slack', 0, i % 9 + 1, i % 170));
  const start = performance.now();
  assert.ok(usualPlace('slack', items, now));
  assert.ok(performance.now() - start < 150);
});
