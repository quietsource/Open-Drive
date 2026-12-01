## Keeps the index in line with what happens to the library folders ON THE HOST (a file copied in
## with Finder, edited in an editor, deleted in a terminal, a drive that was reconnected...).
## Linux: inotify gives near-instant updates. Everywhere: a periodic stat-walk is the safety net.
## Half-written files are left alone until they stop changing; an offline library is never touched.
import std/[asyncdispatch, os, tables, strutils, monotimes]
import ../odcore/[tree, sqlite, localfs, util]
import state

type Pending = object
  owner: int64
  rel: string
  recursive: bool
  due: int64        # monotonic ms

var
  penalty = initTable[string, int64]()     # per-directory extra delay when a re-scan is expensive (big folders under heavy upload)
  dirtyDirs = initTable[string, Pending]()
  wdMap = initTable[cint, (int64, string)]()
  watchFailed = false
  rescanRunning = false
  lastRescanReport*: tuple[changed: int, ms: int64]
when defined(linux):
  var watcher: Watcher

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000
proc ownerIds(): seq[int64] =
  for r in app.db.query("SELECT id FROM users"): result.add parseBiggestInt(r[0])

proc markDirty*(owner: int64, rel: string, recursive = false, delayMs = 700'i64) =
  let k = $owner & ":" & rel
  if k in dirtyDirs:
    dirtyDirs[k].recursive = dirtyDirs[k].recursive or recursive
    dirtyDirs[k].due = max(dirtyDirs[k].due, nowMs() + max(delayMs, penalty.getOrDefault(k, 0)))
  else: dirtyDirs[k] = Pending(owner: owner, rel: rel, recursive: recursive, due: nowMs() + max(delayMs, penalty.getOrDefault(k, 0)))

proc watchTree(owner: int64, root, rel: string) =
  when defined(linux):
    if watcher == nil: return
    let disk = if rel == "/": root else: root & rel
    if not dirExists(disk): return
    let w = watcher.addWatch(disk)
    if w < 0:
      if not watchFailed:
        watchFailed = true
        stderr.writeLine "watcher: could not watch every folder (inotify limit); relying on periodic re-scans. Raise fs.inotify.max_user_watches for instant updates."
    else: wdMap[w] = (owner, rel)
    for k, p in walkDir(disk):
      if k == pcDir:
        let name = p.extractFilename()
        if rel == "/" and name == ".opendrive": continue
        watchTree(owner, root, (if rel == "/": "" else: rel) & "/" & name)

proc reconcileOwner(owner: int64, quietMs: int) {.async.} =
  ## breadth-first, one folder per step, yielding to the event loop in between so big libraries never stall requests
  if not libOnline(app.db, owner): return
  var queue = @["/"]
  var changed = 0
  while queue.len > 0:
    let rel = queue.pop()
    try:
      let r = reindexDir(app.db, owner, rel, false, quietMs)
      changed += r.changed
      if r.pending > 0: markDirty(owner, rel, false, 2500)
      for n in app.db.listDir(owner, rel):
        if n.kind == "dir": queue.add n.path
    except CatchableError as e:
      stderr.writeLine "watcher: " & rel & ": " & e.msg
    await sleepAsync(1)
  lastRescanReport = (changed, nowMs())

proc reconcileAll*(quietMs = 2000) {.async.} =
  if rescanRunning: return
  rescanRunning = true
  try:
    for o in ownerIds(): await reconcileOwner(o, quietMs)
  finally: rescanRunning = false

proc drainInotify() =
  when defined(linux):
    if watcher == nil: return
    while true:
      let evs = watcher.readEvents()
      if evs.len == 0: break
      for e in evs:
        if e.wd notin wdMap: continue
        let (owner, dir) = wdMap[e.wd]
        let isDir = (e.mask and IN_ISDIR) != 0
        if e.name == ".opendrive" and dir == "/": continue
        markDirty(owner, dir, isDir and (e.mask and (IN_CREATE or IN_MOVED_TO)) != 0)
        if isDir and (e.mask and (IN_CREATE or IN_MOVED_TO)) != 0:
          try: watchTree(owner, libRoot(app.db, owner), (if dir == "/": "" else: dir) & "/" & e.name) except CatchableError: discard

proc processDirty() =
  let n = nowMs()
  var due: seq[string]
  for k, p in dirtyDirs:
    if p.due <= n: due.add k
  for k in due:
    let p = dirtyDirs[k]
    dirtyDirs.del k
    try:
      let t0 = nowMs()
      let r = reindexDir(app.db, p.owner, p.rel, p.recursive, 2000)
      let cost = nowMs() - t0
      if cost > 30: penalty[k] = min(15000'i64, cost * 15) else: penalty.del k
      if r.pending > 0: markDirty(p.owner, p.rel, p.recursive, 2500)     # still being written: look again shortly
    except CatchableError as e: stderr.writeLine "watcher: " & e.msg

proc startWatching*() {.async.} =
  ## initial reconcile, then react to events; the periodic walk is a safety net
  when defined(linux):
    try:
      watcher = newWatcher()
      if watcher.fd >= 0:
        register(AsyncFD(watcher.fd))
        addRead(AsyncFD(watcher.fd), proc(fd: AsyncFD): bool {.gcsafe.} =
          {.cast(gcsafe).}: drainInotify()
          false)
    except CatchableError as e: stderr.writeLine "watcher: inotify unavailable (" & e.msg & ")"
  await reconcileAll(0)             # at startup, files already on disk are indexed immediately
  for o in ownerIds():
    when defined(linux):
      if libOnline(app.db, o): watchTree(o, libRoot(app.db, o), "/")
  stderr.writeLine "library index ready (" & $lastRescanReport.changed & " change(s) found on disk)"
  var sinceRescan = 0
  let every = block:
    when defined(linux): max(app.cfg.rescanSec, 600) else: app.cfg.rescanSec
  while true:
    await sleepAsync(500)
    processDirty()
    sinceRescan += 1
    if every > 0 and sinceRescan * 500 >= every * 1000:
      sinceRescan = 0
      await reconcileAll(2000)
