'use strict';
const $ = (id) => document.getElementById(id);
const q = new URLSearchParams(location.search);
$('addr').value = q.get('addr') || ''; $('email').value = q.get('email') || '';
let probed = null, found = null;
const say = (el, t, err) => { el.textContent = t; el.className = err ? 'err' : ''; };
$('find').onclick = async () => {
  $('find').disabled = true; say($('msg'), 'Looking…');
  const f = await window.od.discover().catch(() => null);
  $('find').disabled = false;
  if (!f) return say($('msg'), 'Not found. Make sure this computer is on the same network as the host, or type the address.', true);
  found = f; $('addr').value = f.addr; say($('msg'), 'Found ' + (f.name || 'Open Drive') + ' at ' + f.addr);
};
$('go').onclick = async () => {
  if (!$('email').value || !$('secret').value) return say($('msg'), 'Enter the host address, your email and your password.', true);
  $('go').disabled = true; say($('msg'), 'Connecting…');
  try {
    probed = await window.od.probe($('addr').value);
    const adv = found && found.fp && found.fp.replace(/[^0-9a-f]/gi, '').toLowerCase() === probed.fp;
    $('fp').textContent = probed.pretty;
    say($('msg2'), adv ? 'It matches what the host announced on your network.' : '');
    $('s1').className = 'hide'; $('s2').className = '';
  } catch (e) { say($('msg'), cleanErr(e), true); }
  $('go').disabled = false;
};
$('back').onclick = () => { $('s2').className = 'hide'; $('s1').className = ''; };
$('trust').onclick = async () => {
  $('trust').disabled = true; say($('msg2'), 'Signing in…');
  try { await window.od.connect({ addr: probed.addr, ca: probed.ca, fp: probed.fp, email: $('email').value.trim(), secret: $('secret').value, name: found ? found.name : '' }); say($('msg2'), 'Connected. Creating your drive…'); }
  catch (e) { say($('msg2'), cleanErr(e), true); $('trust').disabled = false; }
};
const cleanErr = (e) => String(e.message || e).replace(/^Error invoking remote method '[^']+': (Error: )?/, '');
