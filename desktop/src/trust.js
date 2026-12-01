'use strict';
// Trust only the host's own certificate authority (never the public CAs), TLS 1.3 only.
const crypto = require('crypto');
const https = require('https');
const tls = require('tls');

const fingerprint = (pem) => crypto.createHash('sha256').update(new crypto.X509Certificate(pem).raw).digest('hex');
const pretty = (hex) => hex.replace(/(..)(?!$)/g, '$1:').toUpperCase();
const norm = (s) => String(s || '').replace(/[^0-9a-f]/gi, '').toLowerCase();

function splitAddr(addr) {
  const i = addr.lastIndexOf(':');
  return i < 0 ? { host: addr, port: 443 } : { host: addr.slice(0, i), port: parseInt(addr.slice(i + 1), 10) || 443 };
}
/** Only home-network addresses are ever used. */
function isPrivate(host) {
  if (/^(10\.|192\.168\.|169\.254\.|127\.)/.test(host) || host === 'localhost') return true;
  const m = /^172\.(\d+)\./.exec(host);
  if (m) return +m[1] >= 16 && +m[1] <= 31;
  return /\.local$/i.test(host) || /^(fe80:|fd)/i.test(host);
}
/**
 * Connections to the host. The CA is pinned and TLS is 1.3 only. The chain is checked here (leaf signed by the pinned CA,
 * within its validity) rather than by the TLS library: Electron's Node uses BoringSSL, which cannot evaluate the IP-address
 * name constraints our CA carries. The socket is handed to the HTTP layer only AFTER it has been verified, so no request
 * (and no credential) is ever written to an unverified peer.
 */
class PinnedAgent extends https.Agent {
  constructor(ca) { super({ keepAlive: true, maxSockets: 16 }); this.ca = ca; }
  createConnection(options, cb) {
    const s = tls.connect({ ...options, ca: undefined, rejectUnauthorized: false, minVersion: 'TLSv1.3', maxVersion: 'TLSv1.3' });
    s.once('error', (e) => cb(e));
    s.once('secureConnect', () => {
      const c = s.getPeerX509Certificate && s.getPeerX509Certificate();
      if (!c || !issuedBy(c.toString(), this.ca)) { const e = new Error('The host presented a certificate that was not issued by your Open Drive.'); s.destroy(e); return cb(e); }
      s.removeAllListeners('error'); s.on('error', () => { /* surfaced through the request */ });
      cb(null, s);
    });
  }
}
const pinnedAgent = (ca) => new PinnedAgent(ca);

/** Download the host's (public) CA certificate without trusting anything yet; the user confirms its fingerprint. */
function fetchCa(addr) {
  const { host, port } = splitAddr(addr);
  return new Promise((resolve, reject) => {
    const req = https.request({ host, port, path: '/.well-known/opendrive-ca.pem', method: 'GET', rejectUnauthorized: false, minVersion: 'TLSv1.3', timeout: 6000 }, (res) => {
      if (res.statusCode !== 200) { res.resume(); return reject(new Error(`That address did not answer like Open Drive (${res.statusCode}).`)); }
      let b = ''; res.setEncoding('utf8'); res.on('data', (d) => (b += d)); res.on('end', () => resolve(b));
    });
    req.on('timeout', () => req.destroy(new Error('Timed out. Is the host on this network?')));
    req.on('error', (e) => reject(new Error(e.code === 'ECONNREFUSED' ? 'Connection refused. Check the address and port.' : e.message)));
    req.end();
  });
}
/** Is this leaf certificate (PEM) issued by the pinned CA? Used for the app window's certificate check. */
function issuedBy(leafPem, caPem) {
  try {
    const leaf = new crypto.X509Certificate(leafPem), ca = new crypto.X509Certificate(caPem);
    const now = Date.now();
    return leaf.verify(ca.publicKey) && new Date(leaf.validFrom) <= now && now <= new Date(leaf.validTo);
  } catch { return false; }
}
module.exports = { fingerprint, pretty, norm, splitAddr, isPrivate, pinnedAgent, fetchCa, issuedBy };
