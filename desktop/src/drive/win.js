'use strict';
// Windows: map the local bridge as a network drive at the first free letter (Z, Y, X, ...). `net use *` lets Windows pick it.
const run = require('./run');
const { BASE } = require('../proxy');
exports.supported = true;
let letter = '';
exports.where = () => (letter ? letter + ':\\' : '');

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

exports.mount = async (url, label) => {
  await prepare(state);
  const cur = await existing(url);
  if (cur) { letter = cur; return cur + ':\\'; }
  const r = await run(net, ['use', '*', url.replace(/\/$/, ''), '/persistent:no']);
  const m = /Drive ([A-Z]): is now connected/i.exec(r.out) || /([A-Z]):/.exec(r.out);
  if (r.code !== 0 || !m) throw new Error(explain(r.out));
  letter = m[1].toUpperCase();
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
exports.unmount = async () => { if (letter) { await run(net, ['use', letter + ':', '/delete', '/y']); letter = ''; } };

function explain(out) {
  if (/1243|67\b|the network name cannot be found/i.test(out)) return 'Windows could not reach the local drive bridge. Make sure the "WebClient" service is running (the app offers to start it).';
  if (/5\b|access is denied/i.test(out)) return 'Windows refused the drive. Try again and approve the administrator prompt.';
  return 'Windows could not create the drive: ' + out.trim().split(/\r?\n/)[0];
}
