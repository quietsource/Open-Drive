import std/[os, strutils, tables, json]
import odcore/cli
import odmount/[httpc, store, pairing, syncer]
when defined(linux): import odmount/fusefs
const Version = "1.0.0"
proc usage() =
  echo """odmount """ & Version & """ — Open Drive client

  odmount pair <code | opendrive://pair?...> [--host H] [--port P] [--name NAME] [--install-ca]
  odmount status
  odmount mirror <dir> [--once] [--verbose]      full local copy, bidirectional, live
  odmount mount <mountpoint> [--cache-gb N]      on-demand drive (FUSE); files hydrate on open
Options: --config-dir DIR (default ~/.config/opendrive)"""
let (args, flags) = parseCli(["config-dir", "host", "port", "name", "cache-gb"])
let dir = flags.getOrDefault("config-dir", defaultDir())
if args.len == 0: usage(); quit 2
try:
  case args[0]
  of "pair":
    if args.len < 2: usage(); quit 2
    let info = parsePairInput(args[1], flags.getOrDefault("host", ""), parseInt(flags.getOrDefault("port", "0")))
    let cfg = pair(info, flags.getOrDefault("name", getEnv("HOSTNAME", "device")), dir, "install-ca" in flags)
    echo "paired as ", cfg.email, " (device ", cfg.deviceId, "), CA pinned: ", cfg.caFp
  of "status":
    var cfg = load(dir)
    let cl = cfg.connect()
    let (st, j) = cl.jsonReq("GET", "/api/v1/me")
    echo "host ", cfg.host, ":", cfg.port, "  device ", cfg.deviceName, " (#", cfg.deviceId, ")  CA ", cfg.caFp
    echo if st == 200: "signed in as " & j["user"]["email"].getStr() & ", " & $j["usage"]["files"].getInt() & " files" else: "not authorised (" & $st & ")"
  of "mirror":
    if args.len < 2: usage(); quit 2
    var cfg = load(dir)
    let s = newSyncer(cfg, args[1], "verbose" in flags)
    if "once" in flags:
      s.syncOnce()
      echo "up ", s.stats.up, " B (", s.stats.upChunks, " chunks), down ", s.stats.down, " B (", s.stats.downChunks, " chunks), reused ", s.stats.reusedChunks, " local chunks"
    else: s.run()
  of "mount":
    if args.len < 2: usage(); quit 2
    var cfg = load(dir)
    when defined(linux): runMount(cfg, args[1], parseInt(flags.getOrDefault("cache-gb", "0")))
    else: echo "on-demand mounting is implemented for Linux (libfuse3) only so far.\nUse mirror mode, or map the WebDAV endpoint: https://", cfg.host, ":", cfg.port, "/dav/"; quit 1
  else: usage(); quit 2
except CatchableError as e:
  stderr.writeLine "odmount: ", e.msg; quit 1
