'use strict';
// Windows: map the local bridge as a network drive at the first free letter (Z, Y, X, ...). `net use *` lets Windows pick it.
const run = require('./run');
const { BASE } = require('../proxy');
const fs = require('fs');
const path = require('path');
const https = require('https');
const crypto = require('crypto');
const { spawn } = require('child_process');
exports.supported = true;
let letter = '', rc = null, mode = '';
exports.where = () => (letter ? letter + ':\\' : '');
exports.mode = () => mode;

const sysRoot = process.env.SystemRoot || 'C:\\Windows';
const net = sysRoot + '\\System32\\net.exe', sc = sysRoot + '\\System32\\sc.exe', reg = sysRoot + '\\System32\\reg.exe', ps = sysRoot + '\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';

async function webClientRunning() { const r = await run(sc, ['query', 'WebClient']); return /RUNNING/.test(r.out); }

/** Run an elevated command once (one UAC prompt). */
async function elevated(script) {
  const enc = Buffer.from(script, 'utf16le').toString('base64');
  const r = await run(ps, ['-NoProfile', '-NonInteractive', '-Command', `Start-Process -FilePath powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile','-EncodedCommand','${enc}'`], { timeout: 120000 });
  return r.code === 0;
}

/** Windows' WebDAV client refuses files over 50 MB and is often switched off. Fix both, once, with one approval. */
async function prepare(state) {
  const limit = await run(reg, ['query', 'HKLM\\SYSTEM\\CurrentControlSet\\Services\\WebClient\\Parameters', '/v', 'FileSizeLimitInBytes']);
  const m = /0x([0-9a-f]+)/i.exec(limit.out); const big = m && parseInt(m[1], 16) >= 0x40000000;
  const running = await webClientRunning();
  if (big && running) return;
  if (state.askedElevation) return;
  state.askedElevation = true;
  await elevated([
    "Set-ItemProperty -Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\WebClient\\Parameters' -Name FileSizeLimitInBytes -Value 4294967295 -Type DWord",
    "Set-Service -Name WebClient -StartupType Automatic", "Restart-Service -Name WebClient -Force",
  ].join('; '));
}
const state = {};

// ---- the better drive: WinFsp (a real Windows filesystem) driven by rclone. Real size/free space, no 50 MB limit, faster.
const WINFSP = { url: 'https://github.com/winfsp/winfsp/releases/download/v2.0/winfsp-2.0.23075.msi', sha256: '6324dc81194a6a08f97b6aeca303cf5c2325c53ede153bae9fc4378f0838c101' };
const winfspDll = () => path.join(process.env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)', 'WinFsp', 'bin', 'winfsp-x64.dll');
exports.winfspInstalled = () => fs.existsSync(winfspDll());
const rclonePath = () => [path.join(process.resourcesPath || '', 'rclone', 'rclone.exe'), path.join(__dirname, '..', '..', 'vendor', 'win', 'rclone.exe')].find((p) => fs.existsSync(p));
exports.rcloneAvailable = () => !!rclonePath();

function download(url, dest, redirects = 5) {
  return new Promise((resolve, reject) => {
    https.get(url, (res) => {
      if ([301, 302, 303, 307, 308].includes(res.statusCode) && res.headers.location && redirects > 0) { res.resume(); return resolve(download(res.headers.location, dest, redirects - 1)); }
      if (res.statusCode !== 200) { res.resume(); return reject(new Error('download failed (' + res.statusCode + ')')); }
      const out = fs.createWriteStream(dest); res.pipe(out); out.on('finish', () => out.close(resolve)); out.on('error', reject);
    }).on('error', reject);
  });
}
/** Download WinFsp (checked against a pinned SHA-256) and install it silently (one administrator approval). */
exports.installWinfsp = async () => {
  const msi = path.join(require('os').tmpdir(), 'winfsp-2.0.msi');
  await download(WINFSP.url, msi);
  const sum = crypto.createHash('sha256').update(fs.readFileSync(msi)).digest('hex');
  if (sum !== WINFSP.sha256) { fs.unlinkSync(msi); throw new Error('The WinFsp download did not match the expected checksum, so it was not installed.'); }
  await elevated(`Start-Process -FilePath msiexec.exe -ArgumentList '/i','${msi.replace(/'/g, "''")}','/qn','/norestart' -Wait`);
  try { fs.unlinkSync(msi); } catch { /* cleanup only */ }
  if (!exports.winfspInstalled()) throw new Error('WinFsp was not installed (the administrator prompt may have been declined).');
};
const freeLetter = () => { for (const l of 'ZYXWVUTSRQPONMLKJIHGFED') if (!fs.existsSync(l + ':\\')) return l; return ''; };

async function mountRclone(url, label) {
  const exe = rclonePath(); const l = freeLetter();
  if (!exe || !l) throw new Error('no free drive letter');
  const u = new URL(url);
  const args = ['mount', ':webdav:', l + ':', '--webdav-url', `http://${u.host}${u.pathname.replace(/\/$/, '')}`, '--webdav-vendor', 'other',
    '--volname', label || 'Open Drive', '--vfs-cache-mode', 'writes', '--vfs-cache-max-age', '1h', '--dir-cache-time', '10s', '--attr-timeout', '10s', '--no-check-certificate', '--use-server-modtime'];
  let err = '';
  rc = spawn(exe, args, { windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'] });
  rc.stderr.on('data', (d) => { err = (err + d).slice(-2000); });
  let dead = false; rc.on('exit', () => { dead = true; rc = null; if (letter === l && mode === 'winfsp') { letter = ''; mode = ''; exports.onLost && exports.onLost(); } });
  for (let i = 0; i < 60 && !dead; i++) { if (fs.existsSync(l + ':\\')) { letter = l; mode = 'winfsp'; return l + ':\\'; } await new Promise((r) => setTimeout(r, 500)); }
  try { rc && rc.kill(); } catch { /* gone */ }
  throw new Error(err.trim().split(/\r?\n/).pop() || 'the drive did not appear');
}

exports.mount = async (url, label) => {
  if (exports.winfspInstalled() && exports.rcloneAvailable()) {
    try { return await mountRclone(url, label); } catch (e) { exports.lastWinfspError = String(e.message || e); /* fall back to the basic WebDAV drive below */ }
  }
  await prepare(state);
  const cur = await existing(url);
  if (cur) { letter = cur; return cur + ':\\'; }
  const r = await run(net, ['use', '*', url.replace(/\/$/, ''), '/persistent:no']);
  const m = /Drive ([A-Z]): is now connected/i.exec(r.out) || /([A-Z]):/.exec(r.out);
  if (r.code !== 0 || !m) throw new Error(explain(r.out));
  letter = m[1].toUpperCase(); mode = 'webdav';
  // a friendly name in Explorer instead of "OpenDrive on localhost" (best effort)
  const key = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\MountPoints2\\##' + new URL(url).host.replace(':', '@') + '#OpenDrive';
  await run(reg, ['add', key, '/v', '_LabelFromReg', '/t', 'REG_SZ', '/d', label || 'Open Drive', '/f']);
  return letter + ':\\';
};
async function existing(url) {
  const r = await run(net, ['use']);
  const host = new URL(url).host.replace(':', '@');
  for (const line of r.out.split(/\r?\n/)) { const m = /([A-Z]):\s+\\\\([^\s]+)/i.exec(line); if (m && m[2].toLowerCase().startsWith(host.toLowerCase())) return m[1].toUpperCase(); }
  return '';
}
exports.unmount = async () => {
  if (mode === 'winfsp') { const p = rc; rc = null; mode = ''; letter = ''; try { p && p.kill(); } catch { /* gone */ } return; }
  if (letter) { await run(net, ['use', letter + ':', '/delete', '/y']); letter = ''; mode = ''; }
};

function explain(out) {
  if (/1243|67\b|the network name cannot be found/i.test(out)) return 'Windows could not reach the local drive bridge. Make sure the "WebClient" service is running (the app offers to start it).';
  if (/5\b|access is denied/i.test(out)) return 'Windows refused the drive. Try again and approve the administrator prompt.';
  return 'Windows could not create the drive: ' + out.trim().split(/\r?\n/)[0];
}
