// Two people, two folders; the owner opts in to administrator browsing and audits the wife's files read-only.
import { createRequire } from 'node:module'
import { spawn } from 'node:child_process'
import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path'
const require = createRequire('/opt/node22/lib/node_modules/'); const { chromium } = require('playwright')
const root = new URL('..', import.meta.url).pathname
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'od-audit-'))
const env = { ...process.env, HOME: tmp, OPENDRIVE_ROOT: tmp + '/data', OPENDRIVE_PORT_TLS: '19778', OPENDRIVE_PORT_ADMIN: '19779', OPENDRIVE_PORT_HTTP: '19777' }
let log = ''; const srv = spawn(root + 'bin/opend', [], { env }); srv.stderr.on('data', (d) => (log += d))
let ok = 0, bad = 0; const check = (n, c, x = '') => { c ? ok++ : bad++; console.log(`  ${c ? 'ok  ' : 'FAIL'} ${n} ${c ? '' : x}`) }
for (let i = 0; i < 100 && !/FIRST-TIME SETUP/.test(log); i++) await new Promise((r) => setTimeout(r, 100))
const shots = root + 'tests/shots/'; fs.mkdirSync(shots, { recursive: true })
const browser = await chromium.launch(); const mk = (o = {}) => browser.newContext({ ignoreHTTPSErrors: true, viewport: { width: 1360, height: 840 }, deviceScaleFactor: 2, colorScheme: 'dark', ...o })
try {
  const A = 'https://localhost:19779'; const L = 'https://localhost:19778'
  const owner = await (await mk()).newPage()
  await owner.goto(A + '/'); await owner.waitForURL(/setup/); await owner.fill('input[type=email]', 'me@example.com'); await owner.fill('input[type=password]', 'correct horse battery'); await owner.click('button[type=submit]'); await owner.waitForURL(/files/)
  fs.writeFileSync(tmp + '/taxes.txt', 'owner private'); await owner.setInputFiles('input[type=file]:not([webkitdirectory])', [tmp + '/taxes.txt']); await owner.waitForSelector('text=taxes.txt')
  check('owner sees no "Everyone\'s files" while the switch is off', !(await owner.isVisible("text=Everyone's files")))
  await owner.goto(A + '/admin'); await owner.waitForSelector('form input[type=email]')
  await owner.fill('form input[type=email]', 'wife@example.com'); await owner.click('text=Add email'); await owner.waitForSelector('[role=dialog] code')
  const inv = (await owner.textContent('[role=dialog] code')).trim(); await owner.click('[role=dialog] >> text=Close')
  const wife = await (await mk({ viewport: { width: 1360, height: 840 } })).newPage()
  await wife.goto(L + '/'); await wife.waitForURL(/login/); await wife.click('role=tab[name="Redeem invite"]')
  await wife.fill('input[type=email]', 'wife@example.com'); await wife.fill('input.mono', inv); await wife.fill('input[type=password]', 'wife horse battery'); await wife.click('button[type=submit]'); await wife.waitForURL(/files/)
  fs.writeFileSync(tmp + '/pasta.txt', 'wife private recipe'); await wife.setInputFiles('input[type=file]:not([webkitdirectory])', [tmp + '/pasta.txt']); await wife.waitForSelector('text=pasta.txt')
  check('wife sees only her own file', !(await wife.isVisible('text=taxes.txt')))
  check('two separate folders exist on the host', fs.existsSync(tmp + '/data/files/me@example.com/taxes.txt') && fs.existsSync(tmp + '/data/files/wife@example.com/pasta.txt') && !fs.existsSync(tmp + '/data/files/wife@example.com/taxes.txt'))
  await wife.goto(L + '/settings'); await wife.waitForSelector('text=Who can see your files'); await wife.evaluate(() => document.querySelector('#s-priv').scrollIntoView())
  check('wife is told administrators cannot browse (switch off)', await wife.isVisible('text=Administrators cannot browse your files'))
  // owner opts in
  await owner.goto(A + '/admin'); await owner.waitForSelector("text=Let administrators browse everyone's files"); await owner.screenshot({ path: shots + '13-admin-browse-switch-off.png' })
  await owner.waitForSelector('.switch input:not([disabled])'); await owner.click('.switch input', { force: true }); await owner.waitForTimeout(900)
  check('owner switches administrator browsing on in the admin page', await owner.isChecked('.switch input'))
  await owner.reload(); await owner.waitForSelector("text=Everyone's files"); check('nav now offers "Everyone\'s files"', true)
  await owner.click("a:has-text(\"Everyone's files\")"); await owner.waitForSelector('text=Browse files'); await owner.waitForTimeout(400); await owner.screenshot({ path: shots + '14-everyones-files.png' })
  await owner.click('text=Browse files'); await owner.waitForSelector('text=pasta.txt')
  check('owner sees the wife\'s file', true); check('banner says read-only and audited', await owner.isVisible('text=Read-only, and recorded in the audit log'))
  check('no upload/new button while auditing', !(await owner.isVisible('.fab')))
  await owner.waitForTimeout(500); await owner.screenshot({ path: shots + '15-auditing-wife.png' })
  await owner.click('text=pasta.txt', { button: 'right' }); await owner.waitForSelector('role=menu')
  check('context menu offers download but no delete/rename/move', (await owner.isVisible('role=menuitem[name="Download"]')) && !(await owner.isVisible('role=menuitem[name*="trash"]')) && !(await owner.isVisible('role=menuitem[name="Rename"]')))
  await owner.keyboard.press('Escape')
  const [dl] = await Promise.all([owner.waitForEvent('download'), (async () => { await owner.click('text=pasta.txt', { button: 'right' }); await owner.click('role=menuitem[name="Download"]') })()])
  check('owner can download the wife\'s file', fs.readFileSync(await dl.path(), 'utf8') === 'wife private recipe')
  await owner.goto(A + '/admin'); await owner.click('role=tab[name="Audit log"]'); await owner.waitForSelector('text=admin.browse')
  check('the access shows up in the audit log', await owner.isVisible('text=/wife@example.com GET/'))
  await owner.screenshot({ path: shots + '16-audit-log.png' })
  // wife's view
  await wife.goto(L + '/settings'); await wife.waitForSelector('text=Who can see your files'); await wife.evaluate(() => document.querySelector('#s-priv').scrollIntoView()); await wife.waitForTimeout(300)
  check('wife is told administrators can browse (switch on)', await wife.isVisible('text=administrators'))
  await wife.screenshot({ path: shots + '17-wife-settings-notice.png' })
  check('wife has no "Everyone\'s files" and no admin menus', !(await wife.isVisible(".nav-item:has-text(\"Everyone's files\")")) && !(await wife.isVisible('.nav-item:has-text("Admin")')))
} catch (e) { bad++; console.log('  FAIL', e.message.split('\n')[0]) }
await browser.close(); srv.kill(); fs.rmSync(tmp, { recursive: true, force: true })
console.log(`\n${ok} passed, ${bad} failed`); process.exit(bad ? 1 : 0)
