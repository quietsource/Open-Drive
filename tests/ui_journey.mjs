// "Install on the host, open the address on a client" — a browser with NOTHING installed does everything.
import { createRequire } from 'node:module'
import { spawn } from 'node:child_process'
import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path'
const require = createRequire('/opt/node22/lib/node_modules/'); const { chromium } = require('playwright')
const root = new URL('..', import.meta.url).pathname
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'od-journey-'))
const env = { ...process.env, HOME: tmp, OPENDRIVE_ROOT: tmp + '/data', OPENDRIVE_PORT_TLS: '19778', OPENDRIVE_PORT_ADMIN: '19779', OPENDRIVE_PORT_HTTP: '19777' }
let log = ''; const srv = spawn(root + 'bin/opend', [], { env }); srv.stderr.on('data', (d) => (log += d))
let ok = 0, bad = 0; const check = (n, c, x = '') => { c ? ok++ : bad++; console.log(`  ${c ? 'ok  ' : 'FAIL'} ${n} ${c ? '' : x}`) }
for (let i = 0; i < 100 && !/FIRST-TIME SETUP/.test(log); i++) await new Promise((r) => setTimeout(r, 100))
const code = /Setup code[^:]*: ([A-Z0-9-]{14})/.exec(log)?.[1]
const base = 'https://localhost:19778'
const browser = await chromium.launch()
// ignoreHTTPSErrors == the user clicking through the one-time "Advanced -> Proceed" certificate warning
const ctx = await browser.newContext({ ignoreHTTPSErrors: true, viewport: { width: 1280, height: 800 }, acceptDownloads: true })
const page = await ctx.newPage(); const hosts = new Set()
page.on('request', (r) => { try { hosts.add(new URL(r.url()).host) } catch {} })
try {
  console.log('== a brand-new host, opened from another device')
  await page.goto(base + '/'); await page.waitForURL(/\/setup/); check('lands on the setup page', true)
  await page.fill('input[type=email]', 'owner@example.com'); await page.fill('input[type=password]', 'correct horse battery'); await page.fill('input.mono', code)
  await page.screenshot({ path: root + 'tests/shots/11-setup.png' })
  await page.click('button[type=submit]'); await page.waitForURL(/\/files/); check('owner created, signed in, in the file browser', true)
  const side = await page.textContent('.usage'); check('sidebar shows used / available space', /\/ \d/.test(side), side)
  console.log('== upload / download with no client software')
  fs.writeFileSync(tmp + '/photo.bin', Buffer.alloc(2_500_000, 42)); fs.writeFileSync(tmp + '/readme.txt', 'hello from a browser\n')
  await page.setInputFiles('input[type=file]:not([webkitdirectory])', [tmp + '/photo.bin', tmp + '/readme.txt'])
  await page.waitForSelector('text=readme.txt'); check('uploaded two files', await page.isVisible('text=photo.bin'))
  await page.waitForTimeout(1200); await page.click('text=photo.bin', { button: 'right' })
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('role=menuitem[name="Download"]')])
  const p2 = await dl.path(); check('downloaded file is byte-identical', fs.readFileSync(p2).equals(fs.readFileSync(tmp + '/photo.bin')))
  check('everything came from the host itself (no third-party requests)', [...hosts].every((h) => h === 'localhost:19778'), [...hosts].join(','))
  console.log('== second person, second device: invited by the owner, nothing installed')
  console.log('== uploading a whole folder (400 files) keeps the page responsive')
  fs.mkdirSync(tmp + '/bulk/sub', { recursive: true }); const bulk = []
  for (let n = 0; n < 400; n++) { const f = tmp + '/bulk/' + (n % 2 ? 'sub/' : '') + 'f' + n + '.txt'; fs.writeFileSync(f, 'file ' + n + '\n'.repeat(n % 7)); bulk.push(f) }
  const t0 = Date.now()
  await page.setInputFiles('input[type=file]:not([webkitdirectory])', bulk)
  await page.waitForSelector('text=Uploading', { timeout: 3000 }); const tShow = Date.now() - t0
  check('upload panel appears quickly (' + tShow + ' ms)', tShow < 1500)
  const lag = await page.evaluate(() => new Promise((r) => { let worst = 0, last = performance.now(), n = 0; const tick = () => { const now = performance.now(); worst = Math.max(worst, now - last); last = now; if (++n < 40) setTimeout(tick, 25); else r(worst) }; tick() }))
  check('main thread never blocked > 300 ms during the batch (' + Math.round(lag) + ' ms)', lag < 300)
  await page.waitForSelector('text=Uploads complete', { timeout: 60000 }); check('all 400 uploaded (' + (Date.now() - t0) + ' ms)', true)
  console.log('== download: a single file, a folder, several items')
  await page.evaluate(async () => { const c = document.cookie.match(/od_csrf=([^;]+)/)[1]; const h = { 'X-OD-CSRF': c }
    await fetch('/api/v1/file/Docs', { method: 'PUT', headers: { ...h, 'X-OD-Kind': 'dir' } }); await fetch('/api/v1/file/Docs/a.txt', { method: 'PUT', headers: h, body: 'hi' }); await fetch('/api/v1/file/Docs/b.txt', { method: 'PUT', headers: h, body: 'yo' }) })
  await page.reload(); await page.waitForSelector('text=Docs')
  await page.click('text=Docs', { button: 'right' }); check('a folder offers "Download as .zip"', await page.isVisible('role=menuitem[name="Download as .zip"]'))
  const [zdl] = await Promise.all([page.waitForEvent('download'), page.click('role=menuitem[name="Download as .zip"]')]); check('folder downloads as Docs.zip', zdl.suggestedFilename() === 'Docs.zip', zdl.suggestedFilename())
  const zp = tmp + '/docs.zip'; await zdl.saveAs(zp); const zb = fs.readFileSync(zp); check('and it is a real zip containing the files', zb.slice(0, 2).toString() === 'PK' && zb.includes('Docs/a.txt') && zb.includes('Docs/b.txt'))
  await page.screenshot({ path: root + 'tests/shots/27-sel.png' }); await page.locator('.item', { hasText: 'Docs' }).first().click(); await page.locator('.item', { hasText: 'f0.txt' }).first().click({ modifiers: ['Control'] })
  check('a mixed selection has a download button', await page.isVisible('button[aria-label="Download as .zip"]'))
  const admin = await (await browser.newContext({ ignoreHTTPSErrors: true })).newPage()
  await admin.goto('https://localhost:19779/'); await admin.waitForURL(/\/login/)
  await admin.fill('input[type=email]', 'owner@example.com'); await admin.fill('input[type=password]', 'correct horse battery'); await admin.click('button[type=submit]'); await admin.waitForURL(/\/files/)
  await admin.goto('https://localhost:19779/admin'); await admin.fill('form input[type=email]', 'alice@example.com'); await admin.click('text=Add email')
  await admin.waitForSelector('[role=dialog] code'); const inv = (await admin.textContent('[role=dialog] code')).trim(); check('admin gets a one-time invite code for the new email', /^[A-Z2-7]{4}(-[A-Z2-7]{4}){4}$/.test(inv), inv)
  const alice = await (await browser.newContext({ ignoreHTTPSErrors: true, viewport: { width: 390, height: 800 } })).newPage()   // a phone-sized screen
  await alice.goto(base + '/'); await alice.waitForURL(/\/login/); await alice.click('role=tab[name="Redeem invite"]')
  await alice.fill('input[type=email]', 'alice@example.com'); await alice.fill('input.mono', inv); await alice.fill('input[type=password]', 'alice horse battery'); await alice.click('button[type=submit]')
  await alice.waitForURL(/\/files/); check('invited person signs up on a phone-sized screen', true)
  fs.writeFileSync(tmp + '/a.txt', 'alice file'); await alice.setInputFiles('input[type=file]:not([webkitdirectory])', [tmp + '/a.txt']); await alice.waitForSelector('text=a.txt')
  check('and uploads', true); await alice.screenshot({ path: root + 'tests/shots/12-phone.png' })
  check('alice sees none of the owner\'s files', !(await alice.isVisible('text=photo.bin')))
} catch (e) { bad++; console.log('  FAIL', e.message.split('\n')[0]) }
await browser.close(); srv.kill(); fs.rmSync(tmp, { recursive: true, force: true })
console.log(`\n${ok} passed, ${bad} failed`); process.exit(bad ? 1 : 0)
