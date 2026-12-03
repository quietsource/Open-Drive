## Open Drive desktop app (Windows + macOS) built with Nim-WebUI.
import std/[json, strutils]
import webui
import config, trust, discovery, proxy, drive, ui_html

var
  cfg: DesktopConfig
  bridgeStarted = false
  driveStatusText = "Not connected"

proc stateJson(): JsonNode =
  let status =
    if currentWhere.len > 0: "Connected"
    elif bridgeStarted:
      let bs = getBridgeStatus()
      if bs == "auth": "Sign-in failed"
      elif bs == "offline": "Host unreachable"
      else: driveStatusText
    else: driveStatusText
  %*{
    "configured": isConfigured(cfg),
    "addr": cfg.`addr`,
    "email": cfg.email,
    "name": cfg.name,
    "status": status,
    "where": currentWhere,
    "mode": currentMode,
    "supported": isDriveSupported(),
  }

proc ensureBridgeAndMount(): string =
  if not isConfigured(cfg): return ""
  if not bridgeStarted:
    let port = startBridge(cfg.`addr`, cfg.ca, cfg.email, cfg.secret, cfg.port)
    cfg.port = port
    saveConfig(cfg)
    bridgeStarted = true
  if isDriveSupported() and cfg.autoMount and currentWhere.len == 0:
    try:
      driveStatusText = "Mounting…"
      discard mountDrive(getBridgeUrl(), "Open Drive")
      driveStatusText = "Connected"
    except CatchableError as e:
      driveStatusText = "Drive not mounted"
      return e.msg
  ""

proc handleGetState(e: Event) =
  e.returnString($stateJson())

proc handleDiscover(e: Event) =
  let d = discoverHost(3500)
  e.returnString($(%*{
    "found": d.found,
    "ip": d.ip,
    "port": d.port,
    "name": d.name,
    "fp": d.fp,
  }))

proc handleProbe(e: Event) =
  var address = e.getString().strip()
  if address.len == 0:
    e.returnString($(%*{"ok": false, "error": "Enter the host address, or use Find."}))
    return
  if ':' notin address:
    address &= ":7778"
  let (host, _) = splitAddr(address)
  if not isPrivate(host):
    e.returnString($(%*{"ok": false, "error": "Only home-network addresses can be used."}))
    return
  try:
    let ca = fetchCa(address)
    let fp = fingerprint(ca)
    e.returnString($(%*{
      "ok": true,
      "addr": address,
      "ca": ca,
      "fp": fp,
      "pretty": prettyFp(fp),
    }))
  except CatchableError as err:
    e.returnString($(%*{"ok": false, "error": err.msg}))

proc handleConnect(e: Event) =
  try:
    let j = parseJson(e.getString())
    let address = j["addr"].getStr()
    let ca = j["ca"].getStr()
    let fp = j["fp"].getStr()
    let email = j["email"].getStr()
    let secret = j["secret"].getStr()
    let name = j.getOrDefault("name").getStr("")

    let (host, _) = splitAddr(address)
    if not isPrivate(host):
      e.returnString($(%*{"ok": false, "error": "Only home-network addresses can be used."}))
      return
    if fingerprint(ca) != fp:
      e.returnString($(%*{"ok": false, "error": "Certificate changed during setup. Start again."}))
      return

    checkLogin(address, ca, email, secret)

    if bridgeStarted:
      unmountDrive()
      stopBridge()
      bridgeStarted = false

    cfg.`addr` = address
    cfg.ca = ca
    cfg.fp = fp
    cfg.email = email
    cfg.secret = secret
    cfg.name = name
    cfg.autoMount = true
    saveConfig(cfg)

    let warn = ensureBridgeAndMount()
    e.returnString($(%*{"ok": true, "warning": warn, "state": stateJson()}))
  except CatchableError as err:
    e.returnString($(%*{"ok": false, "error": err.msg}))

proc handleOpenWeb(e: Event) =
  if cfg.`addr`.len > 0:
    let (host, port) = splitAddr(cfg.`addr`)
    openUrl("https://" & host & ":" & $port & "/")
  e.returnString("ok")

proc handleOpenDrive(e: Event) =
  openDriveFolder()
  e.returnString("ok")

proc handleToggleMount(e: Event) =
  var errMsg = ""
  if currentWhere.len > 0:
    cfg.autoMount = false
    saveConfig(cfg)
    unmountDrive()
    driveStatusText = "Drive disconnected"
  else:
    cfg.autoMount = true
    saveConfig(cfg)
    errMsg = ensureBridgeAndMount()
  e.returnString($(%*{"state": stateJson(), "error": errMsg}))

proc handleQuit(e: Event) =
  unmountDrive()
  stopBridge()
  e.returnString("ok")
  webui.exit()

proc main() =
  cfg = loadConfig()
  if isConfigured(cfg):
    discard ensureBridgeAndMount()

  let win = newWindow()
  win.setSize(620, 720)
  win.bind("odGetState", handleGetState)
  win.bind("odDiscover", handleDiscover)
  win.bind("odProbe", handleProbe)
  win.bind("odConnect", handleConnect)
  win.bind("odOpenWeb", handleOpenWeb)
  win.bind("odOpenDrive", handleOpenDrive)
  win.bind("odToggleMount", handleToggleMount)
  win.bind("odQuit", handleQuit)

  win.show(AppHtml)
  webui.wait()

  unmountDrive()
  stopBridge()
  webui.clean()

when isMainModule:
  main()
