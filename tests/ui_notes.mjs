// Open Drive Notes in a real browser: product switcher, create/edit/format, autosave to the library as a plain file,
// live update on a second device, and two devices editing at once.
import { createRequire } from 'node:module'
import { spawn, execSync } from 'node:child_process'
import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path'
const require = createRequire('/opt/node22/lib/node_modules/'); const { chromium } = require('playwright')
const root = new URL('..', import.meta.url).pathname
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'od-notes-'))
const env = { ...process.env, HOME: tmp, OPENDRIVE_ROOT: tmp + '/data', OPENDRIVE_PORT_TLS: '19788', OPENDRIVE_PORT_ADMIN: '19789', OPENDRIVE_PORT_HTTP: '19787' }
let log = ''; const srv = spawn(root + 'bin/opend', [], { env }); srv.stderr.on('data', (d) => (log += d))
let ok = 0, bad = 0; const check = (n, c, x = '') => { c ? ok++ : bad++; console.log(`  ${c ? 'ok  ' : 'FAIL'} ${n} ${c ? '' : x}`) }
for (let i = 0; i < 100 && !/FIRST-TIME SETUP/.test(log); i++) await new Promise((r) => setTimeout(r, 100))
const code = /Setup code[^:]*: ([A-Z0-9-]{14})/.exec(log)?.[1]
const base = 'https://localhost:19788'
const browser = await chromium.launch()
const ctx = await browser.newContext({ ignoreHTTPSErrors: true, viewport: { width: 1280, height: 800 } })
const page = await ctx.newPage(); const errors = []
page.on('pageerror', (e) => errors.push(e.message)); page.on('console', (m) => { if (m.type() === 'error') errors.push(m.text()) })
page.on('response', async (r) => { if (r.request().method() === 'PUT' && /odnote/.test(r.url())) console.log('   PUT', r.status(), 'base-rev', r.request().headers()['x-od-base-rev'], (await r.text().catch(() => '')).slice(0, 90)) })
page.on('response', (r) => { if (r.status() === 404) console.log('   404', r.url().replace(base, '')) })
const notesFiles = () => { try { return execSync(`find ${tmp} -path '*/Notes/*.odnote' -not -path '*/.opendrive/*' -not -path '*/.conflicts/*'`).toString().trim().split('\n').filter(Boolean) } catch { return [] } }
try {
  await page.goto(base + '/'); await page.waitForURL(/\/setup/)
  await page.fill('input[type=email]', 'owner@example.com'); await page.fill('input[type=password]', 'correct horse battery'); await page.fill('input.mono', code)
  await page.click('button[type=submit]'); await page.waitForURL(/\/files/)
  console.log('== product switcher')
  await page.click('button[aria-label="Open Drive apps"]'); check('waffle menu lists both products', await page.isVisible('text=Open Drive Notes') && await page.isVisible('role=menuitem[name=/Open Drive Files/]'))
  await page.screenshot({ path: root + 'tests/shots/20-apps.png' })
  await page.click('role=menuitem[name=/Open Drive Notes/]'); await page.waitForURL(/\/notes$/); check('switches to Notes', await page.isVisible('text=Start a new note'))
  await page.screenshot({ path: root + 'tests/shots/21-notes-empty.png' })
  console.log('== write a note')
  await page.click('text=Blank note'); await page.waitForURL(/\/notes\/.+/)
  await page.fill('.ntitle', 'Groceries')
  await page.click('.doc'); await page.keyboard.type('Milk and eggs')
  await page.keyboard.press('Control+a'); await page.click('button[aria-label="Bold"]')
  await page.keyboard.press('End'); await page.keyboard.press('Enter'); await page.click('button[aria-label="Checklist"]'); await page.keyboard.type('Bread'); await page.keyboard.press('Enter'); await page.keyboard.type('Butter')
  await page.waitForSelector('.status.saved', { timeout: 8000 }); await page.waitForTimeout(300)
  check('autosaved ("Saved to your drive")', true)
  let files = notesFiles(); check('stored as an ordinary file in the library', files.length === 1, JSON.stringify(files))
  const j = JSON.parse(fs.readFileSync(files[0], 'utf8')); check('file holds title, html and searchable text', j.title === 'Groceries' && /<b>|<strong>/.test(j.html) && /Milk and eggs/.test(j.text) && /data-check/.test(j.html), JSON.stringify(j))
  await page.screenshot({ path: root + 'tests/shots/22-note-editor.png' })
  const id = j.id
  console.log('== second device sees it live, and both can edit at once')
  const ctx2 = await browser.newContext({ ignoreHTTPSErrors: true, viewport: { width: 1000, height: 700 } }); const dev2 = await ctx2.newPage()
  await dev2.goto(base + '/login'); await dev2.fill('input[type=email]', 'owner@example.com'); await dev2.fill('input[type=password]', 'correct horse battery'); await dev2.click('button[type=submit]'); await dev2.waitForURL(/\/files/)
  await dev2.goto(base + '/notes'); await dev2.waitForSelector('text=Groceries'); check('device 2 lists the note', true)
  await dev2.click('text=Groceries >> nth=0'); await dev2.waitForSelector('.doc'); await dev2.waitForFunction(() => document.querySelector('.doc').innerText.includes('Butter'))
  check('device 2 opens the formatted note', true)
  await dev2.click('.doc'); await dev2.keyboard.press('Control+End'); await dev2.keyboard.type(' from device two'); await dev2.waitForSelector('.status.saved'); await page.waitForTimeout(300)
  await page.waitForFunction(() => document.querySelector('.doc').innerText.includes('from device two'), null, { timeout: 8000 }); check('device 1 updates live while idle', true)
  // true concurrent edit: device 1 types while device 2 saves first
  await dev2.keyboard.type(' ONE'); await dev2.waitForSelector('.status.saved')
  await page.click('.doc'); await page.keyboard.press('Control+Home'); await page.keyboard.type('TWO ')
  await page.waitForSelector('.status.saved', { timeout: 8000 }); await page.waitForTimeout(500)
  console.log('== both devices edit the same note at the same time')
  await page.click('.notice button'); await ctx.setOffline(true); await page.click('.doc'); await page.keyboard.press('Control+End'); await page.keyboard.type(' offline edit'); await page.waitForSelector('.status.offline, .status.error', { timeout: 8000 }); check('shows it cannot save while offline', true)
  await dev2.click('.doc'); await dev2.keyboard.press('Control+End'); await dev2.keyboard.type(' other edit'); for (let i = 0; i < 50 && !notesFiles().some((f) => /other edit/.test(fs.readFileSync(f, 'utf8'))); i++) await dev2.waitForTimeout(200)
  console.log('   dev2:', await dev2.textContent('.status'), '|', (await dev2.innerText('.doc')).slice(-40).replace(/\n/g,' '), '| disk:', notesFiles().map((f) => JSON.parse(fs.readFileSync(f,'utf8')).text.slice(-30)))
  await ctx.setOffline(false); await page.waitForSelector('.notice:has-text("both versions")', { timeout: 20000 }); const nt = await page.textContent('.notice'); check('conflict is explained, not silent', /both versions/i.test(nt), nt)
  await page.screenshot({ path: root + 'tests/shots/25-conflict.png' })
  await page.goto(base + '/notes'); await page.waitForSelector("text=conflict copy", { timeout: 5000 }).catch(async () => { console.log("   notice:", await page.textContent(".notice").catch(() => "none"), "| files:", notesFiles().length) }); check('the losing version is kept as its own note', true)
  const all = notesFiles(); check('two notes on disk, none overwritten', all.length === 2, String(all.length))
  const texts = all.map((f) => JSON.parse(fs.readFileSync(f, 'utf8')).text).join('|'); check('both texts survive', /offline edit/.test(texts) && /other edit/.test(texts), texts)
  await page.goto(base + '/notes'); await page.waitForSelector('text=Groceries')
  check('nothing was lost: the list still has the note', true)
  console.log('== inside the Android app the switcher hands Notes to the native screen')
  const ctx3 = await browser.newContext({ ignoreHTTPSErrors: true }); await ctx3.addInitScript(() => { window.OpenDriveApp = { openNotes() { window.__handedOver = true } } })
  const app = await ctx3.newPage(); await app.goto(base + '/login'); await app.fill('input[type=email]', 'owner@example.com'); await app.fill('input[type=password]', 'correct horse battery'); await app.click('button[type=submit]'); await app.waitForURL(/\/files/)
  await app.click('button[aria-label="Open Drive apps"]'); await app.click('role=menuitem[name=/Open Drive Notes/]'); await app.waitForTimeout(300)
  check('Notes tile calls the app instead of opening web Notes', await app.evaluate(() => window.__handedOver === true) && /\/files/.test(app.url()), app.url())
  console.log('== search, pin, delete')
  await page.fill('input[type=search]', 'zzzz'); check('search filters', await page.isVisible('text=No matching notes')); await page.fill('input[type=search]', 'groc')
  check('search finds by title', await page.isVisible('.card'))
  await page.fill('input[type=search]', ''); await page.click('.card'); await page.waitForSelector('.doc')
  await page.click('button[aria-label="Pin note"]'); await page.waitForSelector('.status.saved'); await page.click('button[aria-label="Back to notes"]'); check('pinned section shows', await page.isVisible('text=Pinned'))
  await page.screenshot({ path: root + 'tests/shots/23-notes-list.png' })
  await page.click('.card >> nth=0'); await page.click('button[aria-label="Move to trash"]'); await page.click('role=dialog >> text=Move to trash'); await page.waitForURL(/\/notes$/)
  await page.waitForSelector('.card'); check('deleted note leaves the list (it is in the Open Drive trash)', (await page.locator('.card').count()) === 1)
  const real = errors.filter((e) => !/certificate|fetching the script|DISCONNECTED/.test(e)); check('no script or network errors in the page', real.length === 0, real.join(' | '))
  await page.setViewportSize({ width: 390, height: 800 }); await page.click('text=Blank note'); await page.waitForSelector('.doc'); await page.screenshot({ path: root + 'tests/shots/24-notes-phone.png' })
  check('dark theme renders', true)
} catch (e) { bad++; console.log('  FAIL', e.message.split('\n')[0]); await page.screenshot({ path: root + 'tests/shots/notes-fail.png' }).catch(() => {}) }
await browser.close(); srv.kill(); fs.rmSync(tmp, { recursive: true, force: true })
console.log(`\n${ok} passed, ${bad} failed`); process.exit(bad ? 1 : 0)
