// Starts Chromium with the extension and stands in for the Mac app: the browser starts a small host script
// (as it would start skybreak-browser-host), which connects back here. All pages are made up.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const here = path.dirname(fileURLToPath(import.meta.url));
const extension = path.join(here, '../../extension');

export function extensionID() {
  const { key } = JSON.parse(fs.readFileSync(path.join(extension, 'manifest.json'), 'utf8'));
  const hash = require('node:crypto').createHash('sha256').update(Buffer.from(key, 'base64')).digest('hex').slice(0, 32);
  return [...hash].map((c) => String.fromCharCode(97 + parseInt(c, 16))).join('');
}

export function servePages() {
  const server = http.createServer((req, res) => {
    const { pathname, searchParams } = new URL(req.url, 'http://x');
    const name = path.basename(pathname) || 'index.html';
    // A page a test made up on the spot.
    if (searchParams.has('html')) { res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }); res.end('<!doctype html>' + searchParams.get('html')); return; }
    // A page that starts and doesn't finish for a while.
    if (searchParams.has('trickle')) { res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }); res.write('<!doctype html><p>first part</p>' + ' '.repeat(2000)); setTimeout(() => res.end('<p>last part</p>'), Number(searchParams.get('trickle'))); return; }
    // A picture that takes three seconds, as on a slow site.
    if (name === 'never.png') { setTimeout(() => { res.writeHead(404); res.end(); }, 3000); return; }
    const file = path.join(here, 'pages', name);
    if (!fs.existsSync(file)) { res.writeHead(404); res.end('none'); return; }
    // `?wait=700`: a server that takes its time, also when the browser goes back to it.
    setTimeout(() => {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', ...(searchParams.has('wait') ? { 'cache-control': 'no-store' } : {}) });
      res.end(fs.readFileSync(file));
    }, Number(searchParams.get('wait') || 0));
  });
  return new Promise((done) => server.listen(0, '127.0.0.1', () => done({ server, base: `http://127.0.0.1:${server.address().port}` })));
}

export async function start({ hostPath, window = false } = {}) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'skybreak-e2e-'));
  const profile = path.join(work, 'profile');
  const { server, base } = await servePages();
  const app = hostPath ? null : new FakeApp(path.join(work, 'app.sock'));
  if (app) {
    await app.listen();
    hostPath = path.join(work, 'host.mjs');
    fs.writeFileSync(hostPath, `#!${process.execPath}
import net from 'node:net';
const s = net.connect(${JSON.stringify(app.path)});
process.stdin.pipe(s); s.pipe(process.stdout);
s.on('close', () => process.exit(0)); s.on('error', () => process.exit(1)); process.stdin.on('end', () => process.exit(0));
`, { mode: 0o755 });
  }
  const manifest = JSON.stringify({
    name: 'app.skybreak.browser', description: 'test', path: hostPath, type: 'stdio',
    allowed_origins: [`chrome-extension://${extensionID()}/`]
  });
  fs.mkdirSync(path.join(profile, 'NativeMessagingHosts'), { recursive: true });
  fs.writeFileSync(path.join(profile, 'NativeMessagingHosts', 'app.skybreak.browser.json'), manifest);
  let context;
  async function close() {
    try { await context?.close(); } finally {
      app?.close();
      server.close();
      fs.rmSync(work, { recursive: true, force: true });
    }
  }
  try {
    context = await chromium.launchPersistentContext(profile, {
      channel: 'chromium', headless: !window, viewport: { width: 1200, height: 800 },
      args: [`--disable-extensions-except=${extension}`, `--load-extension=${extension}`]
    });
    const page = context.pages()[0] || await context.newPage();
    if (app) {
      let timer;
      try {
        await Promise.race([app.connected, new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error('No connection from the extension. Check that Chromium allows unpacked extensions and native messaging.')), 10000);
        })]);
      } finally { clearTimeout(timer); }
      app.hello = await app.ask('hello', { app: 'test', appVersion: '0', protocol: 1 });
    }
    return { app, base, context, page, close };
  } catch (error) {
    await close();
    throw error;
  }
}

/** Speaks the app's side of the protocol. */
class FakeApp {
  constructor(socketPath) {
    this.path = socketPath;
    this.waiting = new Map();
    this.next = 1;
    this.bytesIn = 0;
    this.connected = new Promise((done) => { this.onConnect = done; });
  }

  listen() {
    this.server = net.createServer((socket) => {
      this.socket = socket;
      let buffer = Buffer.alloc(0);
      socket.on('data', (chunk) => {
        buffer = Buffer.concat([buffer, chunk]);
        while (buffer.length >= 4 && buffer.length >= 4 + buffer.readUInt32LE(0)) {
          const size = buffer.readUInt32LE(0);
          const body = buffer.subarray(4, 4 + size);
          buffer = buffer.subarray(4 + size);
          const message = JSON.parse(body.toString('utf8'));
          const waiting = this.waiting.get(message.id);
          this.waiting.delete(message.id);
          this.lastSize = size;
          if (waiting) waiting(message);
        }
      });
      socket.on('error', () => {});
      this.onConnect();
    });
    return new Promise((done) => this.server.listen(this.path, done));
  }

  send(method, params = {}) {
    const id = this.next++;
    const body = Buffer.from(JSON.stringify({ v: 1, id, method, params }));
    const head = Buffer.alloc(4);
    head.writeUInt32LE(body.length);
    return new Promise((done, fail) => {
      const timer = setTimeout(() => { this.waiting.delete(id); fail(new Error(`${method}: no answer`)); }, 10000);
      this.waiting.set(id, (m) => { clearTimeout(timer); done(m); });
      this.socket.write(Buffer.concat([head, body]));
    });
  }

  /** The result, or an error with the extension's code. */
  async ask(method, params) {
    const answer = await this.send(method, params);
    if (answer.ok) return answer.result;
    throw Object.assign(new Error(`${method}: ${answer.error.code} ${answer.error.message}`), { code: answer.error.code });
  }

  close() {
    if (this.socket) this.socket.destroy();
    this.server.close();
  }
}
