## Open Drive desktop app (Windows + macOS) built with Nim-WebUI.
## Same behavior as the Electron app:
##   * First run: setup window to find host, confirm certificate fingerprint, and sign in.
##   * Configured: starts the local pinned-TLS bridge, mounts the real drive, and opens
##     the full Open Drive interface (files, sharing, trash, Open Notes, settings, admin)
##     directly inside the Nim-WebUI window.
import std/[json, strutils]
import webui
import config, trust, discovery, proxy, drive, ui_html

var
  cfg: DesktopConfig
  mainWin: Window
  bridgeStarted = false

proc ensureBridgeAndMount() =
  if not isConfigured(cfg): return
  if not bridgeStarted:
    let port = startBridge(cfg.`addr`, cfg.ca, cfg.email, cfg.secret, cfg.port)
    cfg.port = port
    saveConfig(cfg)
    bridgeStarted = true
  if isDriveSupported() and cfg.autoMount and currentWhere.len == 0:
    try:
      discard mountDrive(getBridgeUrl(), "Open Drive")
    except CatchableError:
      discard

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

    ensureBridgeAndMount()
    mainWin.setSize(1280, 820)
    e.returnString($(%*{"ok": true, "webUrl": getWebUrl()}))
  except CatchableError as err:
    e.returnString($(%*{"ok": false, "error": err.msg}))

proc main() =
  cfg = loadConfig()
  mainWin = newWindow()

  if isConfigured(cfg):
    ensureBridgeAndMount()
    mainWin.setSize(1280, 820)
    if not mainWin.showWv(getWebUrl()):
      discard mainWin.show(getWebUrl())
  else:
    mainWin.setSize(520, 700)
    mainWin.bind("odDiscover", handleDiscover)
    mainWin.bind("odProbe", handleProbe)
    mainWin.bind("odConnect", handleConnect)
    if not mainWin.showWv(SetupHtml):
      discard mainWin.show(SetupHtml)

  webui.wait()
  unmountDrive()
  stopBridge()
  webui.clean()

when isMainModule:
  main()
