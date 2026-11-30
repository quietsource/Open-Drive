import std/[os, strutils]
import toml

type Config* = object
  path*: string
  bindAddr*: string
  portHttp*, portTls*, portAdmin*: int
  instanceName*: string
  publicHost*: string
  root*: string
  maxCacheGb*: int
  smtpHost*, smtpUser*, smtpPass*, smtpFrom*: string
  smtpPort*: int
  inviteTtlMin*: int
  chunkMinKiB*, chunkAvgMiB*, chunkMaxMiB*: int
  chunkAvgKiBOverride*: int       # test hook only (not in the public config reference)
  packSmall*: bool
  conflictPolicy*: string
  requireTotp*: bool

proc loadConfig*(path: string, rootOverride = ""): Config =
  var t: Toml
  if path.len > 0 and fileExists(path): t = parseToml(readFile(path))
  result = Config(
    path: path,
    bindAddr: t.getStr("server.bind", "0.0.0.0"),
    portHttp: t.getInt("server.port_http", 7777),
    portTls: t.getInt("server.port_tls", 7778),
    portAdmin: t.getInt("server.port_admin", 7779),
    instanceName: t.getStr("server.instance_name", "Open Drive"),
    publicHost: t.getStr("server.public_host", ""),
    root: t.getStr("storage.root", "/var/lib/opendrive"),
    maxCacheGb: t.getInt("storage.max_cache_gb", 0),
    smtpHost: t.getStr("identity.smtp_host", ""), smtpUser: t.getStr("identity.smtp_user", ""),
    smtpPass: t.getStr("identity.smtp_pass", ""), smtpFrom: t.getStr("identity.smtp_from", ""),
    smtpPort: t.getInt("identity.smtp_port", 465),
    inviteTtlMin: t.getInt("identity.invite_ttl_minutes", 10),
    chunkMinKiB: t.getInt("sync.chunk_min_kib", 512),
    chunkAvgMiB: t.getInt("sync.chunk_avg_mib", 4),
    chunkMaxMiB: t.getInt("sync.chunk_max_mib", 8),
    chunkAvgKiBOverride: t.getInt("sync.chunk_avg_kib_dev", 0),
    packSmall: t.getBool("sync.pack_small_files", true),
    conflictPolicy: t.getStr("sync.conflict_policy", "lww-keep-both"),
    requireTotp: t.getBool("security.require_totp", false))
  if rootOverride.len > 0: result.root = rootOverride

proc certDir*(c: Config): string = c.root / "certs"
proc dbPath*(c: Config): string = c.root / "index.sqlite"
proc auditPath*(c: Config): string = c.root / "audit.jsonl"
