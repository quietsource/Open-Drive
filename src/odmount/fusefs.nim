## On-demand mode: a real mounted filesystem backed by the server. Directory listings and chunks are
## fetched lazily; chunks land in an LRU disk cache; writes go to a temp file and are committed
## (chunk-level delta) on flush/close. Linux/libfuse3 only for now.
when not defined(linux): {.error: "FUSE mount is implemented for Linux/libfuse3 only".}
import std/[os, strutils, tables, json, posix, algorithm, times, monotimes, sets]
import httpc, store, transfer
import ../odcore/localfs
import ../odcore/[chunker, ffi, util]

{.passC: gorge("pkg-config --cflags fuse3").}
{.passL: gorge("pkg-config --libs fuse3").}
{.compile: "fuseshim.c".}
proc odFuseMain(argc: cint, argv: cstringArray): cint {.importc: "od_fuse_main".}

type
  Handle = ref object
    path: string
    chunks: seq[tuple[hash: string, off, size: int64]]
    size: int64
    tmp: string               # temp file when writable
    f: File
    dirty: bool
    writable: bool
    baseRev: int64
    mode: int64
  Ent = object
    kind: string
    size, mtimeNs, mode, rev: int64
    link: string

var
  cl: Client
  params: ChunkParams
  cacheDir: string
  cacheLimit: int64 = 5'i64 * 1024 * 1024 * 1024
  cacheBytes: int64
  dirCache = initTable[string, (int64, Table[string, Ent])]()
  handles = initTable[int64, Handle]()
  nextFh = 1'i64
  listing: seq[(string, bool)]
  readlinkBuf: string
  nameBuf: string
const Ttl = 2000'i64   # ms

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000
proc norm(p: string): string = (if p.len > 1 and p.endsWith("/"): p[0 ..< p.high] else: p)
proc parentP(p: string): string = (if p == "/" or p.rfind('/') <= 0: "/" else: p[0 ..< p.rfind('/')])
proc nameP(p: string): string = p[p.rfind('/') + 1 .. ^1]
proc errno(e: cint): cint = -e

proc entOf(n: JsonNode): Ent =
  Ent(kind: n["kind"].getStr(), size: n["size"].getBiggestInt(), mtimeNs: parseBiggestInt(n["mtime_ns"].getStr("0")),
      mode: n["mode"].getBiggestInt(), rev: n["rev"].getBiggestInt(), link: n{"link"}.getStr())

proc invalidate(p: string) =
  dirCache.del(parentP(p)); dirCache.del(p)

proc listDir(p: string): Table[string, Ent] =
  let cached = dirCache.getOrDefault(p, (0'i64, initTable[string, Ent]()))
  if cached[0] > nowMs(): return cached[1]
  let (st, r) = cl.jsonReq("GET", "/api/v1/tree" & encodePath(p))
  if st == 404: raise newException(KeyError, "enoent")
  if st != 200: raise newException(IOError, "list failed " & $st)
  var t = initTable[string, Ent]()
  for e in r["entries"]: t[e["name"].getStr()] = entOf(e)
  dirCache[p] = (nowMs() + Ttl, t)
  t

proc lookup(p: string): (bool, Ent) =
  if p == "/": return (true, Ent(kind: "dir", mode: 0o755, mtimeNs: nowNs()))
  let t = try: listDir(parentP(p)) except KeyError: return (false, Ent())
  let n = nameP(p)
  if n in t: (true, t[n]) else: (false, Ent())

# ---- chunk cache (LRU by mtime) -------------------------------------------------------------
proc evictIfNeeded() =
  if cacheBytes <= cacheLimit: return
  var files: seq[(times.Time, string, int64)]
  for p in walkFiles(cacheDir / "*"):
    let i = getFileInfo(p); files.add (i.lastWriteTime, p, i.size)
  files.sort(proc(a, b: (times.Time, string, int64)): int = cmp(a[0], b[0]))
  for (_, p, sz) in files:
    if cacheBytes <= cacheLimit * 9 div 10: break
    try: removeFile(p); cacheBytes -= sz except OSError: discard

proc getChunk(h: string): string =
  let p = cacheDir / h
  if fileExists(p):
    try:
      result = readFile(p)
      setLastModificationTime(p, getTime())    # touch: most recently used
      return
    except IOError: discard
  let r = cl.request("GET", "/api/v1/sync/chunk/" & h)
  if r.status != 200: raise newException(IOError, "chunk fetch " & $r.status)
  if sha256Hex(r.body) != h: raise newException(IOError, "chunk corrupt")
  let tmp = p & ".t" & randomHex(3)
  writeFile(tmp, r.body); moveFile(tmp, p)
  cacheBytes += r.body.len; evictIfNeeded()
  r.body

proc loadMeta(p: string): (bool, JsonNode) =
  let (st, j) = cl.jsonReq("GET", "/api/v1/meta" & encodePath(p))
  (st == 200, j)

proc hydrate(h: Handle) =
  ## materialise the whole file into the handle's temp file (needed before the first write)
  h.f = open(h.tmp, fmReadWrite)
  for c in h.chunks: h.f.write(getChunk(c.hash))
  h.f.flushFile()

proc commitHandle(h: Handle): cint =
  h.f.flushFile()
  let info = statInfo(h.tmp)
  let chunks = chunkFile(params, h.tmp)
  discard uploadMissing(cl, h.tmp, chunks)
  var arr = newJArray()
  for c in chunks: arr.add %*{"h": c.hash, "s": c.len}
  let (st, res) = cl.jsonReq("POST", "/api/v1/sync/commit", %*{"path": h.path, "kind": "file", "mtime_ns": $nowNs(), "mode": h.mode,
                                                              "base_rev": -1, "chunks": arr})
  if st >= 300: return errno(EIO)
  h.dirty = false
  invalidate(h.path)
  0

template guard(body: untyped): cint =
  try: body
  except KeyError: errno(ENOENT)
  except CatchableError as e:
    stderr.writeLine "odmount: " & e.msg
    errno(EIO)

# ---- callbacks (called by fuseshim.c on the FUSE loop thread; we run single-threaded: -s) -----
proc od_getattr(path: cstring, o: ptr UncheckedArray[int64]): cint {.exportc, cdecl.} =
  guard:
    let (ok, e) = lookup(norm($path))
    if not ok: return errno(ENOENT)
    o[0] = (case e.kind
            of "dir": int64(S_IFDIR) or (e.mode and 0o7777)
            of "symlink": int64(S_IFLNK) or 0o777
            else: int64(S_IFREG) or (e.mode and 0o7777))
    o[1] = (if e.kind == "symlink": e.link.len.int64 else: e.size)
    o[2] = e.mtimeNs; o[3] = (if e.kind == "dir": 2 else: 1)
    # open-for-write handles know the live size
    for h in handles.values:
      if h.path == norm($path) and h.f != nil and h.dirty:
        h.f.flushFile(); o[1] = getFileSize(h.tmp)
    0

proc od_readdir_open(path: cstring): cint {.exportc, cdecl.} =
  guard:
    listing.setLen 0
    for name, e in listDir(norm($path)):
      if name == ".conflicts": continue
      listing.add (name, e.kind == "dir")
    listing.len.cint

proc od_readdir_name(idx: cint, isdir: ptr cint): cstring {.exportc, cdecl.} =
  nameBuf = listing[idx][0]
  isdir[] = if listing[idx][1]: 1 else: 0
  nameBuf.cstring

proc newHandle(path: string): Handle =
  Handle(path: path, tmp: cacheDir / ("w-" & randomHex(6)))

proc od_open(path: cstring, flags: cint, fh: ptr int64): cint {.exportc, cdecl.} =
  guard:
    let p = norm($path)
    let (ok, m) = loadMeta(p)
    if not ok: return errno(ENOENT)
    if m["kind"].getStr() == "dir": return errno(EISDIR)
    var h = newHandle(p)
    h.size = m["size"].getBiggestInt(); h.baseRev = m["rev"].getBiggestInt(); h.mode = m["mode"].getBiggestInt()
    var off = 0'i64
    for c in m["chunks"]:
      h.chunks.add (c["h"].getStr(), off, c["s"].getBiggestInt()); off += c["s"].getBiggestInt()
    let acc = flags and O_ACCMODE
    if acc != O_RDONLY:
      h.writable = true
      if (flags and O_TRUNC) != 0:
        h.chunks = @[]; h.size = 0; h.f = open(h.tmp, fmWrite); h.f.close(); h.f = open(h.tmp, fmReadWrite); h.dirty = true
      else: h.hydrate()
    fh[] = nextFh; handles[nextFh] = h; inc nextFh
    0

proc od_create(path: cstring, mode: cint, fh: ptr int64): cint {.exportc, cdecl.} =
  guard:
    let p = norm($path)
    var h = newHandle(p); h.writable = true; h.dirty = true; h.mode = mode.int64 and 0o7777
    h.f = open(h.tmp, fmReadWrite)
    fh[] = nextFh; handles[nextFh] = h; inc nextFh
    invalidate(p)
    # make the (empty) file visible immediately; content is committed on close
    let (st, _) = cl.jsonReq("POST", "/api/v1/sync/commit", %*{"path": p, "kind": "file", "mtime_ns": $nowNs(), "mode": h.mode, "base_rev": -1, "chunks": newJArray()})
    if st >= 300: return errno(EACCES)
    0

proc od_read(fh: int64, buf: ptr UncheckedArray[char], size: clong, off: int64): cint {.exportc, cdecl.} =
  guard:
    let h = handles.getOrDefault(fh)
    if h == nil: return errno(EBADF)
    if h.f != nil:                         # writable handle: serve from the temp copy
      h.f.flushFile(); h.f.setFilePos(off)
      let n = h.f.readBuffer(buf, int(size)); return n.cint
    var done = 0
    var pos = off
    while done < size and pos < h.size:
      var found = false
      for c in h.chunks:
        if pos >= c.off and pos < c.off + c.size:
          let data = getChunk(c.hash)
          let a = int(pos - c.off); let n = min(int(size) - done, data.len - a)
          copyMem(addr buf[done], unsafeAddr data[a], n)
          done += n; pos += n; found = true; break
      if not found: break
    done.cint

proc od_write(fh: int64, buf: ptr UncheckedArray[char], size: clong, off: int64): cint {.exportc, cdecl.} =
  guard:
    let h = handles.getOrDefault(fh)
    if h == nil or h.f == nil: return errno(EBADF)
    h.f.setFilePos(off)
    if h.f.writeBuffer(buf, int(size)) != int(size): return errno(EIO)
    h.dirty = true
    size.cint

proc od_flush(fh: int64): cint {.exportc, cdecl.} =
  guard:
    let h = handles.getOrDefault(fh)
    if h != nil and h.f != nil and h.dirty: return commitHandle(h)
    0

proc od_release(fh: int64): cint {.exportc, cdecl.} =
  guard:
    let h = handles.getOrDefault(fh)
    if h == nil: return 0
    var rc = 0.cint
    if h.f != nil:
      if h.dirty: rc = commitHandle(h)
      h.f.close()
      try: removeFile(h.tmp) except OSError: discard
    handles.del fh
    rc

proc od_truncate(path: cstring, size: int64): cint {.exportc, cdecl.} =
  guard:
    let p = norm($path)
    for h in handles.values:
      if h.path == p and h.f != nil:
        h.f.flushFile(); discard truncate(h.tmp.cstring, Off(size)); h.dirty = true; return 0
    var fh: int64
    let rc = od_open(path.cstring, O_RDWR, addr fh)
    if rc != 0: return rc
    let h = handles[fh]
    discard truncate(h.tmp.cstring, Off(size)); h.dirty = true
    od_release(fh)

proc od_unlink(path: cstring): cint {.exportc, cdecl.} =
  guard:
    let r = cl.request("DELETE", "/api/v1/file" & encodePath(norm($path)))
    invalidate(norm($path))
    if r.status == 404: errno(ENOENT) elif r.status >= 300: errno(EACCES) else: 0

proc od_rmdir(path: cstring): cint {.exportc, cdecl.} =
  guard:
    let p = norm($path)
    if listDir(p).len > 0: return errno(ENOTEMPTY)
    let r = cl.request("DELETE", "/api/v1/file" & encodePath(p))
    invalidate(p)
    if r.status >= 300: errno(EACCES) else: 0

proc od_mkdir(path: cstring, mode: cint): cint {.exportc, cdecl.} =
  guard:
    let p = norm($path)
    let r = cl.request("PUT", "/api/v1/file" & encodePath(p), "", @[("X-OD-Kind", "dir"), ("X-OD-Mode", $(mode and 0o7777)), ("X-OD-Mtime-Ns", $nowNs())])
    invalidate(p)
    if r.status == 409: errno(EEXIST) elif r.status >= 300: errno(EACCES) else: 0

proc od_rename(a, b: cstring): cint {.exportc, cdecl.} =
  guard:
    let r = cl.request("POST", "/api/v1/move", $(%*{"from": norm($a), "to": norm($b), "overwrite": true}), @[("Content-Type", "application/json")])
    invalidate(norm($a)); invalidate(norm($b))
    for h in handles.values:
      if h.path == norm($a): h.path = norm($b)
    if r.status == 404: errno(ENOENT) elif r.status >= 300: errno(EACCES) else: 0

proc od_utimens(path: cstring, ns: int64): cint {.exportc, cdecl.} =
  guard:
    let (st, _) = cl.jsonReq("PATCH", "/api/v1/meta" & encodePath(norm($path)), %*{"mtime_ns": $(if ns == 0: nowNs() else: ns)})
    invalidate(norm($path))
    if st == 404: errno(ENOENT) else: 0

proc od_chmod(path: cstring, mode: cint): cint {.exportc, cdecl.} =
  guard:
    let (st, _) = cl.jsonReq("PATCH", "/api/v1/meta" & encodePath(norm($path)), %*{"mode": mode and 0o7777})
    invalidate(norm($path))
    if st == 404: errno(ENOENT) else: 0

proc od_readlink(path: cstring, buf: ptr UncheckedArray[char], size: culong): cint {.exportc, cdecl.} =
  guard:
    let (ok, e) = lookup(norm($path))
    if not ok or e.kind != "symlink": return errno(EINVAL)
    let n = min(e.link.len, int(size) - 1)
    copyMem(buf, unsafeAddr e.link[0], n); buf[n] = '\0'
    0

proc runMount*(cfg: var Cfg, mountpoint: string, cacheGb: int) =
  cl = cfg.connect()
  let (st, hs) = cl.jsonReq("POST", "/api/v1/sync/handshake", newJObject())
  if st != 200: raise newException(IOError, "handshake failed")
  let c = hs["chunker"]
  params = ChunkParams(minSize: c["min"].getInt(), avgSize: c["avg"].getInt(), maxSize: c["max"].getInt())
  cacheDir = getEnv("XDG_CACHE_HOME", getHomeDir() / ".cache") / "opendrive" / "blocks"
  createDir(cacheDir)
  if cacheGb > 0: cacheLimit = int64(cacheGb) * 1024 * 1024 * 1024
  for p in walkFiles(cacheDir / "*"): cacheBytes += getFileSize(p)
  createDir(mountpoint)
  # -f foreground, -s single-threaded (our callbacks are not re-entrant), fsname for `mount`/`df`
  var args = @["odmount", mountpoint, "-f", "-s", "-o", "fsname=opendrive,subtype=opendrive,default_permissions"]
  var argv = allocCStringArray(args)
  let rc = odFuseMain(args.len.cint, argv)
  if rc != 0: raise newException(IOError, "fuse exited with " & $rc)
