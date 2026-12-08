## Auto-managed free Cloudflare Quick Tunnel (`cloudflared`).
## Completely non-blocking (compatible with --threads:off): launches cloudflared
## writing to <root>/tunnel.log and polls the log file asynchronously every second.
import std/[asyncdispatch, os, osproc, strutils]

var
  tunnelUrlVal = ""
  tunnelActiveVal = false
  tunnelProc: Process = nil

proc getTunnelUrl*(): string = tunnelUrlVal
proc isTunnelActive*(): bool = tunnelActiveVal

proc extractTryCloudflareUrl(text: string): string =
  for line in text.splitLines():
    let idx = line.find("https://")
    if idx < 0: continue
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

proc ensureCloudflaredAsync(rootDir: string): Future[string] {.async.} =
  let onPath = findExe("cloudflared")
  if onPath.len > 0: return onPath

  let binDir = rootDir / "bin"
  createDir(binDir)
  let exeName = when defined(windows): "cloudflared.exe" else: "cloudflared"
  let localBin = binDir / exeName
  if fileExists(localBin): return localBin

  let url = cloudflaredDownloadUrl()
  stderr.writeLine "tunnel: downloading cloudflared from " & url & " ..."
  var dlProc: Process
  when defined(windows):
    dlProc = startProcess("powershell", args = ["-NoProfile", "-Command", "Invoke-WebRequest -Uri '" & url & "' -OutFile '" & localBin & "'"], options = {poUsePath})
  elif defined(macosx):
    let tgz = binDir / "cloudflared.tgz"
    dlProc = startProcess("/bin/sh", args = ["-c", "curl -fsSL '" & url & "' -o '" & tgz & "' && tar -xzf '" & tgz & "' -C '" & binDir & "' && rm -f '" & tgz & "' && chmod +x '" & localBin & "'"])
  else:
    dlProc = startProcess("/bin/sh", args = ["-c", "curl -fsSL '" & url & "' -o '" & localBin & "' && chmod +x '" & localBin & "'"])
  while dlProc.running():
    await sleepAsync(250)
  discard dlProc.waitForExit()
  if fileExists(localBin): return localBin
  ""

proc startTunnelAsync(rootDir: string, portTls: int) {.async.} =
  if getEnv("OD_NO_TUNNEL") == "1":
    stderr.writeLine "tunnel: disabled via OD_NO_TUNNEL=1"
    return

  let bin = await ensureCloudflaredAsync(rootDir)
  if bin.len == 0:
    stderr.writeLine "tunnel: cloudflared not available (install cloudflared or check internet access)"
    return

  let logPath = rootDir / "tunnel.log"
  let target = "https://127.0.0.1:" & $portTls

  while true:
    try:
      tunnelUrlVal = ""
      tunnelActiveVal = false
      try: writeFile(logPath, "")
      except CatchableError: discard

      when defined(windows):
        tunnelProc = startProcess("cmd", args = ["/c", "\"" & bin & "\" tunnel --url " & target & " --no-tls-verify --no-autoupdate > \"" & logPath & "\" 2>&1"], options = {poUsePath})
      else:
        tunnelProc = startProcess("/bin/sh", args = ["-c", "exec '" & bin & "' tunnel --url '" & target & "' --no-tls-verify --no-autoupdate > '" & logPath & "' 2>&1"])

      while tunnelProc.running():
        await sleepAsync(1000)
        if tunnelUrlVal.len == 0 and fileExists(logPath):
          let u = extractTryCloudflareUrl(readFile(logPath))
          if u.len > 0:
            tunnelUrlVal = u
            tunnelActiveVal = true
            try: writeFile(rootDir / "tunnel-url.txt", u & "\n")
            except CatchableError: discard
            stderr.writeLine ""
            stderr.writeLine "  Remote access    : " & u & "   (Cloudflare Tunnel — works from anywhere)"
            stderr.writeLine ""

      tunnelActiveVal = false
      stderr.writeLine "tunnel: cloudflared exited; restarting in 5s..."
    except CatchableError as e:
      tunnelActiveVal = false
      stderr.writeLine "tunnel: error (" & e.msg & "); restarting in 5s..."
    await sleepAsync(5000)

proc startTunnel*(rootDir: string, portTls: int) =
  asyncCheck startTunnelAsync(rootDir, portTls)
