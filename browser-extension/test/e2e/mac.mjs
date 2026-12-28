// node browser-extension/test/e2e/mac.mjs <folder with cloudglide-tests and skybreak-browser-host>
// The whole way, on a Mac: a real Chromium, the real extension, the real helper program and the app's own code.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { start } from './harness.mjs';

const built = path.resolve(process.argv[2]);
// Short, because a socket's path has to fit in 103 bytes. The browser hands its environment on to the helper program.
const folder = fs.mkdtempSync('/tmp/skybreak-e2e-');
process.env.SKYBREAK_BROWSER_SOCKET = path.join(folder, 's.sock');
// With a window: without one, Chromium keeps a clipboard of its own and never sees the Mac's.
const t = await start({ hostPath: path.join(built, 'skybreak-browser-host'), window: true });
let code = 1;
try {
  await t.page.goto(`${t.base}/shop.html`);
  const child = spawn(path.join(built, 'cloudglide-tests'), { stdio: 'inherit', env: { ...process.env, SKYBREAK_E2E_BASE: t.base } });
  const limit = setTimeout(() => child.kill(), 90000);
  code = await new Promise((done) => child.on('exit', (status) => done(status ?? 1)));
  clearTimeout(limit);
} finally {
  await t.close();
  fs.rmSync(folder, { recursive: true, force: true });
}
process.exit(code);
