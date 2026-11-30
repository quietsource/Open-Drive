## Client-side persistent config: ~/.config/opendrive (or --config-dir / $OPENDRIVE_CONFIG).
import std/[os, json, strutils]
import httpc
import ../odcore/[tlsutil, util]

type Cfg* = object
  dir*: string
  host*: string
  port*: int
  email*, deviceName*: string
  deviceId*: int
  access*, refresh*: string
  caFp*: string

proc defaultDir*(): string =
  let e = getEnv("OPENDRIVE_CONFIG")
  if e.len > 0: return e
  when defined(windows): getEnv("APPDATA") / "OpenDrive"
  elif defined(macosx): getHomeDir() / "Library" / "Application Support" / "OpenDrive"
  else: (if getEnv("XDG_CONFIG_HOME").len > 0: getEnv("XDG_CONFIG_HOME") else: getHomeDir() / ".config") / "opendrive"

proc path*(c: Cfg, f: string): string = c.dir / f

proc save*(c: Cfg) =
  createDir(c.dir)
  let p = c.path("client.json")
  writeFile(p, $(%*{"host": c.host, "port": c.port, "email": c.email, "device_name": c.deviceName, "device_id": c.deviceId,
                    "access": c.access, "refresh": c.refresh, "ca_fp": c.caFp}))
  setFilePermissions(p, {fpUserRead, fpUserWrite})

proc load*(dir: string): Cfg =
  let p = dir / "client.json"
  if not fileExists(p): raise newException(IOError, "not paired yet — run: odmount pair <code>")
  let j = parseJson(readFile(p))
  Cfg(dir: dir, host: j["host"].getStr(), port: j["port"].getInt(), email: j["email"].getStr(), deviceName: j["device_name"].getStr(),
      deviceId: j["device_id"].getInt(), access: j["access"].getStr(), refresh: j["refresh"].getStr(), caFp: j{"ca_fp"}.getStr())

proc connect*(c: var Cfg): Client =
  ## pinned CA + device certificate (mutual TLS); tokens persist across refresh rotation
  let ctx = clientContext(c.path("ca.pem"), c.path("device.pem"), c.path("device.key"))
  result = Client(host: c.host, port: c.port, ctx: ctx, access: c.access, refresh: c.refresh)
  let dir = c.dir
  var snapshot = c
  result.onTokens = proc(a, r: string) =
    snapshot.access = a; snapshot.refresh = r; snapshot.save()
