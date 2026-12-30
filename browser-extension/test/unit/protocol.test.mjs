// node --test browser-extension/test/unit
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import test from 'node:test';
import {
  BridgeError, ERROR_CODES, HOST_NAME, METHODS, PROTOCOL_VERSION, bareHost, browserName, changesSince, clampInt,
  elementRef, errorResponse, event, isRootURL, okResponse, parseRequest, safeNavigationURL
} from '../../extension/lib/protocol.js';

test('a request has a whole-number id, a known method and object params', () => {
  assert.deepEqual(parseRequest({ v: 1, id: 3, method: 'snapshot', params: { maxElements: 5 } }),
    { id: 3, method: 'snapshot', params: { maxElements: 5 } });
  assert.deepEqual(parseRequest({ id: 0, method: 'hello' }), { id: 0, method: 'hello', params: {} });
  const bad = [
    null, [], 'x', { method: 'hello' }, { id: 1.5, method: 'hello' }, { id: -1, method: 'hello' },
    { id: 1, method: 'eval' }, { id: 1, method: 'hello', params: [] }, { id: 1, method: 'hello', v: 2 }
  ];
  for (const msg of bad) {
    assert.throws(() => parseRequest(msg), BridgeError, JSON.stringify(msg));
  }
  assert.equal(captureCode(() => parseRequest({ id: 1, method: 'eval' })), 'unknown_method');
  assert.equal(captureCode(() => parseRequest({ id: 1, method: 'hello', v: 2 })), 'bad_request');
});

test('answers carry the version and either a result or an error code', () => {
  assert.deepEqual(okResponse(4, { a: 1 }), { v: PROTOCOL_VERSION, id: 4, ok: true, result: { a: 1 } });
  assert.deepEqual(okResponse(4), { v: 1, id: 4, ok: true, result: {} });
  const failed = errorResponse(5, new BridgeError('sensitive_site', 'no'));
  assert.deepEqual(failed, { v: 1, id: 5, ok: false, error: { code: 'sensitive_site', message: 'no' } });
  assert.equal(errorResponse(6, new Error('boom')).error.code, 'internal');
  assert.equal(new BridgeError('made_up').code, 'internal');
  assert.equal(errorResponse(7, new Error('x'.repeat(900))).error.message.length, 500);
  assert.deepEqual(event('skybreak', { connected: true }), { v: 1, event: 'skybreak', data: { connected: true } });
});

test('element references come from a snapshot', () => {
  assert.deepEqual(elementRef({ id: 'e12', docId: 'abcdef12-3456' }), { id: 'e12', docId: 'abcdef12-3456' });
  for (const params of [{}, { id: 'e1' }, { id: '12', docId: 'abcdefgh' }, { id: 'e1', docId: 'short' }, { id: 'e1; x', docId: 'abcdefgh' }]) {
    assert.throws(() => elementRef(params), BridgeError, JSON.stringify(params));
  }
});

test('only http and https links without credentials are opened', () => {
  assert.equal(safeNavigationURL('youtube.com'), 'https://youtube.com/');
  assert.equal(safeNavigationURL(' http://example.com/a?b=1 '), 'http://example.com/a?b=1');
  for (const url of ['javascript:alert(1)', 'file:///etc/passwd', 'chrome://settings', 'data:text/html,x',
    'https://user:pw@example.com/', '', '   ', 42, 'x'.repeat(9000)]) {
    assert.throws(() => safeNavigationURL(url), BridgeError, String(url).slice(0, 40));
  }
});

test('helpers', () => {
  assert.equal(bareHost('https://www.YouTube.com/watch'), 'youtube.com');
  assert.equal(bareHost('nope'), '');
  assert.equal(isRootURL('https://example.com'), true);
  assert.equal(isRootURL('https://example.com/'), true);
  assert.equal(isRootURL('https://example.com/?q=1'), false);
  assert.equal(isRootURL('https://example.com/a'), false);
  assert.equal(clampInt('7.6', 1, 5, 3), 5);
  assert.equal(clampInt(undefined, 1, 5, 3), 3);
  assert.equal(clampInt(-4, 1, 5, 3), 1);
  assert.equal(browserName([{ brand: 'Brave' }, { brand: 'Chromium' }], ''), 'Brave');
  assert.equal(browserName([{ brand: 'Google Chrome' }, { brand: 'Chromium' }], ''), 'Google Chrome');
  assert.equal(browserName([], 'Mozilla/5.0 ... Chrome/1 Safari/537.36 Edg/1'), 'Microsoft Edge');
  assert.equal(browserName(undefined, ''), 'Chromium');
});

test('the method and error lists match what the app knows', () => {
  assert.equal(HOST_NAME, 'app.skybreak.browser');
  assert.deepEqual([...METHODS].sort(), ['back', 'click', 'closeTab', 'closeTabs', 'copyAll', 'drag', 'evaluate', 'filePart', 'focus', 'forward', 'guide', 'hello', 'hover', 'inspect',
    'keys', 'letGo', 'media', 'moveTab', 'navigate', 'openTab', 'openTabs', 'outline', 'pageChange', 'paste', 'pasteSpot', 'pdf', 'picture', 'press', 'readTabs', 'readText', 'realKeys', 'reload', 'reloadTab',
    'scroll', 'search', 'select', 'setTabs', 'snapshot', 'state', 'switchTab', 'tabs', 'type', 'unsavedTabs', 'upload', 'visited', 'waitSettled', 'watch', 'zoom']);
  // Whatever the app can ask for, the extension knows, and the other way round for what can go wrong.
  const swift = readFileSync(new URL('../../../Sources/SkybreakBrowser/BridgeProtocol.swift', import.meta.url), 'utf8');
  const list = swift.slice(swift.indexOf('enum BridgeMethod'), swift.indexOf('enum BridgeErrorCode'));
  const asked = [...list.matchAll(/^    case (.+)$/gm)].flatMap((m) => m[1].split(',').map((name) => name.trim()));
  assert.ok(asked.length > 30);
  for (const name of asked) assert.ok(METHODS.includes(name), name);
  const errors = swift.slice(swift.indexOf('enum BridgeErrorCode'), swift.indexOf('// From the app itself'));
  for (const code of ERROR_CODES) assert.ok(new RegExp(`case \`?${code}\`?$|= "${code}"`, 'm').test(errors), code);
  for (const code of ['sensitive_site', 'stale_element', 'password_field', 'restricted_page', 'timeout']) {
    assert.ok(ERROR_CODES.includes(code), code);
  }
});

test('only changes are sent, unless most of the page changed', () => {
  const a = { id: 'e1', name: 'A' };
  const b = { id: 'e2', name: 'B' };
  const c = { id: 'e3', name: 'C' };
  const sent = new Map([a, b, c].map((el) => [el.id, JSON.stringify(el)]));
  assert.deepEqual(changesSince(sent, [a, b, c]), { changed: [], removed: [] });
  assert.deepEqual(changesSince(sent, [a, { ...b, value: 'x' }, c]), { changed: [{ ...b, value: 'x' }], removed: [] });
  assert.deepEqual(changesSince(sent, [a, b]), { changed: [], removed: ['e3'] });
  assert.equal(changesSince(sent, [{ id: 'e9', name: 'Z' }]), null);
});

function captureCode(fn) {
  try {
    fn();
  } catch (err) {
    return err.code;
  }
  return null;
}
