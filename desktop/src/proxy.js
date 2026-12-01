'use strict';
/**
 * The local drive bridge. Windows and macOS mount a WebDAV share as a real drive; this tiny server on 127.0.0.1 IS that
 * share. It forwards everything to the Open Drive host over pinned TLS 1.3 and adds the sign-in, so the operating system
 * never has to deal with certificates or credentials (which is where Windows' own WebDAV client usually trips).
 *
 *   local  http://localhost:PORT/OpenDrive/...   ->   host  https://HOST:7778/dav/...
 *
 * Only this computer can reach it, and requests that come from a web page (Origin / Sec-Fetch-* headers) are refused, so
 * a website cannot read or write your drive through it.
 */
const http = require('http');
const https = require('https');
const { EventEmitter } = require('events');
const { pinnedAgent, splitAddr } = require('./trust');

const BASE = '/OpenDrive';
const HOP = new Set(['connection', 'keep-alive', 'proxy-connection', 'proxy-authenticate', 'proxy-authorization', 'te', 'trailer', 'upgrade', 'host', 'authorization', 'origin', 'accept-encoding', 'expect']);
const DAV_HEADERS = { DAV: '1, 2', 'MS-Author-Via': 'DAV', Allow: 'OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH, LOCK, UNLOCK' };

function create({ addr, ca, email, secret }) {
  const { host, port } = splitAddr(addr);
  const agent = pinnedAgent(ca);
  const auth = 'Basic ' + Buffer.from(`${email}:${secret}`).toString('base64');
  const ev = new EventEmitter();
  let lastOk = 0, lastErr = '';
  const toHost = (p) => (p === BASE || p.startsWith(BASE + '/') ? '/dav' + p.slice(BASE.length) : null);
  const rewriteHref = (xml) => xml.replace(/(<(?:\w+:)?href>)\/dav(?=[\/<])/g, `$1${BASE}`);

  const root = (req, res) => {
    // The Windows redirector probes the server root before the share path.
    if (req.method === 'OPTIONS') { res.writeHead(200, { ...DAV_HEADERS, 'Content-Length': 0 }); return res.end(); }
    if (req.method === 'PROPFIND' && (req.url === '/' || req.url === '')) {
      const depth = req.headers.depth === '0' ? 0 : 1;
      const entry = (h) => `<D:response><D:href>${h}</D:href><D:propstat><D:prop><D:displayname>${h === '/' ? '' : 'OpenDrive'}</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>`;
      const body = `<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">${entry('/')}${depth ? entry(BASE + '/') : ''}</D:multistatus>`;
      res.writeHead(207, { 'Content-Type': 'application/xml; charset=utf-8', 'Content-Length': Buffer.byteLength(body) }); return res.end(body);
    }
    res.writeHead(404, { 'Content-Length': 0 }); res.end();
  };

  const server = http.createServer((req, res) => {
    req.on('error', () => { /* client went away */ });
    if (!/^(localhost|127\.0\.0\.1)(:\d+)?$/i.test(req.headers.host || '')) { res.writeHead(403); return res.end('forbidden'); }
    if (req.headers.origin || (req.headers['sec-fetch-site'] && req.headers['sec-fetch-site'] !== 'none')) { res.writeHead(403); return res.end('forbidden'); }
    let url = req.url.split('?')[0];
    try { url = decodeURI(url); } catch { /* keep raw */ }
    const rawPath = req.url;                                     // forwarded as received (still percent-encoded)
    if (rawPath !== BASE && !rawPath.startsWith(BASE + '/') && !rawPath.startsWith(BASE + '?')) return root(req, res);
    const headers = {};
    for (const [k, v] of Object.entries(req.headers)) if (!HOP.has(k)) headers[k] = v;
    headers.host = port === 443 ? host : `${host}:${port}`; headers.authorization = auth; headers['accept-encoding'] = 'identity';
    if (headers.destination) {
      try { const d = new URL(headers.destination, 'http://localhost'); const p = toHost(decodeURI(d.pathname)); if (!p) { res.writeHead(502); return res.end('bad destination'); } headers.destination = `https://${headers.host}${d.pathname.replace(BASE, '/dav')}`; }
      catch { res.writeHead(400); return res.end('bad destination'); }
    }
    const up = https.request({ host, port, method: req.method, path: '/dav' + rawPath.slice(BASE.length), headers, agent }, (ur) => {
      lastOk = Date.now(); if (lastErr) { lastErr = ''; ev.emit('status', 'online'); }
      const out = {};
      for (const [k, v] of Object.entries(ur.headers)) if (!['connection', 'keep-alive', 'transfer-encoding', 'www-authenticate'].includes(k)) out[k] = v;
      if (out.location) out.location = String(out.location).replace(/^https?:\/\/[^/]+\/dav/, BASE).replace(/^\/dav/, BASE);
      if (ur.statusCode === 401) { ev.emit('status', 'auth'); res.writeHead(403, { 'Content-Length': 0 }); ur.resume(); return res.end(); }
      if ((ur.headers['content-type'] || '').includes('xml') && ur.statusCode !== 204) {
        const chunks = []; ur.on('data', (c) => chunks.push(c));
        ur.on('end', () => { const body = Buffer.from(rewriteHref(Buffer.concat(chunks).toString('utf8'))); out['content-length'] = body.length; res.writeHead(ur.statusCode, out); res.end(body); });
        return;
      }
      res.writeHead(ur.statusCode, out); ur.pipe(res);
    });
    up.on('error', (e) => { lastErr = e.message; ev.emit('status', 'offline'); if (!res.headersSent) res.writeHead(502, { 'Content-Type': 'text/plain' }); res.end('Open Drive host unreachable'); });
    res.on('close', () => { if (!res.writableEnded) up.destroy(); });
    req.pipe(up);
  });
  server.requestTimeout = 0; server.headersTimeout = 60000; server.keepAliveTimeout = 60000;
  ev.start = (listenPort = 0) => new Promise((resolve, reject) => { server.once('error', reject); server.listen(listenPort, '127.0.0.1', () => { ev.port = server.address().port; resolve(ev.port); }); });
  ev.stop = () => new Promise((r) => { agent.destroy(); server.close(() => r()); server.closeAllConnections?.(); });
  ev.url = () => `http://localhost:${ev.port}${BASE}/`;
  ev.lastOk = () => lastOk;
  return ev;
}
module.exports = { create, BASE };
