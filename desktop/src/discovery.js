'use strict';
// Find an Open Drive host on the local network (mDNS / DNS-SD _opendrive._tcp). Nothing leaves the LAN.
function find(timeoutMs = 4000, wantFp = null) {
  let mdns;
  try { mdns = require('multicast-dns')(); } catch { return Promise.resolve(null); }
  return new Promise((resolve) => {
    const svc = '_opendrive._tcp.local';
    const state = { srv: null, txt: null, a: {} };
    const done = (v) => { clearTimeout(t); try { mdns.destroy(); } catch { /* closed */ } resolve(v); };
    const t = setTimeout(() => done(null), timeoutMs);
    const check = () => {
      if (!state.srv || !state.txt) return;
      const host = String(state.srv.data.target).toLowerCase(), ip = state.a[host];
      if (!ip) return;
      const kv = {};
      for (const b of state.txt.data) { const s = b.toString(); const i = s.indexOf('='); if (i > 0) kv[s.slice(0, i)] = s.slice(i + 1); }
      const norm = (s) => String(s || '').replace(/[^0-9a-f]/gi, '').toLowerCase();
      if (wantFp && norm(wantFp) !== norm(kv.fp)) return;
      done({ ip, port: parseInt(kv.port, 10) || state.srv.data.port, name: kv.name || '', fp: kv.fp || '' });
    };
    mdns.on('response', (r) => {
      for (const a of [...r.answers, ...r.additionals]) {
        if (a.type === 'SRV' && a.name.endsWith(svc)) state.srv = a;
        else if (a.type === 'TXT' && a.name.endsWith(svc)) state.txt = a;
        else if (a.type === 'A') state.a[String(a.name).toLowerCase()] = a.data;
      }
      check();
    });
    mdns.on('error', () => done(null));
    mdns.query({ questions: [{ name: svc, type: 'PTR' }] });
    setTimeout(() => { try { mdns.query({ questions: [{ name: svc, type: 'PTR' }] }); } catch { /* closed */ } }, 1200);
  });
}
module.exports = { find };
