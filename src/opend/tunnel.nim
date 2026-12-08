## Auto-managed free Cloudflare Quick Tunnel (`cloudflared`).
## Gives the Open Drive host a public HTTPS URL (https://<name>.trycloudflare.com)
## reachable from anywhere in the world with zero account or Tailscale setup.
import std/[asyncdispatch, os, osproc, strutils, streams]

var
  tunnelUrl* = ""
  tunnelActive* = false
  tunnelProc: Process = nil

proc extractTryCloudflareUrl(line: string): string =
  let idx = line.find("https://")
  if idx < 0: return ""
  var url = ""
  for i in idx ..< line.len:
    let ch = line[i]
    if ch in {'a'..'z', 'A'..'Z', '0'..'9', ':', '/', '.', '-', '_'}:
      url.add(ch)
    else:
      break
  if ".trycloudflare.com" in url:
    return url
  ""

proc cloudflaredDownloadUrl(): string =
  when defined(windows):
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe"
  elif defined(macosx):
    when defined(arm64):
      "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-darwin-arm64.tgz"
    else:
      "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-darwin-amd64.tgz"
  else:
    when defined(arm64):
      "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64"
    else:
      "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64"

proc ensureCloudflared*(rootDir: string): string =
  let onPath = findExe("cloudflared")
  if onPath.len > 0: return onPath

  let binDir = rootDir / "bin"
  createDir(binDir)
  let exeName = when defined(windows): "cloudflared.exe" else: "cloudflared"
  let localBin = binDir / exeName
  if fileExists(localBin): return localBin

  let url = cloudflaredDownloadUrl()
  stderr.writeLine "tunnel: downloading cloudflared from " & url & " ..."
  when defined(windows):
    let (_, code) = execCmdEx("powershell -NoProfile -Command \"Invoke-WebRequest -Uri '" & url & "' -OutFile '" & localBin & "'\"")
    if code == 0 and fileExists(localBin): return localBin
  elif defined(macosx):
    let tgz = binDir / "cloudflared.tgz"
    let (_, code) = execCmdEx("curl -fsSL '" & url & "' -o '" & tgz & "' && tar -xzf '" & tgz & "' -C '" & binDir & "' && rm -f '" & tgz & "' && chmod +x '" & localBin & "'")
    if code == 0 and fileExists(localBin): return localBin
  else:
    let (_, code) = execCmdEx("curl -fsSL '" & url & "' -o '" & localBin & "' && chmod +x '" & localBin & "'")
    if code == 0 and fileExists(localBin): return localBin
  ""

proc stopTunnel*() =
  tunnelActive = false
  if tunnelProc != nil:
    try: tunnelProc.terminate()
    except CatchableError: discard
    tunnelProc = nil

proc startTunnel*(rootDir: string, portTls: int) {.async.} =
  if getEnv("OD_NO_TUNNEL") == "1":
    stderr.writeLine "tunnel: disabled via OD_NO_TUNNEL=1"
    return

  let bin = ensureCloudflared(rootDir)
  if bin.len == 0:
    stderr.writeLine "tunnel: cloudflared not available (install cloudflared or check internet access)"
    return

  let target = "https://127.0.0.1:" & $portTls
  while true:
    try:
      tunnelUrl = ""
      tunnelActive = false
      tunnelProc = startProcess(
        bin,
        args = ["tunnel", "--url", target, "--no-tls-verify", "--no-autoupdate"],
        options = {poStdErrToStdOut}
      )
      let outStream = tunnelProc.outputStream()
      while tunnelProc.running():
        if outStream != nil and not outStream.atEnd():
          let line = outStream.readLine()
          let u = extractTryCloudflareUrl(line)
          if u.len > 0 and tunnelUrl != u:
            tunnelUrl = u
            tunnelActive = true
            try: writeFile(rootDir / "tunnel-url.txt", u & "\n")
            except CatchableError: discard
            stderr.writeLine ""
            stderr.writeLine "  Remote access    : " & u & "   (Cloudflare Tunnel — works from anywhere)"
            stderr.writeLine ""
        else:
          await sleepAsync(250)
      tunnelActive = false
      stderr.writeLine "tunnel: cloudflared exited; restarting in 5s..."
    except CatchableError as e:
      tunnelActive = false
      stderr.writeLine "tunnel: error (" & e.msg & "); restarting in 5s..."
    await sleepAsync(5000)
