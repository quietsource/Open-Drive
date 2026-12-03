## odctl — Open Drive admin CLI. Talks to the same SQLite index the daemon uses (WAL), so it also
## works while opend is stopped. Changes such as device revocation take effect immediately because
## opend consults the index on every request.
import std/[os, strutils, parseopt, times, tables, nativesockets, json]
import odcore/[cli, config, sqlite, schema, identity, pki, util, gc, netif, tree, ffi, setup]

const Version = "1.0.0"
const DefaultConfig = """# Open Drive daemon configuration. There is intentionally no TLS section:
# TLS 1.3 is always on and has no settings.
[server]
bind = "0.0.0.0"
port_http = 7777        # permanent redirect to the TLS port (plus the public CA certificate)
port_tls  = 7778
port_admin = 7779       # loopback-only admin listener
instance_name = "Open Drive"
# public_host = "mac-mini.local"   # name used in invite links

[storage]
root = "$ROOT"
max_cache_gb = 0        # 0 = unlimited

[identity]
smtp_host = ""          # leave empty: no outbound network calls are ever made
smtp_port = 465
smtp_user = ""
smtp_pass = ""
smtp_from = ""          # sender of invite e-mail (the admin address); empty = the inviting admin's email
invite_ttl_minutes = 10

[sync]
chunk_min_kib = 512
chunk_avg_mib = 4
chunk_max_mib = 8
pack_small_files = true
conflict_policy = "lww-keep-both"

[security]
require_totp = false
"""

proc usage() =
  echo """odctl """ & Version & """ — Open Drive admin

  odctl init --admin-email EMAIL [--config FILE] [--root DIR]
  odctl status
  odctl user list | add EMAIL [--role member|admin|owner|guest] | invite EMAIL | remove EMAIL
            | role EMAIL ROLE | disable EMAIL | enable EMAIL
  odctl device list | revoke ID
  odctl pair EMAIL                  print a 10-minute pairing code / URI for a new device
  odctl user folder EMAIL PATH      use an EXISTING folder (e.g. on an external drive) as that user's files, in place
  odctl reindex                     re-read every library folder from disk (the daemon also does this continuously)
  odctl gc [--dry-run]              remove abandoned upload staging, stale temp files, orphaned old versions
  odctl scrub                       detect silent disk corruption (re-hash files whose size/mtime are unchanged)
  odctl backup DEST                 copy the index + certificates (your files are plain folders: back them up with any tool)
  odctl audit [N]                   last N audit events

Global options: --config FILE (default /etc/opendrive/opend.toml)  --root DIR (storage root)"""

var cfgPath = defaultConfigPath()
var rootOverride = ""
var flags: Table[string, string]
var args: seq[string]

proc die(msg: string) = stderr.writeLine "odctl: " & msg; quit 1

proc openAll(): (Config, Db) =
  let cfg = loadConfig(cfgPath, rootOverride)
  if not fileExists(cfg.dbPath): die "no Open Drive instance at " & cfg.root & " (run `odctl init` first)"
  let db = openDb(cfg.dbPath)
  let fts = migrate(db)
  let err = initStorage(cfg, fts)
  if err.len > 0: die err
  (cfg, db)

proc hostLabel(): string =
  var h = getHostname().toLowerAscii.replace(".local", "")
  for c in h.mitems:
    if c notin {'a'..'z', '0'..'9', '-'}: c = '-'
  if h.len == 0: "opendrive" else: h

proc cmdInit() =
  let email = flags.getOrDefault("admin-email", "")
  if email.len == 0: die "--admin-email is required"
  if not validEmail(email): die "invalid email address"
  var cfg = loadConfig(cfgPath, rootOverride)
  if cfgPath.len > 0 and not fileExists(cfgPath):
    try:
      createDir(parentDir(cfgPath))
      writeFile(cfgPath, DefaultConfig.replace("$ROOT", cfg.root))
      echo "wrote ", cfgPath
    except OSError, IOError: echo "note: could not write ", cfgPath, " (", getCurrentExceptionMsg(), "); using defaults"
  createDir(cfg.root)
  if fileExists(cfg.dbPath) and openDb(cfg.dbPath).scalarInt("SELECT COUNT(*) FROM users") > 0: die "already initialised (users exist)"
  let db = openDb(cfg.dbPath)
  discard migrate(db)
  db.exec("INSERT OR IGNORE INTO meta(k,v) VALUES('instance_id', ?)", ps randomHex(4))
  let initErr = initStorage(cfg, false)
  if initErr.len > 0: die initErr
  let pp = pkiPaths(cfg.certDir)
  if not fileExists(pp.caPem):
    createCA(pp)
    echo "created host CA (name-constrained to private network names)"
  let instanceId = db.one("SELECT v FROM meta WHERE k='instance_id'").join("")
  let ips = certIps()
  issueHostCert(pp, @[hostLabel() & ".local", "localhost", instanceId & ".opendrive.internal"], ips)
  issueAdminCert(pp)
  let (_, code) = db.addUser(email, "owner", cfg.inviteTtlMin)
  echo "\nOpen Drive initialised in ", cfg.root
  echo "CA fingerprint (sha256): ", certFingerprint(pp.caPem)
  echo "\nOwner invite for ", email, " (valid ", cfg.inviteTtlMin, " minutes, single use):\n\n    ", code
  echo "\nStart the daemon:  opend", (if cfgPath.len > 0: " --config " & cfgPath else: "")
  echo "Redeem the invite at  https://localhost:", cfg.portAdmin, "/invite  (admin panel) or https://", hostLabel(), ".local:", cfg.portTls, "/invite"

proc cmdStatus() =
  let (cfg, db) = openAll()
  let pp = pkiPaths(cfg.certDir)
  if "json" in flags:
    var devs = newJArray()
    for d in db.query("SELECT d.id,d.name,u.email,d.revoked,d.last_seen FROM devices d JOIN users u ON u.id=d.user_id ORDER BY d.id"):
      devs.add %*{"id": parseInt(d[0]), "name": d[1], "email": d[2], "revoked": d[3] == "1", "last_seen": parseInt(d[4])}
    var us = newJArray()
    for u in db.listUsers(): us.add %*{"id": u.id, "email": u.email, "role": u.role, "state": u.state}
    echo $(%*{"instance": cfg.instanceName, "ca_fingerprint": certFingerprint(pp.caPem), "addresses": localIPv4s(),
              "ports": {"tls": cfg.portTls, "admin": cfg.portAdmin, "http": cfg.portHttp}, "devices": devs, "users": us,
              "files": db.scalarInt("SELECT COUNT(*) FROM nodes WHERE kind='file' AND deleted=0")})
    return
  echo "instance      : ", cfg.instanceName
  echo "storage root  : ", cfg.root
  echo "CA fingerprint: ", certFingerprint(pp.caPem), "   (compare this when pairing a new device)"
  echo "ports         : https ", cfg.portTls, "  admin(loopback) ", cfg.portAdmin, "  redirect ", cfg.portHttp
  echo "users         : ", db.scalarInt("SELECT COUNT(*) FROM users"), "   devices: ", db.scalarInt("SELECT COUNT(*) FROM devices WHERE revoked=0"),
       "   files: ", db.scalarInt("SELECT COUNT(*) FROM nodes WHERE kind='file' AND deleted=0"),
       "   stored: ", db.scalarInt("SELECT COALESCE(SUM(size),0) FROM nodes WHERE kind='file' AND deleted=0") div 1024 div 1024, " MiB"
  echo "addresses     : ", localIPv4s().join(", ")
  echo "app data      : ", cfg.root
  for u in db.listUsers(): echo "  files of ", alignLeft(u.email, 30), libRoot(db, u.id), (if libOnline(db, u.id): "" else: "   [OFFLINE]")

proc cmdUser() =
  let (cfg, db) = openAll()
  if args.len < 2: usage(); quit 2
  case args[1]
  of "list":
    echo align("ID", 4), "  ", alignLeft("EMAIL", 36), alignLeft("ROLE", 8), "STATE"
    for u in db.listUsers(): echo align($u.id, 4), "  ", alignLeft(u.email, 36), alignLeft(u.role, 8), u.state, (if u.totpEnabled: "  2fa" else: "")
  of "add":
    if args.len < 3: die "usage: odctl user add EMAIL [--role member]"
    let role = flags.getOrDefault("role", "member")
    try:
      let (id, code) = db.addUser(args[2], role, cfg.inviteTtlMin)
      echo "created ", args[2], " (id ", id, ", ", role, ")\ninvite code (", cfg.inviteTtlMin, " min, single use):\n\n    ", code
    except AuthError as e: die e.msg
  of "invite":
    let (ok, u) = db.userByEmail(args[2])
    if not ok: die "no such user"
    if u.state != "invited": die "user already redeemed their invite"
    echo "new invite code: ", db.createInvite(u.id, cfg.inviteTtlMin)
  of "remove":
    let (ok, u) = db.userByEmail(args[2])
    if not ok: die "no such user"
    if u.role == "owner" and db.scalarInt("SELECT COUNT(*) FROM users WHERE role='owner'") <= 1: die "cannot remove the last owner"
    db.exec("DELETE FROM users WHERE id=?", pi u.id)
    echo "removed ", u.email, " (their chunks are reclaimed by `odctl gc`)"
  of "role":
    if args.len < 4 or args[3] notin Roles: die "usage: odctl user role EMAIL owner|admin|member|guest"
    let (ok, u) = db.userByEmail(args[2])
    if not ok: die "no such user"
    if u.role == "owner" and args[3] != "owner" and db.scalarInt("SELECT COUNT(*) FROM users WHERE role='owner'") <= 1: die "cannot demote the last owner"
    db.exec("UPDATE users SET role=? WHERE id=?", ps args[3], pi u.id)
    echo "ok"
  of "folder":
    if args.len < 4: die "usage: odctl user folder EMAIL /absolute/path/to/existing/folder"
    let (ok, u) = db.userByEmail(args[2])
    if not ok: die "no such user"
    try: db.setLibraryRoot(u.id, args[3])
    except TreeError as e: die e.msg
    echo "ok: ", u.email, "'s files are now the folder ", args[3], " (used in place; nothing was copied or moved)\nrun `odctl reindex` (or just start opend) to index it"
  of "disable", "enable":
    let (ok, u) = db.userByEmail(args[2])
    if not ok: die "no such user"
    db.exec("UPDATE users SET state=? WHERE id=?", ps(if args[1] == "disable": "disabled" else: "active"), pi u.id)
    if args[1] == "disable": db.exec("DELETE FROM sessions WHERE user_id=?", pi u.id)
    echo "ok"
  else: usage(); quit 2

proc cmdDevice() =
  let (_, db) = openAll()
  if args.len < 2: usage(); quit 2
  case args[1]
  of "list":
    for d in db.query("SELECT d.id,d.name,u.email,d.revoked,d.last_seen,d.cert_fp FROM devices d JOIN users u ON u.id=d.user_id ORDER BY d.id"):
      echo align(d[0], 4), "  ", alignLeft(d[1], 24), alignLeft(d[2], 30), (if d[3] == "1": "REVOKED " else: "active  "), d[5][0 ..< 16]
  of "revoke":
    if args.len < 3: die "usage: odctl device revoke ID"
    db.revokeDevice(parseBiggestInt(args[2]))
    echo "revoked; takes effect on the device's next request (immediately)"
  else: usage(); quit 2

proc cmdPair() =
  let (cfg, db) = openAll()
  if args.len < 2: die "usage: odctl pair EMAIL"
  let (ok, u) = db.userByEmail(args[1])
  if not ok or u.state != "active": die "no active user with that email"
  let t = db.createPairToken(u.id)
  let pp = pkiPaths(cfg.certDir)
  let ips = localIPv4s()
  if "json" in flags:
    echo $(%*{"code": formatCode(t), "uri": "opendrive://pair?host=" & (if ips.len > 0: ips[0] else: hostLabel() & ".local") & "&port=" & $cfg.portTls & "&fp=" & certFingerprint(pp.caPem) & "&tok=" & t, "expires_in": 600})
    return
  echo "Pairing code (10 minutes, single use):\n\n    ", formatCode(t), "\n"
  echo "URI (for the QR code): opendrive://pair?host=", (if ips.len > 0: ips[0] else: hostLabel() & ".local"), "&port=", cfg.portTls, "&fp=", certFingerprint(pp.caPem), "&tok=", t

proc cmdGc() =
  let (_, db) = openAll()
  let r = collectGarbage(db, dryRun = "dry-run" in flags)
  echo (if "dry-run" in flags: "would remove " else: "removed "), r.stagedFiles, " staged upload chunks, ", r.tmpFiles, " stale temp files, ", r.orphanVersions, " orphaned version files (", r.bytes div 1024, " KiB)"

proc cmdScrub() =
  let (_, db) = openAll()
  let r = scrub(db, proc(m: string) = echo m)
  echo r.checked, " files verified (", r.baselined, " newly fingerprinted for next time), ", r.corrupt, " corrupt, ", r.missing, " missing, ", r.offline, " offline library(ies)"
  if r.corrupt > 0 or r.missing > 0 or r.offline > 0: quit 1

proc cmdReindex() =
  let (_, db) = openAll()
  var changed = 0
  for u in db.listUsers():
    if not libOnline(db, u.id): echo "skipping ", u.email, " (library offline)"; continue
    let r = reindexDir(db, u.id, "/", true, 0)
    changed += r.changed
    echo u.email, ": ", r.changed, " change(s)"
  echo changed, " change(s) total"

proc copyTree(src, dst: string) =
  createDir(dst)
  for kind, p in walkDir(src):
    let target = dst / extractFilename(p)
    if kind == pcDir: copyTree(p, target)
    elif not fileExists(target): copyFile(p, target)

proc cmdBackup() =
  let (cfg, db) = openAll()
  if args.len < 2: die "usage: odctl backup DEST"
  let dest = args[1]
  createDir(dest)
  let snap = dest / "index.sqlite"
  if fileExists(snap): removeFile(snap)
  db.exec("VACUUM INTO ?", ps snap)                       # consistent snapshot of the index
  copyTree(cfg.root / "certs", dest / "certs")
  echo "index + certificates written to ", dest
  echo "your FILES are ordinary folders; back them up with any tool (rsync, Time Machine, ...):"
  for u in db.listUsers(): echo "  ", libRoot(db, u.id)

proc cmdAudit() =
  let (cfg, _) = openAll()
  let n = if args.len > 1: parseInt(args[1]) else: 50
  if not fileExists(cfg.auditPath): echo "(no audit events yet)"; return
  let lines = readFile(cfg.auditPath).splitLines()
  for l in lines[max(0, lines.len - n - 1) .. ^1]:
    if l.len > 0: echo l

block parse:
  let (pos, fl) = parseCli(["config", "root", "admin-email", "role", "files"])
  args = pos; flags = fl
  if "config" in fl: cfgPath = fl["config"]
  if "root" in fl: rootOverride = fl["root"]
  if "files" in fl and fl["files"].len > 0: putEnv("OPENDRIVE_FILES", fl["files"])
  if "help" in fl or "h" in fl: usage(); quit 0
  if "version" in fl: echo Version; quit 0

if args.len == 0: usage(); quit 2
try:
  case args[0]
  of "init": cmdInit()
  of "status": cmdStatus()
  of "user": cmdUser()
  of "device": cmdDevice()
  of "pair": cmdPair()
  of "gc": cmdGc()
  of "reindex": cmdReindex()
  of "scrub": cmdScrub()
  of "backup": cmdBackup()
  of "audit": cmdAudit()
  else: usage(); quit 2
except CatchableError as e:
  die e.msg
