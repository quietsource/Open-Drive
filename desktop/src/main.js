'use strict';
// Open Drive for Windows and macOS. Same code on both; only src/drive/{win,mac}.js differs.
//   * a real drive (Windows: next free letter; macOS: a volume in Finder) backed by your Open Drive host
//   * the full Open Drive interface (files, sharing, trash, notes, settings) in its own window
//   * lives in the tray / menu bar so the drive stays available
const { app, BrowserWindow, Tray, Menu, nativeImage, shell, ipcMain, safeStorage, session, dialog, Notification } = require('electron');
const path = require('path');
const configStore = require('./config');
const trust = require('./trust');
const proxy = require('./proxy');
const drive = require('./drive');
drive.onLost = () => { driveStatus.where = ''; driveStatus.text = 'Drive disconnected'; refreshTray(); };
const discovery = require('./discovery');
const { checkLogin } = require('./host');

if (!app.requestSingleInstanceLock()) { app.quit(); process.exit(0); }
app.setAppUserModelId('app.opendrive.desktop');

let store, cfg, bridge, win, setupWin, tray, driveStatus = { text: 'Not connected', where: '' }, quitting = false, pending = null;
const hiddenStart = process.argv.includes('--hidden') || (process.platform === 'darwin' && app.getLoginItemSettings().wasOpenedAtLogin);
const icon = () => nativeImage.createFromPath(path.join(__dirname, 'ui', 'icon.png'));

// ---------------------------------------------------------------------------------------------- the drive
async function startBridge() {
  if (bridge) return;
  bridge = proxy.create(cfg);
  bridge.on('status', (s) => { driveStatus.text = s === 'online' ? 'Connected' : s === 'auth' ? 'Sign-in failed. Update your password in Connection settings' : 'Host not reachable. Are you on your home network?'; refreshTray(); });
  const want = cfg.port || 0;
  try { cfg.port = await bridge.start(want); } catch { cfg.port = await bridge.start(0); }
  store.save(cfg);
}
async function offerWinfsp() {
  // Windows only: the basic WebDAV drive shows the wrong disk size and stops at 50 MB files. WinFsp + rclone fixes both.
  if (process.platform !== 'win32' || drive.winfspInstalled() || !drive.rcloneAvailable() || cfg.winfsp === 'declined') return;
  const r = await dialog.showMessageBox({ type: 'question', title: 'Open Drive', buttons: ['Install (recommended)', 'Not now', 'No thanks'], defaultId: 0, cancelId: 1,
    message: 'Make your Open Drive a proper Windows drive?',
    detail: 'This installs WinFsp (a small, widely used filesystem component). Your drive then shows its real size and free space, handles large files, and is faster. It needs one administrator approval. Without it you get a basic drive that shows the wrong size.' });
  if (r.response === 2) { cfg.winfsp = 'declined'; store.save(cfg); return; }
  if (r.response !== 0) return;
  try { driveStatus.text = 'Installing WinFsp…'; refreshTray(); await drive.installWinfsp(); }
  catch (e) { notify('Could not install WinFsp', String(e.message || e)); }
}
async function mountDrive() {
  if (!drive.supported || !cfg.autoMount) return;
  try {
    await offerWinfsp();
    await startBridge();
    driveStatus.text = 'Mounting…'; refreshTray();
    const where = await drive.mount(bridge.url(), 'Open Drive');
    driveStatus.where = where; driveStatus.text = 'Connected'; refreshTray();
    if (process.platform === 'win32' && drive.mode() === 'webdav' && drive.lastWinfspError) notify('Using the basic drive', 'The faster drive could not start: ' + drive.lastWinfspError);
    if (pending) { pending(); pending = null; }
  } catch (e) {
    driveStatus.text = 'Drive not mounted'; refreshTray();
    notify('Open Drive could not create the drive', String(e.message || e));
  }
}
async function unmountDrive() { try { await drive.unmount(); } catch { /* already gone */ } driveStatus.where = ''; driveStatus.text = 'Drive disconnected'; refreshTray(); }
const notify = (title, body) => { try { new Notification({ title, body }).show(); } catch { /* notifications unavailable */ } };

// ---------------------------------------------------------------------------------------------- windows
function secureSession() {
  const ses = session.fromPartition('persist:opendrive');
  const hostName = () => trust.splitAddr(cfg.addr).host;
  // The host's certificate is accepted only when it was issued by the CA you confirmed during setup.
  ses.setCertificateVerifyProc((req, cb) => cb(req.hostname === hostName() && trust.issuedBy(req.certificate.data, cfg.ca) ? 0 : -2));
  ses.on('will-download', () => { /* default: ask where to save */ });
  ses.setPermissionRequestHandler((wc, perm, cb) => cb(false));
  return ses;
}
function openMain() {
  if (win && !win.isDestroyed()) { win.show(); win.focus(); return; }
  const { host, port } = trust.splitAddr(cfg.addr);
  win = new BrowserWindow({ width: 1280, height: 820, minWidth: 720, minHeight: 520, title: 'Open Drive', icon: icon(), show: !hiddenStart, backgroundColor: '#fef7ff',
    webPreferences: { session: secureSession(), contextIsolation: true, nodeIntegration: false, sandbox: true } });
  const ours = (u) => { try { const x = new URL(u); return x.protocol === 'https:' && x.hostname === host && (x.port || '443') === String(port); } catch { return false; } };
  win.webContents.setWindowOpenHandler(({ url }) => { if (/^(https?|mailto):/.test(url) && !ours(url)) shell.openExternal(url); return { action: 'deny' }; });
  win.webContents.on('will-navigate', (e, url) => { if (!ours(url)) { e.preventDefault(); if (/^(https?|mailto):/.test(url)) shell.openExternal(url); } });
  win.webContents.on('did-fail-load', (_e, code, desc, url, main) => { if (main && code !== -3) win.loadFile(path.join(__dirname, 'ui', 'offline.html'), { query: { msg: desc } }); });
  win.on('close', (e) => { if (!quitting) { e.preventDefault(); win.hide(); } });
  win.loadURL(`https://${host}:${port}/`);
}
function openSetup() {
  if (setupWin && !setupWin.isDestroyed()) { setupWin.show(); return; }
  setupWin = new BrowserWindow({ width: 520, height: 700, title: 'Connect to Open Drive', icon: icon(), resizable: false, backgroundColor: '#fef7ff', autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, 'ui', 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true } });
  setupWin.setMenu(null);
  setupWin.loadFile(path.join(__dirname, 'ui', 'setup.html'), { query: { addr: cfg.addr, email: cfg.email } });
  setupWin.on('closed', () => { setupWin = null; if (!store.configured(cfg) && !quitting) app.quit(); });
}

// ---------------------------------------------------------------------------------------------- tray
function refreshTray() {
  if (!tray) return;
  const where = driveStatus.where;
  tray.setToolTip('Open Drive · ' + driveStatus.text + (where ? ' · ' + where : ''));
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: 'Open Open Drive', click: openMain },
    { label: where ? `Open my drive (${where})` : 'Open my drive', enabled: !!where, click: () => shell.openPath(where) },
    { type: 'separator' },
    { label: 'Drive: ' + driveStatus.text, enabled: false },
    { label: where ? 'Disconnect drive' : 'Connect drive', visible: drive.supported, click: async () => { if (where) { cfg.autoMount = false; store.save(cfg); await unmountDrive(); } else { cfg.autoMount = true; store.save(cfg); await mountDrive(); } } },
    { type: 'separator' },
    { label: 'Start when I sign in', type: 'checkbox', checked: app.getLoginItemSettings().openAtLogin, click: (i) => app.setLoginItemSettings({ openAtLogin: i.checked, args: ['--hidden'] }) },
    { label: 'Connection settings…', click: openSetup },
    { type: 'separator' },
    { label: 'Quit Open Drive', click: () => { quitting = true; app.quit(); } },
  ]));
}
function makeTray() {
  tray = new Tray(icon().resize({ width: process.platform === 'darwin' ? 18 : 16, height: process.platform === 'darwin' ? 18 : 16 }));
  tray.on('click', openMain); refreshTray();
}

// ---------------------------------------------------------------------------------------------- setup IPC
ipcMain.handle('od:discover', async () => { const f = await discovery.find(5000, null); return f ? { addr: `${f.ip}:${f.port}`, name: f.name, fp: f.fp } : null; });
ipcMain.handle('od:probe', async (_e, addrIn) => {
  let addr = String(addrIn || '').trim(); if (!addr) throw new Error('Enter the host address, or use Find.');
  if (!addr.includes(':')) addr += ':7778';
  if (!trust.isPrivate(trust.splitAddr(addr).host)) throw new Error('Only home-network addresses can be used.');
  const ca = await trust.fetchCa(addr); const fp = trust.fingerprint(ca);
  return { addr, ca, fp, pretty: trust.pretty(fp) };
});
ipcMain.handle('od:connect', async (_e, { addr, ca, fp, email, secret, name }) => {
  if (!trust.isPrivate(trust.splitAddr(addr).host)) throw new Error('Only home-network addresses can be used.');
  if (trust.fingerprint(ca) !== fp) throw new Error('Certificate changed during setup. Start again.');
  await checkLogin({ addr, ca, email, secret });
  const changed = cfg.addr !== addr || cfg.ca !== ca || cfg.secret !== secret || cfg.email !== email;
  cfg = { ...cfg, addr, ca, fp, email, secret, name: name || '', autoMount: true };
  store.save(cfg);
  if (changed && bridge) { await unmountDrive(); await bridge.stop(); bridge = null; if (win && !win.isDestroyed()) { win.destroy(); win = null; } }
  setTimeout(async () => { if (setupWin) setupWin.close(); if (!tray) makeTray(); await mountDrive(); hiddenStart || openMain(); }, 200);
  return true;
});
ipcMain.handle('od:disconnect', async () => { await unmountDrive(); if (bridge) { await bridge.stop(); bridge = null; } store.clear(); cfg = store.load(); return true; });

// ---------------------------------------------------------------------------------------------- lifecycle
app.on('second-instance', () => { if (store.configured(cfg)) openMain(); else openSetup(); });
app.whenReady().then(async () => {
  store = configStore.create(app.getPath('userData'), safeStorage); cfg = store.load();
  if (process.platform === 'darwin') Menu.setApplicationMenu(Menu.buildFromTemplate([{ role: 'appMenu' }, { role: 'editMenu' }, { role: 'viewMenu' }, { role: 'windowMenu' }]));
  else Menu.setApplicationMenu(null);
  if (!store.configured(cfg)) { openSetup(); return; }
  makeTray();
  await mountDrive();
  openMain();
});
app.on('window-all-closed', () => { /* stay in the tray so the drive stays available */ });
app.on('activate', () => { if (store && store.configured(cfg)) openMain(); });
app.on('before-quit', (e) => {
  quitting = true;
  if (bridge && !app.__done) {
    e.preventDefault(); app.__done = true;
    Promise.race([unmountDrive(), new Promise((r) => setTimeout(r, 8000))]).then(() => bridge.stop()).finally(() => app.quit());
  }
});
