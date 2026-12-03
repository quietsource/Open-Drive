## OS-specific drive mounting: Windows (WinFsp+rclone or WebDAV) and macOS (NetFS/osascript).
import std/[os, osproc, strutils]

type
  DriveInfo* = object
    mounted*: bool
    where*: string
    mode*: string

var
  currentWhere* = ""
  currentMode* = ""
  rcloneProc: Process = nil

proc isDriveSupported*(): bool =
  when defined(windows) or defined(macosx): true
  else: false

when defined(windows):
  proc winfspInstalled*(): bool =
    let pf86 = getEnv("ProgramFiles(x86)", r"C:\Program Files (x86)")
    fileExists(pf86 / "WinFsp" / "bin" / "winfsp-x64.dll")

  proc rclonePath*(): string =
    let appDir = getAppDir()
    for p in [
      appDir / "rclone" / "rclone.exe",
      appDir / "rclone.exe",
      appDir / "vendor" / "win" / "rclone.exe",
    ]:
      if fileExists(p): return p
    ""

  proc freeDriveLetter(): string =
    for ch in "ZYXWVUTSRQPONMLKJIHGFED":
      if not dirExists($ch & ":\\"):
        return $ch
    ""

  proc mountDrive*(url: string, label = "Open Drive"): DriveInfo =
    # Prefer WinFsp + bundled rclone when available
    let rcExe = rclonePath()
    if winfspInstalled() and rcExe.len > 0:
      let letter = freeDriveLetter()
      if letter.len > 0:
        let cleanUrl = url.strip(leading = false, trailing = true, chars = {'/'})
        let args = @[
          "mount", ":webdav:", letter & ":",
          "--webdav-url", cleanUrl,
          "--webdav-vendor", "other",
          "--volname", label,
          "--vfs-cache-mode", "writes",
          "--vfs-cache-max-age", "1h",
          "--dir-cache-time", "10s",
          "--attr-timeout", "10s",
          "--no-check-certificate",
          "--use-server-modtime"
        ]
        try:
          rcloneProc = startProcess(rcExe, args = args, options = {poDaemon})
          for _ in 0 ..< 30:
            if dirExists(letter & ":\\"):
              currentWhere = letter & ":\\"
              currentMode = "winfsp"
              return DriveInfo(mounted: true, where: currentWhere, mode: currentMode)
            sleep(300)
          if rcloneProc != nil:
            rcloneProc.terminate()
            rcloneProc = nil
        except CatchableError:
          discard

    # Fallback: Windows built-in WebDAV client (`net use * <url> /persistent:no`)
    let cleanUrl = url.strip(leading = false, trailing = true, chars = {'/'})
    let (outp, code) = execCmdEx("net use * \"" & cleanUrl & "\" /persistent:no")
    if code == 0:
      for word in outp.splitWhitespace():
        if word.len == 2 and word[1] == ':' and word[0] in {'A'..'Z', 'a'..'z'}:
          currentWhere = word.toUpperAscii() & "\\"
          currentMode = "webdav"
          return DriveInfo(mounted: true, where: currentWhere, mode: currentMode)
    raise newException(IOError, "Windows could not create the drive. Make sure the WebClient service is running or WinFsp is installed. (" & outp.strip() & ")")

  proc unmountDrive*() =
    if currentMode == "winfsp" and rcloneProc != nil:
      try: rcloneProc.terminate()
      except CatchableError: discard
      rcloneProc = nil
    elif currentWhere.len >= 2:
      discard execCmdEx("net use " & currentWhere[0..1] & " /delete /y")
    currentWhere = ""
    currentMode = ""

  proc openDriveFolder*() =
    if currentWhere.len > 0:
      discard startProcess("explorer.exe", args = [currentWhere], options = {poUsePath, poDaemon})

elif defined(macosx):
  proc findMacMount(url: string): string =
    let (outp, _) = execCmdEx("/sbin/mount")
    let clean = url.strip(leading = false, trailing = true, chars = {'/'})
    for line in outp.splitLines():
      if line.startsWith(clean) and "(webdav" in line:
        let onIdx = line.find(" on ")
        let parIdx = line.find(" (webdav")
        if onIdx >= 0 and parIdx > onIdx:
          return line[onIdx + 4 ..< parIdx]
    ""

  proc mountDrive*(url: string, label = "Open Drive"): DriveInfo =
    let existing = findMacMount(url)
    if existing.len > 0:
      currentWhere = existing
      currentMode = "webdav"
      return DriveInfo(mounted: true, where: currentWhere, mode: currentMode)
    let (outp, code) = execCmdEx("/usr/bin/osascript -e 'mount volume \"" & url & "\"'")
    let point = findMacMount(url)
    if point.len == 0 or code != 0:
      raise newException(IOError, "macOS could not mount the drive: " & outp.strip())
    currentWhere = point
    currentMode = "webdav"
    DriveInfo(mounted: true, where: currentWhere, mode: currentMode)

  proc unmountDrive*() =
    if currentWhere.len > 0:
      discard execCmdEx("/usr/sbin/diskutil unmount force \"" & currentWhere & "\"")
    currentWhere = ""
    currentMode = ""

  proc openDriveFolder*() =
    if currentWhere.len > 0:
      discard startProcess("/usr/bin/open", args = [currentWhere], options = {poDaemon})

else:
  proc mountDrive*(url: string, label = "Open Drive"): DriveInfo =
    DriveInfo(mounted: false, where: "", mode: "none")
  proc unmountDrive*() =
    currentWhere = ""
    currentMode = ""
  proc openDriveFolder*() =
    discard
