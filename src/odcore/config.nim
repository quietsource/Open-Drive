import std/[os, strutils]
import toml
when defined(posix): import std/posix

type Config* = object
  path*: string
  bindAddr*: string
  portHttp*, portTls*, portAdmin*: int
  adminBind*: string
  adminFromLan*: bool
  extraIps*: seq[string]       # addresses clients use that the host cannot see itself (NAT'd VM, container)
  instanceName*: string
  publicHost*: string
  root*: string                # Open Drive's own data: index, certificates, upload staging
  filesDir*: string            # parent of the per-user library folders (default <root>/files)
  filesExplicit*: bool
  rescanSec*: int              # safety re-scan interval for host-side changes
  smtpHost*, smtpUser*, smtpPass*, smtpFrom*: string
  smtpPort*: int
  inviteTtlMin*: int
  chunkMinKiB*, chunkAvgMiB*, chunkMaxMiB*: int
  chunkAvgKiBOverride*: int       # test hook only (not in the public config reference)
  conflictPolicy*: string
  requireTotp*: bool

proc defaultRoot*(): string =
  ## Where data lives when nothing is configured. System-wide when running as a service/root,
  ## otherwise inside the user's own profile, so "just run it" works without privileges.
  when defined(windows): getEnv("ProgramData", "C:\\ProgramData") / "OpenDrive"
  elif defined(posix):
    if getuid() == 0: "/var/lib/opendrive"
    elif defined(macosx): getHomeDir() / "Library" / "Application Support" / "OpenDrive"
    else: (if getEnv("XDG_DATA_HOME").len > 0: getEnv("XDG_DATA_HOME") else: getHomeDir() / ".local" / "share") / "opendrive"
  else: getHomeDir() / ".opendrive"

proc defaultConfigPath*(): string =
  ## /etc/opendrive/opend.toml when present; otherwise "" (built-in defaults, no file needed)
  let sys = when defined(windows): getEnv("ProgramData", "C:\\ProgramData") / "OpenDrive" / "opend.toml" else: "/etc/opendrive/opend.toml"
  if fileExists(sys): sys else: ""

proc envInt(k: string, d: int): int = (try: parseInt(getEnv(k)) except ValueError: d)

proc loadConfig*(path: string, rootOverride = ""): Config =
  var t: Toml
  if path.len > 0 and fileExists(path): t = parseToml(readFile(path))
  result = Config(
    path: path,
    bindAddr: t.getStr("server.bind", "0.0.0.0"),
    portHttp: envInt("OPENDRIVE_PORT_HTTP", t.getInt("server.port_http", 7777)),
    portTls: envInt("OPENDRIVE_PORT_TLS", t.getInt("server.port_tls", 7778)),
    portAdmin: envInt("OPENDRIVE_PORT_ADMIN", t.getInt("server.port_admin", 7779)),
    adminFromLan: (if getEnv("OPENDRIVE_ADMIN_FROM_LAN").len > 0: getEnv("OPENDRIVE_ADMIN_FROM_LAN") in ["1", "true"] else: t.getBool("server.admin_from_lan", false)),
    adminBind: getEnv("OPENDRIVE_ADMIN_BIND", t.getStr("server.admin_bind", "127.0.0.1")),
    instanceName: t.getStr("server.instance_name", "Open Drive"),
    publicHost: getEnv("OPENDRIVE_PUBLIC_HOST", t.getStr("server.public_host", "")),
    extraIps: (let raw = getEnv("OPENDRIVE_EXTRA_IPS", t.getStr("server.extra_ips", "")); var l: seq[string]; (for x in raw.split({',', ' '}): (if x.len > 0: l.add x)); l),
    root: getEnv("OPENDRIVE_ROOT", t.getStr("storage.root", defaultRoot())),
    filesDir: getEnv("OPENDRIVE_FILES", t.getStr("storage.files", "")),
    rescanSec: t.getInt("storage.rescan_seconds", 60),
    smtpHost: t.getStr("identity.smtp_host", ""), smtpUser: t.getStr("identity.smtp_user", ""),
    smtpPass: t.getStr("identity.smtp_pass", ""), smtpFrom: t.getStr("identity.smtp_from", ""),
    smtpPort: t.getInt("identity.smtp_port", 465),
    inviteTtlMin: t.getInt("identity.invite_ttl_minutes", 10),
    chunkMinKiB: t.getInt("sync.chunk_min_kib", 512),
    chunkAvgMiB: t.getInt("sync.chunk_avg_mib", 4),
    chunkMaxMiB: t.getInt("sync.chunk_max_mib", 8),
    chunkAvgKiBOverride: t.getInt("sync.chunk_avg_kib_dev", 0),
    conflictPolicy: t.getStr("sync.conflict_policy", "lww-keep-both"),
    requireTotp: t.getBool("security.require_totp", false))
  if rootOverride.len > 0: result.root = rootOverride
  result.filesExplicit = result.filesDir.len > 0
  if result.filesDir.len == 0: result.filesDir = result.root / "files"

proc certDir*(c: Config): string = c.root / "certs"
proc dbPath*(c: Config): string = c.root / "index.sqlite"
proc auditPath*(c: Config): string = c.root / "audit.jsonl"
