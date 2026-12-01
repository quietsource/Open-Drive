'use strict';
// macOS: mount the local bridge as a volume with the system's own WebDAV client; it appears in Finder under Locations.
const run = require('./run');
const { BASE } = require('../proxy');
exports.supported = true;
let point = '';
exports.where = () => point;

async function find(url) {
  const r = await run('/sbin/mount', []);
  const host = new URL(url).host;
  for (const line of r.out.split('\n')) { const m = new RegExp('^http://' + host.replace(/[.]/g, '\\.') + BASE + '/? on (.+?) \\(webdav').exec(line); if (m) return m[1]; }
  return '';
}
exports.mount = async (url) => {
  point = await find(url); if (point) return point;
  // NetFS via AppleScript: no administrator rights needed, shows up in Finder like any server
  const r = await run('/usr/bin/osascript', ['-e', `mount volume "${url}"`], { timeout: 90000 });
  point = await find(url);
  if (!point) throw new Error('macOS could not mount the drive: ' + (r.out.trim().split('\n')[0] || 'unknown error'));
  return point;
};
exports.unmount = async () => { if (point) { await run('/usr/sbin/diskutil', ['unmount', 'force', point]); point = ''; } };
exports.mode = () => 'webdav';
