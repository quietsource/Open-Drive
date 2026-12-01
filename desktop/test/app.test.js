'use strict';
// The real Electron app, headless (xvfb), against a real Open Drive host: first-run setup, trust prompt, then the Open Drive window.
const { createRequire } = require('module');
const { _electron } = createRequire('/opt/node22/lib/node_modules/')('playwright');
const { spawn } = require('child_process');
const fs = require('fs'), os = require('os'), path = require('path'), https = require('https');
const root = path.join(__dirname, '..', '..');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'od-app-'));
const env = { ...process.env, HOME: tmp, OPENDRIVE_ROOT: tmp + '/data', OPENDRIVE_PORT_TLS: '19808', OPENDRIVE_PORT_ADMIN: '19809', OPENDRIVE_PORT_HTTP: '19807' };
let log = ''; const srv = spawn(path.join(root, 'bin/opend'), [], { env }); srv.stderr.on('data', (d) => (log += d));
let ok = 0, bad = 0; const check = (n, c, x = '') => { c ? ok++ : bad++; console.log(`  ${c ? 'ok  ' : 'FAIL'} ${n} ${c ? '' : x}`); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const post = (p, body, headers) => new Promise((res, rej) => { const r = https.request({ host: 'localhost', port: 19808, path: p, method: 'POST', rejectUnauthorized: false, headers: { 'content-type': 'application/json', ...headers } }, (x) => { let b = ''; x.on('data', (d) => (b += d)); x.on('end', () => res({ h: x.headers, b })); }); r.on('error', rej); r.end(JSON.stringify(body)); });

(async () => {
  let app;
  try {
    for (let i = 0; i < 100 && !/FIRST-TIME SETUP/.test(log); i++) await sleep(100);
    const code = /Setup code[^:]*: ([A-Z0-9-]{14})/.exec(log)[1];
    const s = await post('/api/v1/setup', { email: 'owner@example.com', password: 'correct horse battery', code });
    const ck = s.h['set-cookie'].map((c) => c.split(';')[0]); const csrf = /od_csrf=([^;]+)/.exec(ck.join(';'))[1];
    const pw = JSON.parse((await post('/api/v1/auth/app-password', { name: 'desktop test' }, { cookie: ck.join('; '), 'x-od-csrf': csrf })).b).password;
    const userData = path.join(tmp, 'userdata');
    app = await _electron.launch({ executablePath: require('electron'), args: [path.join(__dirname, '..'), '--no-sandbox', `--user-data-dir=${userData}`], env: { ...process.env, ELECTRON_DISABLE_SECURITY_WARNINGS: '1' } });
    console.log('== first run');
    const setup = await app.firstWindow(); await setup.waitForSelector('#addr');
    check('first run opens the setup window', /Connect to Open Drive/.test(await setup.title()));
    await setup.fill('#addr', 'localhost:19808'); await setup.fill('#email', 'owner@example.com'); await setup.fill('#secret', 'wrong-password');
    await setup.click('#go'); await setup.waitForSelector('#s2:not(.hide)', { timeout: 15000 });
    const fp = await setup.textContent('#fp'); check('shows the host certificate fingerprint to confirm', /^([0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(fp), fp);
    await setup.click('#trust'); await setup.waitForFunction(() => /Wrong email or app password/.test(document.getElementById('msg2').textContent), null, { timeout: 15000 });
    check('a wrong app password is refused with a useful message', true);
    await setup.click('#back'); await setup.fill('#secret', pw); await setup.click('#go'); await setup.waitForSelector('#s2:not(.hide)'); await setup.click('#trust');
    console.log('== connected');
    let main; for (let i = 0; i < 100; i++) { const w = app.windows().find((x) => x.url().startsWith('https://localhost:19808')); if (w) { main = w; break; } await sleep(200); }
    check('the Open Drive window opens on the host', !!main);
    await main.waitForSelector('input[type=email]', { timeout: 20000 }); check('the web interface loads over the pinned certificate (no warning page)', true);
    await main.fill('input[type=email]', 'owner@example.com'); await main.fill('input[type=password]', 'correct horse battery'); await main.click('button[type=submit]'); await main.waitForURL(/\/files/, { timeout: 15000 });
    check('and you can sign in to the full interface', true);
    await main.screenshot({ path: path.join(root, 'tests', 'shots', '30-desktop-window.png') });
    const saved = JSON.parse(fs.readFileSync(path.join(userData, 'config.json'), 'utf8'));
    check('settings saved with the app password stored encoded, not as plain text', saved.addr === 'localhost:19808' && !JSON.stringify(saved).includes(pw) && saved.fp.length === 64);
    await app.close(); app = null;
    console.log('== second launch');
    app = await _electron.launch({ executablePath: require('electron'), args: [path.join(__dirname, '..'), '--no-sandbox', `--user-data-dir=${userData}`, '--hidden'] });
    let again; for (let i = 0; i < 100; i++) { const w = app.windows().find((x) => x.url().startsWith('https://localhost:19808')); if (w) { again = w; break; } await sleep(200); }
    check('next start goes straight to Open Drive (no setup)', !!again);
    await again.waitForURL(/\/(files|login)/, { timeout: 15000 }); check('and the session is remembered', /\/files/.test(again.url()), again.url());
  } catch (e) { bad++; console.log('  FAIL', e && e.message || e); }
  try { if (app) await app.close(); } catch { /* closed */ }
  srv.kill(); fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`\n${ok} passed, ${bad} failed`); process.exit(bad ? 1 : 0);
})();
