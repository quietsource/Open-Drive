'use strict';
// Settings live in the per-user app-data folder. The account password is encrypted with the OS keychain/DPAPI when available.
const fs = require('fs');
const path = require('path');

function create(dir, safe) {
  const file = path.join(dir, 'config.json');
  const enc = (s) => (safe && safe.isEncryptionAvailable() ? 'enc:' + safe.encryptString(s).toString('base64') : 'raw:' + Buffer.from(s).toString('base64'));
  const dec = (s) => (s.startsWith('enc:') ? safe.decryptString(Buffer.from(s.slice(4), 'base64')) : Buffer.from(s.slice(4), 'base64').toString());
  return {
    load() {
      try {
        const j = JSON.parse(fs.readFileSync(file, 'utf8'));
        return { addr: j.addr || '', email: j.email || '', secret: j.secret ? dec(j.secret) : '', ca: j.ca || '', fp: j.fp || '', port: j.port || 0, autoMount: j.autoMount !== false, name: j.name || '', winfsp: j.winfsp || '' };
      } catch { return { addr: '', email: '', secret: '', ca: '', fp: '', port: 0, autoMount: true, name: '', winfsp: '' }; }
    },
    save(c) {
      fs.mkdirSync(dir, { recursive: true });
      const out = { addr: c.addr, email: c.email, secret: c.secret ? enc(c.secret) : '', ca: c.ca, fp: c.fp, port: c.port, autoMount: c.autoMount, name: c.name, winfsp: c.winfsp || '' };
      fs.writeFileSync(file, JSON.stringify(out, null, 2), { mode: 0o600 });
    },
    clear() { try { fs.unlinkSync(file); } catch { /* none */ } },
    configured(c) { return !!(c.addr && c.email && c.secret && c.ca); },
  };
}
module.exports = { create };
