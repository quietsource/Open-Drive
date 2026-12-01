'use strict';
// The drive bridge against a real Open Drive host: what Windows Explorer and Finder do through it.
const { spawn } = require('child_process');
const https = require('https'), http = require('http');
const fs = require('fs'), os = require('os'), path = require('path');
const trust = require('../src/trust'), proxy = require('../src/proxy'), config = require('../src/config');

const root = path.join(__dirname, '..', '..');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'od-desktop-'));
const env = { ...process.env, HOME: tmp, OPENDRIVE_ROOT: tmp + '/data', OPENDRIVE_PORT_TLS: '19798', OPENDRIVE_PORT_ADMIN: '19799', OPENDRIVE_PORT_HTTP: '19797' };
let log = ''; const srv = spawn(path.join(root, 'bin/opend'), [], { env }); srv.stderr.on('data', (d) => (log += d));
let ok = 0, bad = 0; const check = (n, c, x = '') => { c ? ok++ : bad++; console.log(`  ${c ? 'ok  ' : 'FAIL'} ${n} ${c ? '' : x}`); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const addr = 'localhost:19798';

function req(opts, body, agent) {
  return new Promise((resolve, reject) => {
    const lib = opts.proto === 'http' ? http : https;
    const r = lib.request({ ...opts, agent, rejectUnauthorized: false }, (res) => { const c = []; res.on('data', (d) => c.push(d)); res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(c).toString() })); });
    r.on('error', reject); if (body) r.write(body); r.end();
  });
}
const direct = (method, p, body, headers = {}) => req({ host: 'localhost', port: 19798, method, path: p, headers: { ...headers, ...(body ? { 'content-length': Buffer.byteLength(body) } : {}) } }, body);

(async () => {
  try {
    for (let i = 0; i < 100 && !/FIRST-TIME SETUP/.test(log); i++) await sleep(100);
    const code = /Setup code[^:]*: ([A-Z0-9-]{14})/.exec(log)[1];
    let r = await direct('POST', '/api/v1/setup', JSON.stringify({ email: 'owner@example.com', password: 'correct horse battery', code }), { 'content-type': 'application/json' });
    const cookies = r.headers['set-cookie'].map((c) => c.split(';')[0]); const csrf = /od_csrf=([^;]+)/.exec(cookies.join(';'))[1];
    r = await direct('POST', '/api/v1/auth/app-password', JSON.stringify({ name: 'desktop' }), { 'content-type': 'application/json', cookie: cookies.join('; '), 'x-od-csrf': csrf });
    const secret = JSON.parse(r.body).password;

    console.log('== setup steps the app performs');
    const ca = await trust.fetchCa(addr); const fp = trust.fingerprint(ca);
    check('downloads the host CA and computes its fingerprint', /BEGIN CERTIFICATE/.test(ca) && /^[0-9a-f]{64}$/.test(fp));
    check('private-address rule', trust.isPrivate('192.168.1.5') && trust.isPrivate('10.0.0.2') && trust.isPrivate('172.20.1.1') && !trust.isPrivate('8.8.8.8') && !trust.isPrivate('172.32.0.1'));
    const cfg = config.create(path.join(tmp, 'cfg'), null); cfg.save({ addr, email: 'owner@example.com', secret, ca, fp, port: 0, autoMount: true, name: 'x' });
    const c = cfg.load(); check('settings round-trip (secret stored, not plain)', c.secret === secret && !fs.readFileSync(path.join(tmp, 'cfg', 'config.json'), 'utf8').includes(secret));

    const p = proxy.create({ addr, ca, email: 'owner@example.com', secret }); await p.start();
    const L = (method, pth, body, headers = {}) => req({ proto: 'http', host: '127.0.0.1', port: p.port, method, path: pth, headers: { host: `localhost:${p.port}`, ...headers, ...(body ? { 'content-length': Buffer.byteLength(body) } : {}) } }, body);

    console.log('== what Windows / Finder do');
    r = await L('OPTIONS', '/'); check('root OPTIONS advertises WebDAV class 1,2', r.status === 200 && /1, 2/.test(r.headers.dav), JSON.stringify(r.headers));
    r = await L('PROPFIND', '/', null, { depth: '1' }); check('root PROPFIND lists the share', r.status === 207 && r.body.includes('/OpenDrive/'));
    r = await L('PROPFIND', '/OpenDrive/', null, { depth: '1' }); check('share PROPFIND works without the OS knowing any credentials', r.status === 207, r.body.slice(0, 100));
    check('hrefs are rewritten to the local share path', r.body.includes('<D:href>/OpenDrive/') && !r.body.includes('<D:href>/dav'), r.body.slice(0, 300));
    r = await L('PROPFIND', '/OpenDrive/', '<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:prop><D:quota-available-bytes/><D:quota-used-bytes/></D:prop></D:propfind>', { depth: '0' });
    check('drive size (quota) reaches Explorer through the bridge', /quota-available-bytes>\d+</.test(r.body) && /quota-used-bytes>\d+</.test(r.body), r.body.slice(0, 200));
    r = await L('MKCOL', '/OpenDrive/Docs'); check('create folder', r.status === 201, String(r.status));
    r = await L('PUT', '/OpenDrive/Docs/hello%20world.txt', 'hello from the drive'); check('save a file (with a space in its name)', r.status === 201, String(r.status));
    r = await L('GET', '/OpenDrive/Docs/hello%20world.txt'); check('read it back', r.status === 200 && r.body === 'hello from the drive');
    r = await L('PROPFIND', '/OpenDrive/Docs/', null, { depth: '1' }); check('listing shows the file under the local path', /\/OpenDrive\/Docs\/hello%20world\.txt/.test(r.body), r.body.slice(0, 400));
    r = await L('MOVE', '/OpenDrive/Docs/hello%20world.txt', null, { destination: `http://localhost:${p.port}/OpenDrive/Docs/renamed.txt` }); check('rename (MOVE with a Destination header)', r.status === 201 || r.status === 204, String(r.status));
    r = await L('COPY', '/OpenDrive/Docs/renamed.txt', null, { destination: `http://localhost:${p.port}/OpenDrive/Docs/copy.txt` }); check('copy', r.status === 201 || r.status === 204, String(r.status));
    r = await L('LOCK', '/OpenDrive/Docs/copy.txt', '<?xml version="1.0"?><D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockinfo>'); check('LOCK (needed by Finder and Office to write)', r.status === 200);
    const big = Buffer.alloc(20 << 20, 7).toString('latin1');
    r = await L('PUT', '/OpenDrive/big.bin', big); check('20 MB upload streams through', r.status === 201, String(r.status));
    r = await L('GET', '/OpenDrive/big.bin'); check('20 MB download is intact', r.status === 200 && r.body.length === big.length);
    r = await direct('GET', '/api/v1/file/Docs/renamed.txt', null, { cookie: cookies.join('; ') }); check('the web interface sees the same file (one drive, three ways in)', r.status === 200 && r.body === 'hello from the drive', String(r.status));
    r = await L('DELETE', '/OpenDrive/Docs/copy.txt'); check('delete', r.status === 204 || r.status === 200, String(r.status));

    console.log('== safety');
    r = await L('PROPFIND', '/OpenDrive/', null, { depth: '0', origin: 'https://evil.example' }); check('a web page (Origin header) cannot use the drive', r.status === 403);
    r = await L('PROPFIND', '/OpenDrive/', null, { depth: '0', 'sec-fetch-site': 'cross-site' }); check('cross-site fetches are refused', r.status === 403);
    r = await req({ proto: 'http', host: '127.0.0.1', port: p.port, method: 'PROPFIND', path: '/OpenDrive/', headers: { host: 'evil.example', depth: '0' } }); check('DNS-rebinding host names are refused', r.status === 403);
    r = await L('PROPFIND', '/OpenDrive/../../etc/passwd', null, { depth: '0' }); check('path tricks stay inside the share', r.status !== 200 || !r.body.includes('root:'));
    await p.stop();
    const wrong = proxy.create({ addr, ca, email: 'owner@example.com', secret: 'wrong' }); await wrong.start();
    r = await req({ proto: 'http', host: '127.0.0.1', port: wrong.port, method: 'PROPFIND', path: '/OpenDrive/', headers: { host: `localhost:${wrong.port}`, depth: '0' } }); check('wrong app password is refused (never silently succeeds)', r.status === 403);
    await wrong.stop();
    const leafPem = fs.readdirSync(tmp, { recursive: true }).map(String).find((f) => /(^|\/)host(\.crt|\.pem)$/.test(f));
    if (leafPem) {
      const imp = proxy.create({ addr, ca: fs.readFileSync(path.join(tmp, leafPem), 'utf8'), email: 'owner@example.com', secret }); await imp.start();
      r = await req({ proto: 'http', host: '127.0.0.1', port: imp.port, method: 'PROPFIND', path: '/OpenDrive/', headers: { host: `localhost:${imp.port}`, depth: '0' } });
      check('a host whose certificate is not from the pinned CA is refused (no credentials sent)', r.status === 502, String(r.status)); await imp.stop();
    } else check('impostor test could find the host certificate', false, 'no host cert file');
  } catch (e) { bad++; console.log('  FAIL', e && e.stack || e); }
  srv.kill(); fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`\n${ok} passed, ${bad} failed`); process.exit(bad ? 1 : 0);
})();
