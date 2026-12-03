## Settings live in the per-user app-data folder (`config.json`).
import std/[os, json, base64]

type
  DesktopConfig* = object
    `addr`*: string
    email*: string
    secret*: string
    ca*: string
    fp*: string
    port*: int
    autoMount*: bool
    name*: string
    winfsp*: string

proc configDir*(): string =
  when defined(windows):
    let base = getEnv("APPDATA", getHomeDir())
    result = base / "OpenDrive"
  elif defined(macosx):
    result = getHomeDir() / "Library" / "Application Support" / "OpenDrive"
  else:
    result = getConfigDir() / "OpenDrive"

proc configPath*(): string =
  configDir() / "config.json"

proc caFilePath*(): string =
  configDir() / "host-ca.pem"

proc defaultConfig*(): DesktopConfig =
  DesktopConfig(autoMount: true)

proc loadConfig*(): DesktopConfig =
  result = defaultConfig()
  let path = configPath()
  if not fileExists(path):
    return
  try:
    let j = parseFile(path)
    result.`addr` = j.getOrDefault("addr").getStr("")
    result.email = j.getOrDefault("email").getStr("")
    let sec = j.getOrDefault("secret").getStr("")
    if sec.len > 4 and sec[0..3] == "raw:":
      result.secret = decode(sec[4..^1])
    else:
      result.secret = sec
    result.ca = j.getOrDefault("ca").getStr("")
    result.fp = j.getOrDefault("fp").getStr("")
    result.port = j.getOrDefault("port").getInt(0)
    if j.hasKey("autoMount"):
      result.autoMount = j["autoMount"].getBool(true)
    result.name = j.getOrDefault("name").getStr("")
    result.winfsp = j.getOrDefault("winfsp").getStr("")
  except CatchableError:
    result = defaultConfig()

proc saveConfig*(c: DesktopConfig) =
  createDir(configDir())
  let j = %*{
    "addr": c.`addr`,
    "email": c.email,
    "secret": if c.secret.len > 0: "raw:" & encode(c.secret) else: "",
    "ca": c.ca,
    "fp": c.fp,
    "port": c.port,
    "autoMount": c.autoMount,
    "name": c.name,
    "winfsp": c.winfsp,
  }
  writeFile(configPath(), j.pretty())
  if c.ca.len > 0:
    writeFile(caFilePath(), c.ca)

proc clearConfig*() =
  try:
    if fileExists(configPath()): removeFile(configPath())
    if fileExists(caFilePath()): removeFile(caFilePath())
  except CatchableError:
    discard

proc isConfigured*(c: DesktopConfig): bool =
  c.`addr`.len > 0 and c.email.len > 0 and c.secret.len > 0 and c.ca.len > 0
