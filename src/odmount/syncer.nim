## Mirror mode: full local copy, bidirectional, journal-driven.
##   pull: server change journal (long-poll)      push: inotify events (Linux) / dir-mtime poll fallback
## Only changed chunks move in either direction; local chunks of the previous version are reused.
import std/[os, strutils, tables, sets, json, times, posix, algorithm, monotimes, base64]
import httpc, store, transfer
import ../odcore/localfs
import ../odcore/[sqlite, chunker, ffi, util]

type
  Syncer* = ref object
    cl*: Client
    root*: string
    st: Db
    params: ChunkParams
    cursor*: int64
    dirty: Table[string, int64]          # rel path -> monotonic ms of last event
    deviceName*, deviceId*: string
    verbose*: bool
    wd: Table[cint, string]
    hlinks: Table[int64, string]
    stats*: tuple[up, down, upChunks, downChunks, reusedChunks: int64]
    when defined(linux): watcher: Watcher

proc log(s: Syncer, m: string) = (if s.verbose: stderr.writeLine "[sync] " & m)
proc ms(): int64 = getMonoTime().ticks div 1_000_000
proc abs(s: Syncer, rel: string): string = s.root & rel
proc stateDir(s: Syncer): string = s.root / ".opendrive"

proc openState(s: Syncer) =
  createDir(s.stateDir)
  s.st = openDb(s.stateDir / "state.sqlite")
  s.st.exec("PRAGMA journal_mode=WAL")
  s.st.exec("CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, kind TEXT, rev INTEGER, size INTEGER, mtime_ns INTEGER, manifest TEXT, mode INTEGER, hl INTEGER DEFAULT 0)")
  s.st.exec("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)")
  s.cursor = s.st.scalarInt("SELECT COALESCE((SELECT v FROM meta WHERE k='cursor'),0)")

proc saveCursor(s: Syncer) = s.st.exec("INSERT OR REPLACE INTO meta(k,v) VALUES('cursor',?)", ps $s.cursor)

type Row = object
  has: bool
  kind, manifest: string
  rev, size, mtimeNs, mode, hl: int64

proc getRow(s: Syncer, rel: string): Row =
  let r = s.st.one("SELECT kind,rev,size,mtime_ns,manifest,mode,hl FROM files WHERE path=?", ps rel)
  if r.len == 0: return
  Row(has: true, kind: r[0], rev: parseBiggestInt(r[1]), size: parseBiggestInt(r[2]), mtimeNs: parseBiggestInt(r[3]), manifest: r[4], mode: parseBiggestInt(r[5]), hl: parseBiggestInt(r[6]))

proc putRow(s: Syncer, rel, kind: string, rev, size, mtimeNs: int64, manifest: string, mode: int64, hl = 0'i64) =
  s.st.exec("INSERT OR REPLACE INTO files(path,kind,rev,size,mtime_ns,manifest,mode,hl) VALUES(?,?,?,?,?,?,?,?)",
            ps rel, ps kind, pi rev, pi size, pi mtimeNs, ps manifest, pi mode, pi hl)

proc delRows(s: Syncer, rel: string) =
  s.st.exec("DELETE FROM files WHERE path=? OR (path>=? AND path<?)", ps rel, ps(rel & "/"), ps(rel & "0"))

proc manifestOf(n: JsonNode): string =
  var parts: seq[string]
  if n.hasKey("chunks"):
    for c in n["chunks"]: parts.add c["h"].getStr() & ":" & $c["s"].getInt()
  parts.join(",")

proc unchangedLocally(s: Syncer, rel: string, row: Row): bool =
  let i = statInfo(s.abs(rel))
  row.has and i.exists and i.kind == row.kind and (i.kind == "dir" or (i.size == row.size and i.mtimeNs == row.mtimeNs))

proc jget(s: Syncer, path: string): (int, JsonNode) = s.cl.jsonReq("GET", path)

# ---------------------------------------------------------------------------- push
proc markDirty*(s: Syncer, rel: string) =
  if rel.startsWith("/.opendrive") or rel == "": return
  for seg in rel.split('/'):
    if isJunkName(seg): return
  s.dirty[rel] = ms()

proc commitJson(s: Syncer, rel: string, info: FInfo, kind: string, chunks: JsonNode, link: string, row: Row): (int, JsonNode) =
  var j = %*{"path": rel, "kind": kind, "mtime_ns": $info.mtimeNs, "birthtime_ns": $info.birthNs, "mode": info.mode,
             "base_rev": (if row.has: row.rev else: 0), "chunks": chunks}
  if link.len > 0: j["link"] = %link
  let x = readXattrs(s.abs(rel))
  if x.len > 0: j["xattrs"] = x
  if info.kind == "file" and info.nlink > 1: j["hardlink"] = %info.ino
  s.cl.jsonReq("POST", "/api/v1/sync/commit", j)

proc applyCommitResult(s: Syncer, rel: string, info: FInfo, kind: string, res: JsonNode, manifest: string) =
  let node = res["node"]
  let outcome = res["outcome"].getStr()
  if outcome == "conflict-lost":
    s.log("conflict on " & rel & ": server version won; keeping local copy as " & res{"conflict_path"}.getStr())
    # the journal brings the winner (and the conflict copy); drop our row so it is re-applied
    s.st.exec("DELETE FROM files WHERE path=?", ps rel)
    s.cursor = max(0'i64, s.cursor)   # nothing to do: next pull picks it up
    return
  s.putRow(rel, kind, node["rev"].getInt(), info.size, info.mtimeNs, manifest, info.mode, (if info.nlink > 1 and kind == "file": info.ino else: 0))

proc pushFile(s: Syncer, rel: string, info: FInfo, row: Row) =
  let full = s.abs(rel)
  let chunks = chunkFile(s.params, full)
  let sent = uploadMissing(s.cl, full, chunks)
  s.stats.up += sent.sentBytes; s.stats.upChunks += sent.sentChunks
  var arr = newJArray(); var man: seq[string]
  for c in chunks: arr.add %*{"h": c.hash, "s": c.len}; man.add c.hash & ":" & $c.len
  let after = statInfo(full)
  if after.mtimeNs != info.mtimeNs or after.size != info.size:
    s.markDirty(rel); return          # changed while uploading: go again
  let (st, res) = s.commitJson(rel, info, "file", arr, "", row)
  if st >= 300: raise newException(IOError, "commit failed: " & $res)
  s.applyCommitResult(rel, info, "file", res, man.join(","))
  s.log("pushed " & rel & " (" & $chunks.len & " chunks, " & $sent.sentChunks & " sent)")

proc deleteRemote(s: Syncer, rel: string) =
  let r = s.cl.request("DELETE", "/api/v1/file" & encodePath(rel))
  if r.status >= 300 and r.status != 404: raise newException(IOError, "delete failed: " & $r.status)
  s.delRows(rel)
  s.log("deleted remote " & rel)

proc pushPath(s: Syncer, rel: string) =
  let info = statInfo(s.abs(rel))
  let row = s.getRow(rel)
  if not info.exists:
    if row.has: s.deleteRemote(rel)
    return
  if row.has and s.unchangedLocally(rel, row) and (info.mode == row.mode or info.kind == "dir"): return
  case info.kind
  of "dir":
    if not row.has:
      let r = s.cl.request("PUT", "/api/v1/file" & encodePath(rel), "", @[("X-OD-Kind", "dir"), ("X-OD-Mtime-Ns", $info.mtimeNs), ("X-OD-Mode", $info.mode)])
      if r.status >= 300: raise newException(IOError, "mkdir failed: " & $r.status)
      s.putRow(rel, "dir", parseJson(r.body)["node"]["rev"].getInt(), 0, info.mtimeNs, "", info.mode)
  of "symlink":
    let target = expandSymlink(s.abs(rel))
    let (st, res) = s.commitJson(rel, info, "symlink", newJArray(), target, row)
    if st < 300: s.applyCommitResult(rel, info, "symlink", res, "")
  else:
    s.pushFile(rel, info, row)

# ---------------------------------------------------------------------------- pull
proc removeLocal(s: Syncer, rel: string) =
  let p = s.abs(rel)
  let i = statInfo(p)
  if not i.exists: return
  if i.kind == "dir": (try: removeDir(p) except OSError: discard) else: removeFile(p)

proc downloadFile(s: Syncer, rel: string, n: JsonNode) =
  let full = s.abs(rel)
  createDir(parentDir(full))
  let tmp = s.stateDir / ("dl-" & randomHex(5))
  createDir(s.stateDir)
  # delta download: reuse chunks of the previous local version when we still have it
  var old = initTable[string, tuple[off, len: int64]]()
  let row = s.getRow(rel)
  if row.has and row.kind == "file" and s.unchangedLocally(rel, row):
    var off = 0'i64
    for p in row.manifest.split(','):
      if p.len > 64:
        let sz = parseBiggestInt(p[65 .. ^1]); old[p[0 ..< 64]] = (off, sz); off += sz
  var f = open(tmp, fmWrite)
  var total = 0'i64
  try:
    for c in n["chunks"]:
      let h = c["h"].getStr()
      var data: string
      if h in old:
        data = readRange(full, old[h].off, old[h].len); inc s.stats.reusedChunks
      else:
        let r = s.cl.request("GET", "/api/v1/sync/chunk/" & h)
        if r.status != 200: raise newException(IOError, "chunk fetch failed " & $r.status)
        data = r.body
        if sha256Hex(data) != h: raise newException(IOError, "chunk corrupt in transit")
        s.stats.down += data.len; inc s.stats.downChunks
      f.write(data); total += data.len
  finally: close(f)
  let mode = if n.hasKey("mode"): n["mode"].getInt() else: 0o644
  setMode(tmp, mode)
  moveFile(tmp, full)
  let mt = parseBiggestInt(n["mtime_ns"].getStr("0"))
  if mt != 0: setMtimeNs(full, mt)
  if n.hasKey("xattrs"): writeXattrs(full, n["xattrs"])
  let i = statInfo(full)
  s.putRow(rel, "file", n["rev"].getInt(), i.size, i.mtimeNs, manifestOf(n), i.mode, n{"hardlink"}.getBiggestInt(0))
  s.log("pulled " & rel)

proc applyNode(s: Syncer, n: JsonNode) =
  let rel = n["path"].getStr()
  if rel.startsWith("/.opendrive") or n["deleted"].getBool(): return
  let row = s.getRow(rel)
  let kind = n["kind"].getStr()
  if row.has and row.rev == n["rev"].getInt() and s.unchangedLocally(rel, row): return
  let full = s.abs(rel)
  case kind
  of "dir":
    createDir(full)
    let i = statInfo(full)
    s.putRow(rel, "dir", n["rev"].getInt(), 0, i.mtimeNs, "", n["mode"].getInt(493))
  of "symlink":
    removeLocal(s, rel); createDir(parentDir(full))
    createSymlink(n["link"].getStr(), full)
    s.putRow(rel, "symlink", n["rev"].getInt(), 0, statInfo(full).mtimeNs, "", 0o777)
  else:
    let info = statInfo(full)
    if info.exists and info.kind == "file" and not (row.has and s.unchangedLocally(rel, row)):
      # local edits not yet pushed: push first so the server resolves the conflict deterministically
      s.log("local edit meets remote change on " & rel)
      s.pushPath(rel)
      let (st, fresh) = s.jget("/api/v1/meta" & encodePath(rel))
      if st == 200 and not s.getRow(rel).has: s.downloadFile(rel, fresh)    # we lost: take the winner
      return
    if info.exists and info.kind != "file": removeLocal(s, rel)
    var nn = n
    if not n.hasKey("chunks"):
      let (st, m) = s.jget("/api/v1/meta" & encodePath(rel)); if st != 200: return
      nn = m
    let hl = n{"hardlink"}.getBiggestInt(0)
    if hl != 0 and hl in s.hlinks and fileExists(s.abs(s.hlinks[hl])) and s.hlinks[hl] != rel:
      createDir(parentDir(full)); removeLocal(s, rel)
      createHardlink(s.abs(s.hlinks[hl]), full)
      let i = statInfo(full); s.putRow(rel, "file", n["rev"].getInt(), i.size, i.mtimeNs, manifestOf(nn), i.mode, hl)
    else:
      s.downloadFile(rel, nn)
      if hl != 0: s.hlinks[hl] = rel

proc snapshotApply(s: Syncer) =
  var after = ""
  while true:
    let (st, r) = s.jget("/api/v1/sync/snapshot?after=" & urlEncodePath(after).replace("/", "%2F"))
    if st != 200: raise newException(IOError, "snapshot failed: " & $r)
    for n in r["nodes"]: s.applyNode(n)
    s.cursor = max(s.cursor, r["cursor"].getBiggestInt())
    after = r["next"].getStr()
    if after.len == 0: break
  saveCursor(s)

proc pullChanges*(s: Syncer, waitSec: int): int =
  let (st, r) = s.jget("/api/v1/sync/changes?since=" & $s.cursor & "&wait=" & $waitSec)
  if st != 200: raise newException(IOError, "changes failed: " & $r)
  var needSnapshot = r{"reset"}.getBool(false)    # journal was pruned past our cursor: rebuild from a snapshot
  for c in r["changes"]:
    let seqn = c["seq"].getBiggestInt(); let rel = c["path"].getStr(); let op = c["op"].getStr()
    inc result
    try:
      case op
      of "put":
        let row = s.getRow(rel)
        if row.has and c["rev"].getInt() <= row.rev and c["device"].getInt() == s.deviceId.parseInt: discard   # our own echo
        else:
          let (ms, m) = s.jget("/api/v1/meta" & encodePath(rel))
          if ms == 200: s.applyNode(m)
      of "delete":
        let row = s.getRow(rel)
        if row.has and (row.kind == "dir" or s.unchangedLocally(rel, row)):
          s.removeLocal(rel); s.delRows(rel); s.log("removed " & rel)
        elif row.has: s.delRows(rel)      # local edits survive and will be re-pushed as a new file
      of "move":
        let dst = c["aux"].getStr()
        let row = s.getRow(rel)
        if row.has and statInfo(s.abs(rel)).exists and not statInfo(s.abs(dst)).exists:
          createDir(parentDir(s.abs(dst)))
          moveFile(s.abs(rel), s.abs(dst))
          s.st.exec("UPDATE files SET path=? || substr(path,?) WHERE path=? OR (path>=? AND path<?)", ps dst, pi(rel.len + 1), ps rel, ps(rel & "/"), ps(rel & "0"))
          s.log("moved " & rel & " -> " & dst)
        else: needSnapshot = true
      else: needSnapshot = true
    except CatchableError as e:
      s.log("failed to apply " & op & " " & rel & ": " & e.msg)
    s.cursor = seqn
  if needSnapshot: s.snapshotApply()
  s.cursor = max(s.cursor, r["latest"].getBiggestInt()) 
  if r["changes"].len == 0: discard
  saveCursor(s)

# ---------------------------------------------------------------------------- local watching
proc watchTree(s: Syncer, dir: string) =
  when defined(linux):
    if s.watcher == nil: s.watcher = newWatcher()
    let rel = if dir == s.root: "" else: dir[s.root.len .. ^1]
    if rel.startsWith("/.opendrive"): return
    let w = s.watcher.addWatch(dir)
    if w >= 0: s.wd[w] = rel
    for k, p in walkDir(dir):
      if k == pcDir and not p.endsWith(".opendrive"): s.watchTree(p)

proc scanAll(s: Syncer) =
  ## startup catch-up: compare disk with the state db once (journal-based watching takes over afterwards)
  var seen = initHashSet[string]()
  for p in walkDirRec(s.root, yieldFilter = {pcFile, pcDir, pcLinkToFile, pcLinkToDir, pcDir}, relative = true):
    let rel = "/" & p.replace('\\', '/')
    if rel.startsWith("/.opendrive"): continue
    seen.incl rel
    let row = s.getRow(rel)
    if not row.has or not s.unchangedLocally(rel, row): s.markDirty(rel)
  for r in s.st.query("SELECT path FROM files"):
    if r[0] notin seen: s.markDirty(r[0])

proc drainEvents(s: Syncer) =
  when defined(linux):
    var pendingFrom = initTable[uint32, string]()
    while true:
      let evs = s.watcher.readEvents()
      if evs.len == 0: break
      for e in evs:
        if (e.mask and IN_Q_OVERFLOW) != 0: s.scanAll(); continue
        if e.wd notin s.wd: continue
        let dir = s.wd[e.wd]
        let rel = dir & "/" & e.name
        if (e.mask and IN_MOVED_FROM) != 0:
          pendingFrom[e.cookie] = rel
        elif (e.mask and IN_MOVED_TO) != 0 and e.cookie in pendingFrom:
          let src = pendingFrom[e.cookie]; pendingFrom.del e.cookie
          # rename detection: metadata-only move on the server, then re-check content
          if s.getRow(src).has and not s.getRow(rel).has:
            let r = s.cl.request("POST", "/api/v1/move", $(%*{"from": src, "to": rel}), @[("Content-Type", "application/json")])
            if r.status < 300:
              s.st.exec("UPDATE files SET path=? || substr(path,?) WHERE path=? OR (path>=? AND path<?)", ps rel, pi(src.len + 1), ps src, ps(src & "/"), ps(src & "0"))
              s.log("renamed " & src & " -> " & rel)
              if (e.mask and IN_ISDIR) != 0: s.watchTree(s.abs(rel))
              s.markDirty(rel); continue
          s.markDirty(src); s.markDirty(rel)
          if (e.mask and IN_ISDIR) != 0: s.watchTree(s.abs(rel))
        else:
          if (e.mask and IN_CREATE) != 0 and (e.mask and IN_ISDIR) != 0:
            s.watchTree(s.abs(rel))
            for p in walkDirRec(s.abs(rel), yieldFilter = {pcFile, pcDir, pcLinkToFile}, relative = true): s.markDirty(rel & "/" & p.replace('\\', '/'))
          s.markDirty(rel)
      for c, src in pendingFrom: s.markDirty(src)    # moved out of the tree
      pendingFrom.clear()

proc processDirty(s: Syncer, quietMs: int64): int =
  let now = ms()
  var ready: seq[string]
  for p, t in s.dirty:
    if now - t >= quietMs: ready.add p
  ready.sort(proc(a, b: string): int = cmp(a.count('/'), b.count('/')))   # parents first
  for p in ready:
    s.dirty.del p
    try: s.pushPath(p); inc result
    except CatchableError as e:
      s.log("push failed for " & p & ": " & e.msg); s.dirty[p] = ms() + 5000    # retry after a pause

# ---------------------------------------------------------------------------- entry points
proc newSyncer*(cfg: var Cfg, root: string, verbose: bool): Syncer =
  createDir(root)
  result = Syncer(cl: cfg.connect(), root: root.absolutePath().normalizedPath(), verbose: verbose, deviceName: cfg.deviceName, deviceId: $cfg.deviceId)
  result.openState()
  let (st, hs) = result.cl.jsonReq("POST", "/api/v1/sync/handshake", newJObject())
  if st != 200: raise newException(IOError, "handshake failed: " & $hs)
  let c = hs["chunker"]
  result.params = ChunkParams(minSize: c["min"].getInt(), avgSize: c["avg"].getInt(), maxSize: c["max"].getInt())

proc syncOnce*(s: Syncer) =
  ## pull, push local changes, pull again — then return (used by `mirror --once` and tests)
  if s.cursor == 0: s.snapshotApply()
  discard s.pullChanges(0)
  s.scanAll()
  discard s.processDirty(0)
  discard s.pullChanges(0)

proc run*(s: Syncer) =
  if s.cursor == 0: s.snapshotApply()
  discard s.pullChanges(0)
  s.scanAll()
  when defined(linux): s.watchTree(s.root)
  s.log("watching " & s.root)
  var lastPoll = 0'i64
  while true:
    when defined(linux): s.drainEvents()
    else:
      if ms() - lastPoll > 2000: s.scanAll(); lastPoll = ms()      # fallback: stat-walk (FSEvents/RDCW backends not implemented)
    let pushed = s.processDirty(300)
    let waitSec = if s.dirty.len > 0 or pushed > 0: 0 else: 1
    try: discard s.pullChanges(waitSec)
    except CatchableError as e:
      s.log("pull failed: " & e.msg); sleep(2000)
    if waitSec == 0: sleep(100)
