## POSIX helpers: nanosecond stat/utimens, xattrs, inotify.
import std/[os, posix, strutils, json, base64]

type FInfo* = object
  exists*: bool
  kind*: string            # file | dir | symlink
  size*, mtimeNs*, birthNs*: int64
  mode*: int64
  ino*, dev*: int64
  nlink*: int64

proc statInfo*(path: string): FInfo =
  var st: Stat
  if lstat(path.cstring, st) != 0: return
  result.exists = true
  result.kind = if S_ISDIR(st.st_mode): "dir" elif S_ISLNK(st.st_mode): "symlink" else: "file"
  result.size = int64(st.st_size)
  when defined(macosx):
    result.mtimeNs = int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + int64(st.st_mtimespec.tv_nsec)
    result.birthNs = int64(st.st_birthtimespec.tv_sec) * 1_000_000_000 + int64(st.st_birthtimespec.tv_nsec)
  else:
    result.mtimeNs = int64(st.st_mtim.tv_sec) * 1_000_000_000 + int64(st.st_mtim.tv_nsec)
    result.birthNs = result.mtimeNs
  result.mode = int64(st.st_mode) and 0o7777
  result.ino = int64(st.st_ino); result.dev = int64(st.st_dev); result.nlink = int64(st.st_nlink)

proc utimensat(dirfd: cint, path: cstring, times: ptr Timespec, flags: cint): cint {.importc, header: "<sys/stat.h>".}
# these differ between Linux and macOS: take them from the C headers, never hard-code them
var AT_FDCWD {.importc: "AT_FDCWD", header: "<fcntl.h>".}: cint
var AT_SYMLINK_NOFOLLOW {.importc: "AT_SYMLINK_NOFOLLOW", header: "<fcntl.h>".}: cint

proc setMtimeNs*(path: string, ns: int64) =
  var ts: array[2, Timespec]
  ts[0].tv_sec = posix.Time(ns div 1_000_000_000); ts[0].tv_nsec = clong(ns mod 1_000_000_000)
  ts[1] = ts[0]
  discard utimensat(AT_FDCWD, path.cstring, addr ts[0], AT_SYMLINK_NOFOLLOW)

proc setMode*(path: string, mode: int64) = discard chmod(path.cstring, Mode(mode and 0o7777))

# ---- xattrs (Linux user.* namespace; other platforms: not preserved) ----
when defined(linux):
  proc llistxattr(p: cstring, list: cstring, size: csize_t): int {.importc, header: "<sys/xattr.h>".}
  proc lgetxattr(p: cstring, name: cstring, value: pointer, size: csize_t): int {.importc, header: "<sys/xattr.h>".}
  proc lsetxattr(p: cstring, name: cstring, value: pointer, size: csize_t, flags: cint): cint {.importc, header: "<sys/xattr.h>".}

proc readXattrs*(path: string): JsonNode =
  result = newJObject()
  when defined(linux):
    let n = llistxattr(path.cstring, nil, 0)
    if n <= 0: return
    var buf = newString(n)
    let m = llistxattr(path.cstring, buf.cstring, csize_t(n))
    if m <= 0: return
    for name in buf[0 ..< m].split('\0'):
      if not name.startsWith("user."): continue
      let vl = lgetxattr(path.cstring, name.cstring, nil, 0)
      if vl < 0: continue
      var v = newString(vl)
      if vl > 0 and lgetxattr(path.cstring, name.cstring, addr v[0], csize_t(vl)) < 0: continue
      result[name] = %base64.encode(v)

proc writeXattrs*(path: string, x: JsonNode) =
  when defined(linux):
    if x == nil or x.kind != JObject: return
    for k, v in x:
      if not k.startsWith("user."): continue
      let raw = try: base64.decode(v.getStr()) except CatchableError: continue
      discard lsetxattr(path.cstring, k.cstring, (if raw.len > 0: unsafeAddr raw[0] else: nil), csize_t(raw.len), 0)

# ---- inotify ----
when defined(linux):
  type InotifyEvent {.importc: "struct inotify_event", header: "<sys/inotify.h>".} = object
    wd: cint
    mask: uint32
    cookie: uint32
    len: uint32
  proc inotify_init1(flags: cint): cint {.importc, header: "<sys/inotify.h>".}
  proc inotify_add_watch(fd: cint, path: cstring, mask: uint32): cint {.importc, header: "<sys/inotify.h>".}
  const
    IN_MODIFY* = 0x2'u32
    IN_ATTRIB* = 0x4'u32
    IN_CLOSE_WRITE* = 0x8'u32
    IN_MOVED_FROM* = 0x40'u32
    IN_MOVED_TO* = 0x80'u32
    IN_CREATE* = 0x100'u32
    IN_DELETE* = 0x200'u32
    IN_DELETE_SELF* = 0x400'u32
    IN_ISDIR* = 0x40000000'u32
    IN_Q_OVERFLOW* = 0x4000'u32
    IN_NONBLOCK = 0o4000
    WatchMask = IN_MODIFY or IN_ATTRIB or IN_CLOSE_WRITE or IN_MOVED_FROM or IN_MOVED_TO or IN_CREATE or IN_DELETE

  type
    WatchEvent* = object
      wd*: cint
      mask*: uint32
      cookie*: uint32
      name*: string
    Watcher* = ref object
      fd*: cint
  proc newWatcher*(): Watcher = Watcher(fd: inotify_init1(IN_NONBLOCK.cint))
  proc addWatch*(w: Watcher, dir: string): cint = inotify_add_watch(w.fd, dir.cstring, WatchMask)
  proc readEvents*(w: Watcher): seq[WatchEvent] =
    var buf = newString(65536)
    let n = read(w.fd, addr buf[0], 65536)
    var off = 0
    while n > 0 and off + sizeof(InotifyEvent) <= n:
      let ev = cast[ptr InotifyEvent](addr buf[off])
      var name = ""
      if ev.len > 0:
        name = $cast[cstring](addr buf[off + sizeof(InotifyEvent)])
      result.add WatchEvent(wd: ev.wd, mask: ev.mask, cookie: ev.cookie, name: name)
      off += sizeof(InotifyEvent) + int(ev.len)
