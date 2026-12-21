// LICENSEURI https://yuruna.link/license
// Copyright (c) 2019-2026 by Alisson Sol et al.
// GUID: 427c3c48-cc3a-4a7e-bede-9fa2a942a288
// Drives Chrome through its DevTools protocol with Node built-ins only, so the
// check needs no browser automation package.
const fs = require('node:fs'), http = require('node:http'), os = require('node:os'), path = require('node:path');
const assert = require('node:assert/strict'), { spawn, spawnSync } = require('node:child_process');

// Node 20 exposes WebSocket only behind a flag; Node 22 and later expose it by default.
if (require.main === module && typeof WebSocket === 'undefined') {
  const child = spawnSync(process.execPath, ['--experimental-websocket', __filename], { stdio: 'inherit' });
  process.exit(child.status === null ? 1 : child.status);
}

const root = path.resolve(__dirname, '../components/apps/web-spa/dist');
const LOCALES = [['en-US', 'Page not found'], ['pt-BR', 'Página não encontrada'], ['zh-CN', '找不到页面'], ['he-IL', 'הדף לא נמצא']];

// On Linux, Chrome writes crash reports below the configuration folder of the
// user. When the home folder has no .pki/nssdb folder, Chrome also makes a
// certificate database below the data folder of the user. This occurs also
// with --user-data-dir. When Chrome stops, it does not remove all its folders
// and files in TMPDIR. Thus these folders are in the profile, which the check
// removes.
//
// This function makes the TMPDIR folder, because Chrome stops at start when
// there is no TMPDIR folder. Chromium makes a socket below TMPDIR. The path of
// that socket has 45 characters more than TMPDIR. Linux accepts a maximum of
// 107 characters in a socket path. Thus a TMPDIR of more than 62 characters
// stays as it is.
function browserEnvironment(profile) {
  if (process.platform !== 'linux') return process.env;
  const env = { ...process.env, XDG_CONFIG_HOME: path.join(profile, 'xdg-config'), XDG_DATA_HOME: path.join(profile, 'xdg-data') };
  const temp = path.join(profile, 't');
  if (temp.length <= 62) {
    fs.mkdirSync(temp, { recursive: true });
    env.TMPDIR = temp;
  }
  return env;
}

function findChrome() {
  if (process.env.CHROME_PATH) return process.env.CHROME_PATH;
  for (const dir of (process.env.PATH || '').split(path.delimiter)) {
    for (const name of ['chromium', 'google-chrome', 'chrome', 'chromium-browser']) {
      const candidate = path.join(dir, name);
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  throw new Error('Chrome or Chromium was not found; set CHROME_PATH');
}

async function waitFor(read, what, limitMs = 15000) {
  const deadline = Date.now() + limitMs;
  for (;;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
    await new Promise(r => setTimeout(r, 100));
  }
}

function connect(url) {
  const socket = new WebSocket(url);
  const pending = new Map(), listeners = [];
  let next = 0;
  socket.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id !== undefined && pending.has(message.id)) {
      const { resolve, reject } = pending.get(message.id);
      pending.delete(message.id);
      if (message.error) reject(new Error(`${message.error.message} (${message.error.code})`)); else resolve(message.result);
    } else if (message.method) {
      for (const listener of listeners) listener(message);
    }
  });
  const opened = new Promise((resolve, reject) => {
    socket.addEventListener('open', resolve, { once: true });
    socket.addEventListener('error', () => reject(new Error(`cannot connect to ${url}`)), { once: true });
  });
  const send = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
    const id = ++next;
    pending.set(id, { resolve, reject });
    socket.send(JSON.stringify(sessionId ? { id, method, params, sessionId } : { id, method, params }));
  });
  return { opened, send, on: listener => listeners.push(listener), close: () => socket.close() };
}

async function checkLocale(cdp, baseUrl, userAgent, locale, title) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const errors = [];
  cdp.on(m => { if (m.sessionId === sessionId && m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text); });
  const send = (method, params) => cdp.send(method, params, sessionId);
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Emulation.setLocaleOverride', { locale });
  await send('Emulation.setUserAgentOverride', { userAgent, acceptLanguage: locale });
  const evaluate = async expression => (await send('Runtime.evaluate', { expression, returnByValue: true })).result.value;
  const heading = () => evaluate("document.querySelector('h1')?.textContent ?? ''");
  await send('Page.navigate', { url: `${baseUrl}/missing/deep/link` });
  assert.equal(await waitFor(heading, `the ${locale} heading`), title);
  const point = await waitFor(() => evaluate("(() => { const a = document.querySelector('main a'); if (!a) return null; a.scrollIntoView({block: 'center'}); const r = a.getBoundingClientRect(); return {x: r.x + r.width / 2, y: r.y + r.height / 2}; })()"), 'the home link');
  for (const type of ['mousePressed', 'mouseReleased']) await send('Input.dispatchMouseEvent', { type, x: point.x, y: point.y, button: 'left', clickCount: 1 });
  await waitFor(async () => (await heading()) === 'AmisAd', `the ${locale} home heading`);
  assert.deepEqual(errors, []);
  await cdp.send('Target.closeTarget', { targetId });
}

async function main() {
  const server = http.createServer((req, res) => {
    let p = path.join(root, new URL(req.url, 'http://localhost').pathname);
    if (!fs.existsSync(p) || fs.statSync(p).isDirectory()) p = path.join(root, 'index.html');
    res.setHeader('Content-Type', p.endsWith('.js') ? 'text/javascript' : p.endsWith('.css') ? 'text/css' : p.endsWith('.svg') ? 'image/svg+xml' : 'text/html');
    res.end(fs.readFileSync(p));
  });
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'amisad-browser-'));
  let browser, cdp;
  try {
    const env = browserEnvironment(profile);
    browser = spawn(findChrome(), ['--headless=new', '--no-sandbox', '--no-first-run', '--no-default-browser-check',
      '--remote-debugging-port=0', `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore', env });
    const portFile = path.join(profile, 'DevToolsActivePort');
    const [port, browserPath] = (await waitFor(() => fs.existsSync(portFile) && fs.readFileSync(portFile, 'utf8').split('\n').length >= 2 && fs.readFileSync(portFile, 'utf8'), 'the DevTools port')).split('\n');
    cdp = connect(`ws://127.0.0.1:${port}${browserPath}`);
    await cdp.opened;
    const { userAgent } = await cdp.send('Browser.getVersion');
    const baseUrl = `http://127.0.0.1:${server.address().port}`;
    for (const [locale, title] of LOCALES) await checkLocale(cdp, baseUrl, userAgent, locale, title);
    console.log('PASS unknown deep link and home recovery in four locales.');
  } finally {
    if (cdp) { try { await Promise.race([cdp.send('Browser.close'), new Promise(r => setTimeout(r, 2000))]); } catch { /* the browser may already be gone */ } cdp.close(); }
    // The profile is removed only after the browser exits; Chrome writes into it while it shuts down.
    if (browser && browser.exitCode === null && browser.signalCode === null) {
      const exited = new Promise(r => browser.once('exit', r));
      if (!await Promise.race([exited.then(() => true), new Promise(r => setTimeout(() => r(false), 5000))])) { browser.kill('SIGKILL'); await exited; }
    }
    server.close();
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  }
}

// The regression test uses browserEnvironment from this file. Thus the check
// runs only when Node runs this file.
module.exports = { browserEnvironment };
if (require.main === module) main().catch(e => { console.error(e); process.exitCode = 1; });
