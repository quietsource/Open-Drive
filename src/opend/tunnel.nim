## Auto-managed free Cloudflare Quick Tunnel (`cloudflared`).
## Runs on its own OS thread so it NEVER blocks opend's asyncdispatch event loop.
import std/[os, osproc, strutils, streams, locks]

type
  TunnelArgs = object
    rootDir: string
    portTls: int

var
  tunnelLock: Lock
  tunnelUrlVal = ""
  tunnelActiveVal = false
  tunnelThread: Thread[TunnelArgs]

initLock(tunnelLock)

proc getTunnelUrl*(): string =
  withLock(tunnelLock):
    result = tunnelUrlVal

proc isTunnelActive*(): bool =
  withLock(tunnelLock):
    result = tunnelActiveVal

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

proc ensureCloudflared(rootDir: string): string =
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

proc tunnelLoop(args: TunnelArgs) {.thread.} =
  {.cast(gcsafe).}:
    let bin = ensureCloudflared(args.rootDir)
    if bin.len == 0:
      stderr.writeLine "tunnel: cloudflared not available (install cloudflared or check internet access)"
      return

    let target = "https://127.0.0.1:" & $args.portTls
    while true:
      try:
        withLock(tunnelLock):
          tunnelUrlVal = ""
          tunnelActiveVal = false
        let p = startProcess(
          bin,
          args = ["tunnel", "--url", target, "--no-tls-verify", "--no-autoupdate"],
          options = {poStdErrToStdOut}
        )
        let outStream = p.outputStream()
        while p.running():
          if outStream != nil and not outStream.atEnd():
            let line = outStream.readLine()
            let u = extractTryCloudflareUrl(line)
            if u.len > 0:
              var changed = false
              withLock(tunnelLock):
                if tunnelUrlVal != u:
                  tunnelUrlVal = u
                  tunnelActiveVal = true
                  changed = true
              if changed:
                try: writeFile(args.rootDir / "tunnel-url.txt", u & "\n")
                except CatchableError: discard
                stderr.writeLine ""
                stderr.writeLine "  Remote access    : " & u & "   (Cloudflare Tunnel — works from anywhere)"
                stderr.writeLine ""
          else:
            sleep(250)
        withLock(tunnelLock):
          tunnelActiveVal = false
        stderr.writeLine "tunnel: cloudflared exited; restarting in 5s..."
      except CatchableError as e:
        withLock(tunnelLock):
          tunnelActiveVal = false
        stderr.writeLine "tunnel: error (" & e.msg & "); restarting in 5s..."
      sleep(5000)

proc startTunnel*(rootDir: string, portTls: int) =
  if getEnv("OD_NO_TUNNEL") == "1":
    stderr.writeLine "tunnel: disabled via OD_NO_TUNNEL=1"
    return
  createThread(tunnelThread, tunnelLoop, TunnelArgs(rootDir: rootDir, portTls: portTls))
