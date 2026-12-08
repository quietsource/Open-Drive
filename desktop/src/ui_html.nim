## Embedded setup HTML for first-run host discovery and certificate trust.
## Once connected, the WebUI window navigates directly to the full Open Drive interface
## served through the local pinned-TLS bridge (http://127.0.0.1:<port>/).

const SetupHtml* = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Connect to Open Drive</title>
<script src="/webui.js"></script>
<style>
:root{--p:#6750a4;--on-p:#fff;--pc:#eaddff;--s:#fef7ff;--sc:#f3edf7;--sch:#ece6f0;--t:#1d1b20;--tv:#49454f;--o:#79747e;--e:#b3261e;--ok:#146c2e}
@media (prefers-color-scheme: dark){:root{--p:#d0bcff;--on-p:#381e72;--pc:#4f378b;--s:#141218;--sc:#211f26;--sch:#2b2930;--t:#e6e0e9;--tv:#cac4d0;--o:#938f99;--e:#f2b8b5;--ok:#81c995}}
*{box-sizing:border-box}
body{margin:0;font:14px/20px "Segoe UI",system-ui,-apple-system,sans-serif;background:var(--s);color:var(--t)}
main{padding:28px 32px}
h1{font:400 26px/32px inherit;margin:12px 0 4px}
p{color:var(--tv);margin:4px 0 16px}
.logo{width:56px;height:56px;border-radius:16px;background:var(--p);display:grid;place-items:center}
label{display:block;margin:14px 0 4px;font-weight:500}
input{width:100%;height:48px;border:1px solid var(--o);border-radius:12px;background:transparent;color:inherit;font:16px inherit;padding:0 14px}
input:focus{outline:2px solid var(--p);border-color:transparent}
button{height:40px;border:0;border-radius:999px;padding:0 24px;font:500 14px inherit;cursor:pointer}
.fill{background:var(--p);color:var(--on-p)}
.out{background:transparent;color:var(--p);border:1px solid var(--o)}
.txt{background:transparent;color:var(--p)}
button:disabled{opacity:.4;cursor:default}
.row{display:flex;gap:12px;margin-top:20px;flex-wrap:wrap}
#msg,#msg2{min-height:20px;margin-top:12px;color:var(--tv)}
.err{color:var(--e) !important}
.ok{color:var(--ok) !important}
.fp{font:13px ui-monospace,Menlo,Consolas,monospace;background:var(--sch);border-radius:12px;padding:14px;word-break:break-all;margin:12px 0}
.hide{display:none}
small{color:var(--tv)}
</style>
</head>
<body>
<main>
  <div class="logo">
    <svg width="36" height="36" viewBox="0 0 96 96">
      <path fill="#eaddff" d="M26 62a14 14 0 0 1 3-27 20 20 0 0 1 38 4 12 12 0 0 1-1 23z"/>
      <path d="M48 40v22m-8-8 8 8 8-8" stroke="#6750a4" stroke-width="5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
  </div>

  <section id="s1">
    <h1>Connect to your Open Drive</h1>
    <p>Connect to your Open Drive from your home network or anywhere in the world via your Cloudflare Tunnel URL.</p>
    <label for="addr">Host address or Cloudflare Tunnel URL</label>
    <input id="addr" placeholder="https://example.trycloudflare.com or 192.168.1.132:7778" autocomplete="off" spellcheck="false">
    <div class="row" style="margin-top:8px"><button class="out" id="find">Find my host automatically</button></div>
    <label for="email">Email</label>
    <input id="email" type="email" autocomplete="off">
    <label for="secret">Password</label>
    <input id="secret" type="password" autocomplete="current-password">
    <small>Use the same password you sign in with in Open Drive on the web.</small>
    <div id="msg"></div>
    <div class="row"><button class="fill" id="go">Continue</button></div>
  </section>

  <section id="s2" class="hide">
    <h1>Trust this host?</h1>
    <p>This is the fingerprint of the certificate your host presented. Check that it starts the same way as the one Open Drive shows on the host (the pairing page).</p>
    <div class="fp" id="fp"></div>
    <div id="msg2"></div>
    <div class="row">
      <button class="fill" id="trust">Trust and connect</button>
      <button class="txt" id="back">Back</button>
    </div>
  </section>
</main>
<script>
const $ = (id) => document.getElementById(id);
let probed = null, found = null;
const say = (el, t, cls = '') => { el.textContent = t || ''; el.className = cls; };

$('find').onclick = async () => {
  $('find').disabled = true;
  say($('msg'), 'Looking…');
  try {
    const f = JSON.parse(await odDiscover());
    if (!f.found) {
      say($('msg'), 'Not found. Make sure this computer is on the same network as the host, or type the address.', 'err');
    } else {
      found = f;
      $('addr').value = f.ip + ':' + f.port;
      say($('msg'), 'Found ' + (f.name || 'Open Drive') + ' at ' + f.ip + ':' + f.port, 'ok');
    }
  } catch (e) {
    say($('msg'), String(e), 'err');
  }
  $('find').disabled = false;
};

$('go').onclick = async () => {
  if (!$('addr').value.trim() || !$('email').value.trim() || !$('secret').value) {
    return say($('msg'), 'Enter the host address, your email and your password.', 'err');
  }
  $('go').disabled = true;
  say($('msg'), 'Connecting…');
  try {
    const r = JSON.parse(await odProbe($('addr').value.trim()));
    if (!r.ok) {
      say($('msg'), r.error || 'Could not reach host.', 'err');
    } else {
      probed = r;
      if (r.publicTls) {
        // Public HTTPS (e.g. Cloudflare Tunnel): sign in directly without manual fingerprint prompt
        say($('msg'), 'Signing in…');
        const payload = JSON.stringify({
          addr: probed.addr,
          ca: probed.ca,
          fp: probed.fp,
          email: $('email').value.trim(),
          secret: $('secret').value,
          name: found ? (found.name || '') : ''
        });
        const cr = JSON.parse(await odConnect(payload));
        if (!cr.ok) {
          say($('msg'), cr.error || 'Sign-in failed.', 'err');
        } else {
          say($('msg'), 'Connected. Opening Open Drive…', 'ok');
          window.location.href = cr.webUrl;
        }
      } else {
        $('fp').textContent = r.pretty;
        const adv = found && found.fp && found.fp.replace(/[^0-9a-f]/gi, '').toLowerCase() === r.fp;
        say($('msg2'), adv ? 'It matches what the host announced on your network.' : '', adv ? 'ok' : '');
        $('s1').className = 'hide';
        $('s2').className = '';
      }
    }
  } catch (e) {
    say($('msg'), String(e), 'err');
  }
  $('go').disabled = false;
};

$('back').onclick = () => { $('s2').className = 'hide'; $('s1').className = ''; };

$('trust').onclick = async () => {
  $('trust').disabled = true;
  say($('msg2'), 'Signing in…');
  try {
    const payload = JSON.stringify({
      addr: probed.addr,
      ca: probed.ca,
      fp: probed.fp,
      email: $('email').value.trim(),
      secret: $('secret').value,
      name: found ? (found.name || '') : ''
    });
    const r = JSON.parse(await odConnect(payload));
    if (!r.ok) {
      say($('msg2'), r.error || 'Sign-in failed.', 'err');
      $('trust').disabled = false;
      return;
    }
    say($('msg2'), 'Connected. Opening Open Drive…', 'ok');
    window.location.href = r.webUrl;
  } catch (e) {
    say($('msg2'), String(e), 'err');
    $('trust').disabled = false;
  }
};
</script>
</body>
</html>
"""
