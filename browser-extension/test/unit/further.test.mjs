import assert from 'node:assert/strict';
import { test } from 'node:test';

globalThis.chrome = { debugger: { onDetach: { addListener() {} }, onEvent: { addListener() {} } }, tabs: { onRemoved: { addListener() {} } } };
const { combination } = await import('../../extension/lib/debug.js');
const { More, nextZoom, onPicture } = await import('../../extension/lib/more.js');
const { isPaymentFrame, isPersonCheck } = await import('../../extension/lib/sites.js');

test('a frame where money may change hands is one when its address, name or rights say so', () => {
  for (const [url, words] of [['https://js.made-up.example/v3/checkout', ''], ['https://made-up.example/x', 'securePayFrame'], ['https://made-up.example/x', 'Card number'],
    ['https://made-up.example/x', 'payment *'], ['https://made-up.example/3ds/start', ''], ['https://made-up.example/x', 'credit_card_field'], ['https://pay.made-up.example/', '']]) assert.ok(isPaymentFrame(url, words), `${url} ${words}`);
  for (const [url, words] of [['https://consent.made-up.example/box', 'Cookie choices'], ['https://made-up.example/player', 'Video autoplay; fullscreen'], ['https://made-up.example/display', 'Postcards'], ['https://made-up.example/map', 'Map']]) assert.ok(!isPaymentFrame(url, words), `${url} ${words}`);
  assert.ok(isPersonCheck('https://made-up.example/recaptcha/x') && isPersonCheck('https://x.example', 'hCaptcha') && !isPersonCheck('https://made-up.example/box', 'Cookie choices'));
});

test('key combinations', () => {
  assert.deepEqual([combination('cmd+shift+k').key, combination('cmd+shift+k').modifiers], ['K', 12]);
  assert.equal(combination('Ctrl + /').code, 'Slash');
  assert.equal(combination('alt+1').code, 'Digit1');
  for (const no of ['k', 'cmd+', '+k', 'cmd+cmd+k', 'cmd+constructor', 'constructor+k', 'cmd+kk']) assert.equal(combination(no), null, no);
});

test('zoom steps and sizes', () => {
  assert.deepEqual([nextZoom(1, 'in'), nextZoom(1, 'out'), nextZoom(5, 'in'), nextZoom(0.25, 'out'), nextZoom(1.2, 'in'), nextZoom(2, 'reset'), nextZoom(1, '125')], [1.1, 0.9, 5, 0.25, 1.25, 0, 1.25]);
  for (const no of ['10', '900', 'big', undefined]) assert.throws(() => nextZoom(1, no), { code: 'bad_request' });
});

test('a hidden place is covered at any size of picture', () => {
  assert.deepEqual(onPicture([10, 20, 100, 30], { left: 0, top: 0, width: 1000 }, 2000), [17, 37, 206, 66]);
  // Pinched bigger, and moved.
  assert.deepEqual(onPicture([110, 60, 10, 10], { left: 100, top: 50, width: 500 }, 1000), [17, 17, 26, 26]);
});

test('pieces of a file are checked, and only one file is kept', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const more = new More({});
  const part = (params) => more.filePart({ file: 'made-up-file', part: 0, of: 2, data: 'AAAA', ...params });
  assert.deepEqual(part({}), { have: 1 });
  assert.deepEqual(part({ part: 1 }), { have: 2 });
  for (const no of [{ file: 'x' }, { file: '../../made-up' }, { data: 7 }, { data: 'A'.repeat(900001) }, { of: 0 }, { of: 3 }]) assert.throws(() => part(no), { code: 'bad_request' }, JSON.stringify(no));
  assert.deepEqual(part({ file: 'another-file' }), { have: 1 });
  assert.deepEqual(part({ part: 1 }), { have: 1 }, 'the first file is gone');
  t.mock.timers.tick(60000);
  assert.deepEqual(part({}), { have: 1 }, 'an abandoned upload expires');
});
