## Embedded HTML/CSS/JS UI for the Nim-WebUI desktop app.

const AppHtml* = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Open Drive</title>
<script src="/webui.js"></script>
<style>
:root{--p:#6750a4;--on-p:#fff;--pc:#eaddff;--s:#fef7ff;--sc:#f3edf7;--sch:#ece6f0;--t:#1d1b20;--tv:#49454f;--o:#79747e;--e:#b3261e;--ok:#146c2e}
@media (prefers-color-scheme: dark){:root{--p:#d0bcff;--on-p:#381e72;--pc:#4f378b;--s:#141218;--sc:#211f26;--sch:#2b2930;--t:#e6e0e9;--tv:#cac4d0;--o:#938f99;--e:#f2b8b5;--ok:#81c995}}
*{box-sizing:border-box}
body{margin:0;font:14px/20px "Segoe UI",system-ui,-apple-system,sans-serif;background:var(--s);color:var(--t)}
main{max-width:560px;margin:0 auto;padding:28px 32px}
h1{font:400 26px/32px inherit;margin:14px 0 6px}
p{color:var(--tv);margin:4px 0 16px}
.logo{width:56px;height:56px;border-radius:16px;background:var(--p);display:grid;place-items:center}
label{display:block;margin:14px 0 4px;font-weight:500}
input{width:100%;height:46px;border:1px solid var(--o);border-radius:12px;background:transparent;color:inherit;font:15px inherit;padding:0 14px}
input:focus{outline:2px solid var(--p);border-color:transparent}
button{height:40px;border:0;border-radius:999px;padding:0 22px;font:500 14px inherit;cursor:pointer}
.fill{background:var(--p);color:var(--on-p)}
.out{background:transparent;color:var(--p);border:1px solid var(--o)}
.txt{background:transparent;color:var(--p)}
.danger{background:transparent;color:var(--e);border:1px solid var(--e)}
button:disabled{opacity:.4;cursor:default}
.row{display:flex;gap:10px;margin-top:18px;flex-wrap:wrap}
.msg{min-height:20px;margin-top:12px;color:var(--tv)}
.msg.err{color:var(--e)}
.msg.ok{color:var(--ok)}
.fp{font:13px ui-monospace,Menlo,Consolas,monospace;background:var(--sch);border-radius:12px;padding:14px;word-break:break-all;margin:12px 0}
.card{background:var(--sc);border-radius:16px;padding:18px 20px;margin:16px 0}
.kv{display:flex;justify-content:space-between;padding:6px 0;border-bottom:1px solid var(--sch)}
.kv:last-child{border-bottom:0}
.kv span:first-child{color:var(--tv)}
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

  <!-- Step 1: Setup -->
  <section id="s1" class="hide">
    <h1>Connect to your Open Drive</h1>
    <p>Open Drive creates a real drive on this computer backed by your Open Drive host. Everything stays on your home network.</p>
    <label for="addr">Host address</label>
    <input id="addr" placeholder="192.168.1.132:7778" autocomplete="off" spellcheck="false">
    <div class="row" style="margin-top:8px"><button class="out" id="find">Find my host automatically</button></div>
    <label for="email">Email</label>
    <input id="email" type="email" autocomplete="off">
    <label for="secret">Password</label>
    <input id="secret" type="password" autocomplete="current-password">
    <small>Use the same email and password you sign in with in Open Drive on the web.</small>
    <div id="msg" class="msg"></div>
    <div class="row">
      <button class="fill" id="go">Continue</button>
      <button class="txt hide" id="cancelSetup">Back to dashboard</button>
    </div>
  </section>

  <!-- Step 2: Fingerprint Trust -->
  <section id="s2" class="hide">
    <h1>Trust this host?</h1>
    <p>This is the SHA-256 fingerprint of the certificate your host presented. Check that it matches the fingerprint shown on your Open Drive host.</p>
    <div class="fp" id="fp"></div>
    <div id="msg2" class="msg"></div>
    <div class="row">
      <button class="fill" id="trust">Trust and connect</button>
      <button class="txt" id="back">Back</button>
    </div>
  </section>

  <!-- Step 3: Connected Dashboard -->
  <section id="s3" class="hide">
    <h1>Open Drive</h1>
    <p>Your local bridge is running and keeping your files available on this computer.</p>
    <div class="card">
      <div class="kv"><span>Host</span><strong id="dHost">-</strong></div>
      <div class="kv"><span>Account</span><strong id="dEmail">-</strong></div>
      <div class="kv"><span>Drive status</span><strong id="dStatus">Not connected</strong></div>
      <div class="kv"><span>Drive location</span><strong id="dWhere">-</strong></div>
    </div>
    <div id="msg3" class="msg"></div>
    <div class="row">
      <button class="fill" id="openWeb">Open Open Drive</button>
      <button class="out" id="openDrive">Open my drive</button>
    </div>
    <div class="row">
      <button class="out" id="toggleMount">Mount drive</button>
      <button class="txt" id="settings">Connection settings</button>
      <button class="danger" id="quit">Quit</button>
    </div>
  </section>
</main>
<script>
const $ = (id) => document.getElementById(id);
let probed = null, found = null, state = null;

function showView(id) {
  ['s1', 's2', 's3'].forEach(v => $(v).className = (v === id ? '' : 'hide'));
}
function say(el, t, cls = '') {
  el.textContent = t || '';
  el.className = 'msg' + (cls ? ' ' + cls : '');
}
function renderDashboard(st) {
  state = st;
  $('dHost').textContent = st.addr || '-';
  $('dEmail').textContent = st.email || '-';
  $('dStatus').textContent = st.status || 'Not connected';
  $('dWhere').textContent = st.where || 'Not mounted';
  $('openDrive').disabled = !st.where;
  $('toggleMount').textContent = st.where ? 'Disconnect drive' : 'Connect drive';
  $('cancelSetup').className = st.configured ? 'txt' : 'txt hide';
}

async function init() {
  try {
    const raw = await odGetState();
    const st = JSON.parse(raw);
    renderDashboard(st);
    $('addr').value = st.addr || '';
    $('email').value = st.email || '';
    if (st.configured) {
      showView('s3');
    } else {
      showView('s1');
    }
  } catch (e) {
    showView('s1');
  }
}

$('find').onclick = async () => {
  $('find').disabled = true;
  say($('msg'), 'Looking for Open Drive on your home network…');
  try {
    const raw = await odDiscover();
    const f = JSON.parse(raw);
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
    return say($('msg'), 'Enter the host address, your email, and your password.', 'err');
  }
  $('go').disabled = true;
  say($('msg'), 'Connecting to host…');
  try {
    const raw = await odProbe($('addr').value.trim());
    const r = JSON.parse(raw);
    if (!r.ok) {
      say($('msg'), r.error || 'Could not reach host.', 'err');
    } else {
      probed = r;
      $('fp').textContent = r.pretty;
      const adv = found && found.fp && found.fp.replace(/[^0-9a-f]/gi, '').toLowerCase() === r.fp;
      say($('msg2'), adv ? 'Matches what the host announced on your network.' : '', adv ? 'ok' : '');
      showView('s2');
    }
  } catch (e) {
    say($('msg'), String(e), 'err');
  }
  $('go').disabled = false;
};

$('back').onclick = () => showView('s1');
$('cancelSetup').onclick = () => showView('s3');
$('settings').onclick = () => showView('s1');

$('trust').onclick = async () => {
  $('trust').disabled = true;
  say($('msg2'), 'Signing in and mounting drive…');
  try {
    const payload = JSON.stringify({
      addr: probed.addr,
      ca: probed.ca,
      fp: probed.fp,
      email: $('email').value.trim(),
      secret: $('secret').value,
      name: found ? (found.name || '') : ''
    });
    const raw = await odConnect(payload);
    const r = JSON.parse(raw);
    if (!r.ok) {
      say($('msg2'), r.error || 'Sign-in failed.', 'err');
      $('trust').disabled = false;
      return;
    }
    renderDashboard(r.state);
    say($('msg3'), r.warning || 'Connected!', r.warning ? 'err' : 'ok');
    showView('s3');
  } catch (e) {
    say($('msg2'), String(e), 'err');
  }
  $('trust').disabled = false;
};

$('openWeb').onclick = async () => { await odOpenWeb(); };
$('openDrive').onclick = async () => { await odOpenDrive(); };
$('toggleMount').onclick = async () => {
  $('toggleMount').disabled = true;
  try {
    const raw = await odToggleMount();
    const r = JSON.parse(raw);
    renderDashboard(r.state);
    say($('msg3'), r.error || '', r.error ? 'err' : '');
  } catch (e) {
    say($('msg3'), String(e), 'err');
  }
  $('toggleMount').disabled = false;
};
$('quit').onclick = async () => { await odQuit(); };

window.addEventListener('DOMContentLoaded', () => {
  if (typeof webui !== 'undefined') {
    webui.setEventCallback((e) => {
      if (e === webui.event.CONNECTED) init();
    });
  }
  setTimeout(init, 250);
});
</script>
</body>
</html>
"""
