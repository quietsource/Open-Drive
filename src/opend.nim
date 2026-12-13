## opend — Open Drive core daemon.
import std/[asyncdispatch, asyncnet, os, strutils, tables, json, parseopt, osproc, times, nativesockets]
import odcore/[setup, cli, tree, config, sqlite, schema, chunker, pki, tlsutil, util, identity, netif, gc, ffi]
import opend/[http, ws, state, auth, files, dav, admin, assets, mdns, watcher, tunnel]

const Version = "1.0.0"

proc usage() =
  echo "opend " & Version & " — Open Drive daemon\n\nUsage: opend [--config FILE] [--root DIR] [--files DIR]\n\n  --root   Open Drive's own data (index, certificates)\n  --files  where people's files live, as ordinary folders (e.g. an external drive; must exist)\n\nNo setup step: run it and open the address it prints."

var spa: Table[string, Asset]

proc spaHeaders(): seq[(string, string)] =
  @[("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; " &
     "media-src 'self' blob:; font-src 'self' data:; connect-src 'self'; frame-src 'self' blob:; object-src 'none'; base-uri 'none'; " &
     "form-action 'self'; frame-ancestors 'none'"), ("X-Frame-Options", "DENY"), ("Permissions-Policy", "camera=(), microphone=(), geolocation=()")]

proc serveStatic(r: Request) {.async.} =
  if r.meth notin ["GET", "HEAD"]: raise httpErr(405, "method not allowed")
  var p = r.path
  if p == "/": p = "/index.html"
  var a: Asset
  if spa.hasKey(p): a = spa[p]
  elif "." notin p.split('/')[^1] and spa.hasKey("/index.html"): p = "/index.html"; a = spa[p]   # history-mode routes
  else: raise httpErr(404, "not found")
  var hs = spaHeaders()
  hs.add ("Content-Type", a.mime)
  hs.add ("Cache-Control", if p.startsWith("/assets/"): "public, max-age=31536000, immutable" else: "no-cache")
  hs.add ("Vary", "Accept-Encoding")
  let body = if a.gz.len > 0 and "gzip" in r.header("accept-encoding"): (hs.add ("Content-Encoding", "gzip"); a.gz) else: a.raw
  await r.sendHead(200, hs, int64(body.len))
  if r.meth != "HEAD": await r.conn.sock.send(body)

proc pairPage(): string =
  let ips = localIPv4s()
  let host = if ips.len > 0: ips[0] else: "HOST"
  """<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Pair this device</title>
<body style="font:16px system-ui;max-width:42rem;margin:2rem auto;padding:0 1rem;line-height:1.5"><h1>Pair this device</h1>
<p>This host uses its own private certificate authority. Trusting it once lets this device open Open Drive over HTTPS without warnings.</p>
<ol><li>Download <a href="/.well-known/opendrive-ca.pem">the CA certificate</a>.</li>
<li><b>Verify its SHA-256 fingerprint matches what the host shows</b> (menu-bar agent or <code>odctl status</code>):<br><code style="word-break:break-all">""" & app.caFp & """</code></li>
<li>Install it:<ul><li>macOS: <code>sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain opendrive-ca.pem</code></li>
<li>Windows (admin): <code>certutil -addstore -f Root opendrive-ca.pem</code></li>
<li>Linux: copy to <code>/usr/local/share/ca-certificates/opendrive-ca.crt</code>, run <code>sudo update-ca-certificates</code></li></ul></li>
<li>Open <a href="https://""" & host & ":" & $app.cfg.portTls & """/">https://""" & host & ":" & $app.cfg.portTls & """/</a></li></ol>
<p>The certificate authority is restricted to private network names, so it cannot be used to impersonate public websites.</p>"""

proc handlePlain(r: Request) {.async.} =
  ## port 7777: only a permanent redirect to TLS, plus the public CA certificate for first-time trust.
  if r.path == "/.well-known/opendrive-ca.pem":
    await r.respond(200, readFile(app.pp.caPem), "application/x-pem-file", [("Content-Disposition", "attachment; filename=\"opendrive-ca.pem\"")]); return
  if r.path == "/pair":
    await r.respond(200, pairPage(), "text/html; charset=utf-8", [("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'")]); return
  var host = r.header("host").split(':')[0]
  for c in host:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '.', '-', '[', ']', ':'}: host = ""; break
  if host.len == 0:
    let ips = localIPv4s()
    host = if ips.len > 0: ips[0] else: "localhost"
  # plain HTTP that reached a TLS port (e.g. http://host:7778 typed in Safari) is sent to the same port over https
  let target = if r.lport != 0 and r.lport != app.cfg.portHttp: r.lport else: app.cfg.portTls
  await r.respond(308, "", "text/plain", [("Location", "https://" & host & ":" & $target & r.target)])

proc handleWs(r: Request) {.async.} =
  authenticate(r)
  let origin = r.header("origin")
  if origin.len > 0 and origin.split("://")[^1] != r.header("host"): raise httpErr(403, "cross-origin websocket refused")
  let sock = await ws.upgrade(r)
  subscribe(r.session.user.id, sock)
  sock.sendText("{\"t\":\"hello\",\"user\":" & $r.session.user.id & ",\"seq\":" & $app.db.latestSeq(r.session.user.id) & "}")
  await sock.readLoop(proc(s: string) = discard)

proc handler(r: Request) {.async.} =
  if r.plain: await handlePlain(r); return
  let p = r.path
  if p.startsWith("/api/v1/"):
    let rest = p[8 .. ^1]
    let seg = rest.split('/')[0]
    let after = if rest.len > seg.len: rest[seg.len + 1 .. ^1] else: ""
    case seg
    of "auth": await handleAuth(r, after)
    of "pair": await handlePair(r, after)
    of "tree", "file", "meta": await handleFileRoute(r, seg, if rest.len > seg.len: rest[seg.len .. ^1] else: "/")
    of "move", "copy", "trash", "zip", "versions", "search", "share", "me": await handleApiMisc(r, seg, after)
    of "sync":
      if after == "stream": await handleWs(r) else: await handleApiMisc(r, seg, after)
    of "admin": await handleAdmin(r, after)
    of "setup": await handleSetup(r)
    of "tunnel": await r.respond(200, $(%*{"url": tunnelUrl, "active": tunnelActive}), "application/json")
    else: raise httpErr(404, "not found")
  elif p == "/ws": await handleWs(r)
  elif p == "/dav" or p.startsWith("/dav/"): await handleDav(r)
  elif p == "/.well-known/opendrive-ca.pem":
    await r.respond(200, readFile(app.pp.caPem), "application/x-pem-file")
  else: await serveStatic(r)

proc currentSans(): (seq[string], seq[string]) =
  let instanceId = app.db.one("SELECT v FROM meta WHERE k='instance_id'").join("")
  var dns = @[hostLabel() & ".local", "localhost", instanceId & ".opendrive.internal"]
  if app.cfg.publicHost.len > 0 and app.cfg.publicHost notin dns: dns.add app.cfg.publicHost
  var ips = certIps()
  for x in app.cfg.extraIps:
    if inCaConstraints(x) and x notin ips: ips.add x
  (dns, ips)

proc ensureCerts() =
  if ensureCA(app.cfg, app.db): stderr.writeLine "first run: created the host certificate authority"
  let (dns, ips) = currentSans()
  # Rotation is transparent: when interface addresses change, a new leaf is issued by the same
  # pinned CA, so clients keep working without re-pairing.
  if not certCoversNames(app.pp.hostPem, dns, ips):
    stderr.writeLine "issuing host certificate for " & dns.join(",") & " " & ips.join(",")
    issueHostCert(app.pp, dns, ips)
  if not fileExists(app.pp.adminPem): issueAdminCert(app.pp)
  app.caFp = certFingerprint(app.pp.caPem)
  app.hostFp = certFingerprint(app.pp.hostPem)
  app.adminFp = certFingerprint(app.pp.adminPem)

proc memDebug() {.async.} =
  # developer aid: OD_DEBUG_MEM=1 prints allocator statistics once a second
  while true:
    await sleepAsync(1000)
    if getEnv("OD_DEBUG_MEM") == "2": GC_fullCollect()
    stderr.writeLine "mem occupied=" & $(getOccupiedMem() div 1048576) & "MiB total=" & $(getTotalMem() div 1048576) & "MiB"

proc housekeeping() {.async.} =
  var ticks = 0
  while true:
    await sleepAsync(60_000)
    inc ticks
    try:
      app.db.purgeExpired(); pruneSubs()
      if ticks mod 60 == 0:    # hourly: keep 90 days of change journal; clients behind the floor re-snapshot
        let cutoff = nowSec() - 90 * 86400
        let floor = app.db.scalarInt("SELECT COALESCE(MAX(seq),0) FROM changes WHERE ts<?", pi cutoff)
        if floor > 0:
          app.db.exec("DELETE FROM changes WHERE seq<=?", pi floor)
          app.db.exec("INSERT OR REPLACE INTO meta(k,v) VALUES('journal_floor',?)", ps $floor)
      if ticks mod 360 == 0: discard collectGarbage(app.db)
    except CatchableError as e: stderr.writeLine "housekeeping: " & e.msg

proc main() {.async.} =
  var cfgPath = defaultConfigPath()
  var rootOverride = ""
  let (_, fl) = parseCli(["config", "root", "files"])
  let dumpMdns = "mdns-dump" in fl
  if "config" in fl: cfgPath = fl["config"]
  if "root" in fl: rootOverride = fl["root"]
  if "help" in fl: usage(); quit 0
  if "version" in fl: echo Version; quit 0
  var cfg = loadConfig(cfgPath, rootOverride)
  if "files" in fl and fl["files"].len > 0: cfg.filesDir = fl["files"]; cfg.filesExplicit = true
  createDir(cfg.root)
  let db = openDb(cfg.dbPath)
  let fts = migrate(db)
  let initErr = initStorage(cfg, fts)
  if initErr.len > 0: quit initErr, 2
  app = App(cfg: cfg, db: db, pp: pkiPaths(cfg.certDir), hasFts: fts, params: chunkParamsOf(cfg), version: Version)
  ensureCerts()
  if dumpMdns:    # CI gate: print the exact mDNS announcement bytes so a test can assert nothing but {name,port,fp} is published
    let md = Mdns(instance: cfg.instanceName, host: hostLabel(), fp: app.caFp, port: cfg.portTls)
    echo toHex(cast[seq[byte]](md.announcement(localIPv4s()))); quit 0
  installTreeHook()
  spa = loadAssets()

  let lan = Listener(bindAddr: cfg.bindAddr, port: cfg.portTls, name: "tls",
                     ctx: serverContext(app.pp.hostPem, app.pp.hostKey, app.pp.caPem))
  let adm = Listener(bindAddr: cfg.adminBind, port: cfg.portAdmin, name: "admin", admin: true,
                     ctx: serverContext(app.pp.adminPem, app.pp.adminKey, app.pp.caPem))
  let plain = Listener(bindAddr: cfg.bindAddr, port: cfg.portHttp, name: "http-redirect")
  let noop = proc(r: Request) = discard
  asyncCheck lan.serve(handler, noop)
  asyncCheck adm.serve(handler, noop)
  asyncCheck plain.serve(handler, noop)
  asyncCheck housekeeping()
  asyncCheck startWatching()
  asyncCheck startTunnel(cfg.root, cfg.portTls)
  if getEnv("OD_DEBUG_MEM").len > 0: asyncCheck memDebug()

  let md = Mdns(instance: cfg.instanceName, host: hostLabel(), fp: app.caFp, port: cfg.portTls)
  try: asyncCheck md.start(proc(): seq[string] = localIPv4s())
  except CatchableError as e: stderr.writeLine "mdns disabled: " & e.msg

  when defined(macosx):
    # keep the always-on host awake while serving
    if findExe("caffeinate").len > 0:
      discard startProcess("caffeinate", args = ["-i", "-s", "-w", $getCurrentProcessId()], options = {poUsePath})

  let ips = localIPv4s()
  let hostName = hostLabel() & ".local"
  stderr.writeLine "opend " & Version & " | TLS1.3 only" & (if pqEnabled: " + PQ hybrid" else: "")
  stderr.writeLine "  app data : " & cfg.root & "   (index, certificates)"
  stderr.writeLine "  your files: " & cfg.filesDir & "/<email>/   (ordinary files and folders; trash and old versions are in each folder's hidden .opendrive/)"
  stderr.writeLine ""
  stderr.writeLine "  Open Drive is running."
  stderr.writeLine "  On this computer : https://localhost:" & $cfg.portAdmin & "/   (admin panel, this computer only)"
  stderr.writeLine "  From any device  : https://" & (if cfg.publicHost.len > 0: cfg.publicHost else: hostName) & ":" & $cfg.portTls & "/" &
                   (if cfg.extraIps.len > 0: "   or   https://" & cfg.extraIps[0] & ":" & $cfg.portTls & "/" elif ips.len > 0: "   or   https://" & ips[0] & ":" & $cfg.portTls & "/" else: "")
  if userCount(app.db) == 0:
    stderr.writeLine ""
    stderr.writeLine "  FIRST-TIME SETUP: open either address above and create the owner account."
    stderr.writeLine "  Setup code (needed from other devices; not needed at localhost): " & newSetupCode(app.db)
  stderr.writeLine ""
  stderr.writeLine "  Browsers show a one-time certificate warning (this host is its own certificate authority)."
  stderr.writeLine "  Verify it matches this fingerprint, then continue:  " & app.caFp
  stderr.writeLine "  To remove the warning permanently, see http://" & hostName & ":" & $cfg.portHttp & "/pair"
  while true: await sleepAsync(3_600_000)

waitFor main()
