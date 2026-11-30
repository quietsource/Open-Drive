## The per-user file tree. Every node is a REAL file or folder inside the user's library folder on the
## host; SQLite is only an index over it (names, revisions, change journal, share rules, cached chunk lists).
## Trash and old versions are ordinary files under <library>/.opendrive/. Anything done to the folder on the
## host itself is detected (reindexDir) and shows up in Open Drive; anything done through Open Drive is a
## plain filesystem operation. Paths are never allowed to cross a symlink.
import std/[strutils, tables, times, os, posix]
import sqlite, util, chunker, ffi, localfs, chunkfile, staging

type
  TreeError* = object of CatchableError
    code*: int            # HTTP-ish status
  Chunk* = tuple[hash: string, size: int]
  Node* = object
    id*, owner*: int64
    path*, name*, kind*, link*, manifest*, mime*, xattrs*, vv*, chash*, manifestKey*, trash*: string
    size*, mtime*, birthtime*, mode*, rev*, hardlink*, device*, deletedAt*, conflictOf*, ino*: int64
    deleted*: bool
  CommitReq* = object
    path*, kind*, link*, xattrs*, mime*, deviceName*: string
    tmpFile*: string        # finished temp file for kind=file (inside the library's .opendrive/tmp)
    chash*: string          # sha256 of the content when the caller already knows it
    manifest*: seq[Chunk]   # chunk list when known (saves a re-read)
    mtime*, birthtime*, mode*, hardlink*: int64
    baseRev*: int64         # -1 = unconditional overwrite (web upload)
    deviceId*: int64
  CommitResult* = object
    outcome*: string        # created | updated | unchanged | conflict-won | conflict-lost
    node*: Node
    conflictPath*: string

const NodeCols = "id,owner,path,name,kind,link,manifest,mime,xattrs,vv,size,mtime,birthtime,mode,rev,hardlink,device,deleted_at,conflict_of,deleted,chash,manifest_key,trash,ino"
const MaxVersions = 50
const Meta = ".opendrive"

var
  onChange*: proc(owner: int64, seq: int64, path, op, aux: string) = nil
  storageRoot*: string               # app data: index, certs, staging
  filesBase*: string                 # default parent of per-user library folders
  filesBaseExplicit* = false         # true when the admin chose it (never auto-created: it may be an unplugged drive)
  chunkParams* = defaultParams()
  ftsOn* = false
  rootCache: Table[int64, string]

proc fail*(code: int, msg: string) {.noreturn.} =
  var e = newException(TreeError, msg)
  e.code = code
  raise e

proc toNode(r: Row): Node =
  Node(id: parseBiggestInt(r[0]), owner: parseBiggestInt(r[1]), path: r[2], name: r[3], kind: r[4],
       link: r[5], manifest: r[6], mime: r[7], xattrs: r[8], vv: r[9], size: parseBiggestInt(r[10]),
       mtime: parseBiggestInt(r[11]), birthtime: parseBiggestInt(r[12]), mode: parseBiggestInt(r[13]),
       rev: parseBiggestInt(r[14]), hardlink: parseBiggestInt(r[15]), device: parseBiggestInt(r[16]),
       deletedAt: parseBiggestInt(r[17]), conflictOf: parseBiggestInt(r[18]), deleted: r[19] == "1",
       chash: r[20], manifestKey: r[21], trash: r[22], ino: parseBiggestInt(r[23]))

proc manifestStr*(cs: seq[Chunk]): string =
  var parts: seq[string]
  for c in cs: parts.add c.hash & ":" & $c.size
  parts.join(",")

proc parseManifest*(s: string): seq[Chunk] =
  if s.len == 0: return
  for p in s.split(','):
    let i = p.find(':')
    if i == 64: result.add (hash: p[0 ..< i], size: parseInt(p[i+1 .. ^1]))

proc totalSize*(cs: seq[Chunk]): int64 =
  for c in cs: result += c.size

proc getNode*(db: Db, owner: int64, path: string, includeDeleted = false): (bool, Node) =
  ## live node; with includeDeleted, falls back to the most recently trashed node at that path
  var r = db.one("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND path=? AND deleted=0", pi owner, ps path)
  if r.len == 0 and includeDeleted:
    r = db.one("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND path=? AND deleted=1 ORDER BY deleted_at DESC LIMIT 1", pi owner, ps path)
  if r.len == 0: (false, Node()) else: (true, toNode(r))

proc nodeById*(db: Db, id: int64): (bool, Node) =
  let r = db.one("SELECT " & NodeCols & " FROM nodes WHERE id=?", pi id)
  if r.len == 0: (false, Node()) else: (true, toNode(r))

proc journal*(db: Db, owner: int64, path, op: string, rev, dev: int64, aux = ""): int64 =
  db.exec("INSERT INTO changes(owner,path,op,rev,ts,device,aux) VALUES(?,?,?,?,?,?,?)",
          pi owner, ps path, ps op, pi rev, pi nowSec(), pi dev, ps aux)
  result = db.lastId()

proc notify(owner: int64, seq: int64, path, op, aux: string) =
  if onChange != nil: onChange(owner, seq, path, op, aux)

proc guessMime*(name: string): string =
  let ext = name.rsplit('.', maxsplit = 1)[^1].toLowerAscii
  if name.find('.') < 0: return "application/octet-stream"
  case ext
  of "txt", "log", "md", "csv", "ini", "toml", "cfg", "conf": "text/plain; charset=utf-8"
  of "html", "htm": "text/html; charset=utf-8"
  of "css": "text/css; charset=utf-8"
  of "js", "mjs": "text/javascript; charset=utf-8"
  of "json": "application/json"
  of "xml": "application/xml"
  of "pdf": "application/pdf"
  of "png": "image/png"
  of "jpg", "jpeg": "image/jpeg"
  of "gif": "image/gif"
  of "webp": "image/webp"
  of "svg": "image/svg+xml"
  of "avif": "image/avif"
  of "mp4", "m4v": "video/mp4"
  of "webm": "video/webm"
  of "mov": "video/quicktime"
  of "mp3": "audio/mpeg"
  of "wav": "audio/wav"
  of "flac": "audio/flac"
  of "ogg": "audio/ogg"
  of "zip": "application/zip"
  of "py", "nim", "c", "h", "cpp", "rs", "go", "java", "ts", "sh", "yml", "yaml", "vue", "swift", "rb", "php", "sql", "lua", "kt": "text/plain; charset=utf-8"
  else: "application/octet-stream"

proc isTextMime*(m: string): bool = m.startsWith("text/") or m.startsWith("application/json") or m.startsWith("application/xml")



# ---- library folders -----------------------------------------------------------------------------
proc sanitizeFolder(email: string): string =
  email.multiReplace((":", "_"), ("/", "_"), ("\\", "_"), ("*", "_"), ("?", "_"), ("\"", "_"), ("<", "_"), (">", "_"), ("|", "_"))

proc libRoot*(db: Db, owner: int64): string =
  if owner in rootCache: return rootCache[owner]
  let r = db.one("SELECT root,email FROM users WHERE id=?", pi owner)
  if r.len == 0: fail 404, "no such user"
  result = if r[0].len > 0: r[0] else: filesBase / sanitizeFolder(r[1])
  rootCache[owner] = result

proc forgetRoot*(owner: int64) = rootCache.del owner

proc cRename(a, b: cstring): cint {.importc: "rename", header: "<stdio.h>".}

proc renameFs*(a, b: string) =
  if cRename(a.cstring, b.cstring) != 0: raise newException(OSError, "rename " & a & " -> " & b & ": " & $strerror(errno))

proc liveRoot*(db: Db, owner: int64): string =
  ## The library folder, verified present. Never creates a folder on the wrong disk: a missing external
  ## drive means "offline" (503), not a fresh empty library on the internal disk.
  let root = libRoot(db, owner)
  let managed = db.scalarInt("SELECT root='' FROM users WHERE id=?", pi owner) == 1
  if not dirExists(root):
    if managed and dirExists(filesBase): createDir(root)
    else: fail 503, "this library's folder is not available (is the drive connected?)"
  let marker = root / Meta / "lib-id"
  if not fileExists(marker):
    # a folder without our marker is fine for a brand-new library, suspicious once files are indexed
    if db.scalarInt("SELECT COUNT(*) FROM nodes WHERE owner=? AND deleted=0", pi owner) > 0:
      fail 503, "this library's folder changed or was replaced; refusing to touch it (index kept)"
    createDir(root / Meta)
    writeFile(marker, $owner & "\n")
  for sub in ["tmp", "versions", "trash"]: createDir(root / Meta / sub)
  root

proc libOnline*(db: Db, owner: int64): bool =
  try: discard liveRoot(db, owner); true
  except TreeError: false

proc reservedCheck(path: string) =
  if path == "/" & Meta or path.startsWith("/" & Meta & "/"): fail 403, "reserved name"

proc diskPath*(root, rel: string): string =
  ## Joins a tree path onto the library root. No path component may be a symlink: the server never
  ## follows links, so nothing inside a library can redirect an operation outside it.
  reservedCheck(rel)
  var cur = root
  let parts = rel.split('/')
  var segs: seq[string]
  for p in parts:
    if p.len > 0: segs.add p
  for i, seg in segs:
    cur = cur / seg
    if i < segs.high:
      let fi = statInfo(cur)
      if fi.exists and fi.kind == "symlink": fail 403, "path crosses a symlink"
  cur

proc tmpFileIn*(root: string): string =
  createDir(root / Meta / "tmp")
  root / Meta / "tmp" / ("u-" & randomHex(8))

proc keyOf(fi: FInfo): string = $fi.size & ":" & $fi.mtimeNs & ":" & $fi.ino

proc checkCollision(db: Db, owner: int64, path: string, caseSensitive: bool) =
  if caseSensitive: return
  let r = db.one("SELECT path FROM nodes WHERE owner=? AND path_ci=? AND path!=? AND deleted=0", pi owner, ps foldCase(path), ps path)
  if r.len > 0: fail 409, "name collides with '" & r[0] & "' in a case-insensitive tree"

proc setChunks(db: Db, nodeId: int64, manifest: seq[Chunk]) =
  db.exec("DELETE FROM chunks WHERE node=?", pi nodeId)
  var off = 0'i64
  for c in manifest:
    db.exec("INSERT INTO chunks(hash,node,off,len) VALUES(?,?,?,?)", ps c.hash, pi nodeId, pi off, pi c.size)
    off += c.size

proc invalidateCache(db: Db, nodeId: int64) =
  db.exec("DELETE FROM chunks WHERE node=?", pi nodeId)
  db.exec("UPDATE nodes SET manifest='', manifest_key='', chash='' WHERE id=?", pi nodeId)

proc indexTextFile*(db: Db, owner: int64, n: Node) =
  ## full-text index for small text files (first 256 KiB), read straight from the library
  if not ftsOn or n.kind != "file" or n.size > 1_048_576 or not isTextMime(n.mime): return
  try:
    var body = readFile(diskPath(libRoot(db, owner), n.path))
    if body.len > 262144: body.setLen 262144
    db.exec("DELETE FROM fts WHERE rowid=?", pi n.id)
    db.exec("INSERT INTO fts(rowid,body) VALUES(?,?)", pi n.id, ps body)
  except CatchableError: discard

proc insertDirRow(db: Db, owner: int64, path: string, fi: FInfo, ts, dev: int64) =
  db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,mtime,birthtime,mode,rev,device,ino) VALUES(?,?,?,?,?,'dir',?,?,?,1,?,?)",
          pi owner, ps path, ps foldCase(path), ps parentOf(path), ps baseName(path), pi(if fi.exists: fi.mtimeNs else: ts), pi(if fi.exists: fi.mtimeNs else: ts),
          pi(if fi.exists: fi.mode else: 493), pi dev, pi fi.ino)

proc ensureDirs*(db: Db, owner: int64, root, dirPath: string, ts, dev: int64, cs: bool) =
  ## creates every missing ancestor on disk and in the index; fails if a file is in the way
  if dirPath == "/": return
  var cur = ""
  for seg in dirPath.split('/'):
    if seg.len == 0: continue
    cur &= "/" & seg
    let disk = diskPath(root, cur)
    let (ok, n) = db.getNode(owner, cur)
    let fi = statInfo(disk)
    if fi.exists and fi.kind != "dir": fail 409, "'" & cur & "' is not a directory"
    if not fi.exists: createDir(disk)
    if not ok:
      checkCollision(db, owner, cur, cs)
      insertDirRow(db, owner, cur, statInfo(disk), ts, dev)
      let sq = db.journal(owner, cur, "put", 1, dev)
      notify(owner, sq, cur, "put", "")
    elif n.kind != "dir": fail 409, "'" & cur & "' is not a directory"

# ---- versions (plain files under .opendrive/versions) ---------------------------------------------
proc dropVersionFile(root, store: string) =
  if store.len > 0:
    try: removeFile(root / store) except OSError: discard

proc pushVersion(db: Db, root: string, n: Node, reason: string): bool =
  ## moves the file's current bytes into the versions folder (an instant rename); false if there was nothing to keep
  if n.kind != "file": return false
  let disk = diskPath(root, n.path)
  if not fileExists(disk): return false
  let store = Meta & "/versions/" & $nowNs() & "-" & randomHex(3)
  createDir(root / Meta / "versions")
  renameFs(disk, root / store)
  db.exec("INSERT INTO versions(owner,path,rev,manifest,store,size,mtime,ts,reason) VALUES(?,?,?,?,?,?,?,?,?)",
          pi n.owner, ps n.path, pi n.rev, ps "", ps store, pi n.size, pi n.mtime, pi nowSec(), ps reason)
  for r in db.query("SELECT id,store FROM versions WHERE owner=? AND path=? ORDER BY id DESC LIMIT -1 OFFSET ?", pi n.owner, ps n.path, pi MaxVersions):
    dropVersionFile(root, r[1]); db.exec("DELETE FROM versions WHERE id=?", ps r[0])
  true

proc bumpVv(vv: string, dev: int64): string =
  var m: seq[(string, int)]
  var found = false
  for p in vv.split(','):
    let i = p.find(':')
    if i > 0:
      var k = p[0 ..< i]; var v = parseInt(p[i+1 .. ^1])
      if k == $dev: inc v; found = true
      m.add (k, v)
  if not found: m.add ($dev, 1)
  var parts: seq[string]
  for (k, v) in m: parts.add k & ":" & $v
  parts.join(",")

proc conflictPathFor(path, device: string, ts: int64): string =
  let stamp = fromUnix(ts).utc().format("yyyyMMdd'-'HHmmss")
  let safeDev = device.multiReplace(("/", "_"), ("\\", "_"), (":", "_"))
  parentOf(path).strip(chars = {'/'}, leading = false) & "/.conflicts/" & baseName(path) & " (conflict " & safeDev & " " & stamp & ")"

# ---- host-side changes: bring the index in line with what is on disk -------------------------------
proc statToRow(db: Db, owner: int64, n: Node, fi: FInfo): bool =
  ## true when the node was out of date and got updated (revision bumped, caches dropped, journal entry written)
  let same = n.kind == fi.kind and (fi.kind == "dir" or (n.size == fi.size and n.mtime == fi.mtimeNs and n.ino == fi.ino)) and n.mode == fi.mode
  if same: return false
  db.exec("UPDATE nodes SET size=?,mtime=?,mode=?,ino=?,rev=rev+1,hardlink=? WHERE id=?",
          pi(if fi.kind == "dir": 0 else: fi.size), pi fi.mtimeNs, pi fi.mode, pi fi.ino, pi(if fi.kind == "file" and fi.nlink > 1: fi.ino else: 0'i64), pi n.id)
  invalidateCache(db, n.id)
  let sq = db.journal(owner, n.path, "put", n.rev + 1, 0)
  notify(owner, sq, n.path, "put", "")
  let (_, n2) = nodeById(db, n.id)
  indexTextFile(db, owner, n2)
  true

proc reindexDirFwd(db: Db, owner: int64, rel: string): int

proc refreshPath*(db: Db, owner: int64, root, path: string): bool =
  ## picks up a host-side edit/delete of one live node before an operation relies on its state
  let (ok, n) = db.getNode(owner, path)
  if not ok:
    # a file that exists on disk but is not indexed yet (host copied it in moments ago): index it NOW, so a
    # write to this path sees it as existing and keeps it as a version instead of silently replacing it
    if statInfo(diskPath(root, path)).exists:
      discard reindexDirFwd(db, owner, parentOf(path))
      return true
    return false
  let fi = statInfo(diskPath(root, path))
  if not fi.exists:
    db.exec("DELETE FROM nodes WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))", pi owner, ps path, ps(path & "/"), ps(path & "0"))
    let sq = db.journal(owner, path, "delete", n.rev, 0)
    notify(owner, sq, path, "delete", "")
    return true
  if fi.kind != n.kind:
    db.exec("DELETE FROM nodes WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))", pi owner, ps path, ps(path & "/"), ps(path & "0"))
    return true
  statToRow(db, owner, n, fi)

proc reindexDir*(db: Db, owner: int64, rel: string, recursive: bool, quietMs = 2000): tuple[changed, pending: int] =
  ## Compares one directory on disk with the index and journals every difference. New sub-folders are
  ## always walked (so a copied-in tree appears completely). Files modified within `quietMs` are left for
  ## the next pass so half-copied files are not indexed. Refuses to touch anything if the library is offline.
  var root: string
  try: root = liveRoot(db, owner)
  except TreeError: return
  let disk = diskPath(root, rel)
  if not dirExists(disk): return
  if rel != "/":
    let (ok, dn) = db.getNode(owner, rel)
    if not ok:
      checkCollision(db, owner, rel, true)
      insertDirRow(db, owner, rel, statInfo(disk), nowSec(), 0)
      let sq = db.journal(owner, rel, "put", 1, 0); notify(owner, sq, rel, "put", ""); inc result.changed
    elif dn.kind != "dir": return
  var known = initTable[string, Node]()
  for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND parent=? AND deleted=0 AND path!='/'", pi owner, ps rel):
    let n = toNode(r); known[n.name] = n
  var seen: seq[string]
  var subdirs: seq[string]
  let cutoff = nowNs() - int64(quietMs) * 1_000_000
  for kind, p in walkDir(disk):
    let name = p.extractFilename()
    if rel == "/" and name == Meta: continue
    if isJunkName(name): continue
    if name.contains('\0') or name.len == 0: continue
    seen.add name
    let fi = statInfo(p)
    if not fi.exists: continue
    let path = (if rel == "/": "" else: rel) & "/" & name
    if name in known:
      let n = known[name]
      if n.kind != fi.kind:
        db.exec("DELETE FROM nodes WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))", pi owner, ps path, ps(path & "/"), ps(path & "0"))
        known.del name
      else:
        if fi.kind == "file" and quietMs > 0 and fi.mtimeNs > cutoff and (n.size != fi.size or n.mtime != fi.mtimeNs): inc result.pending; continue
        if fi.kind == "symlink" and expandSymlink(p) != n.link:
          db.exec("UPDATE nodes SET link=? WHERE id=?", ps expandSymlink(p), pi n.id)
        if statToRow(db, owner, n, fi): inc result.changed
        if fi.kind == "dir" and recursive: subdirs.add path
        continue
    # new entry
    if fi.kind == "file" and quietMs > 0 and fi.mtimeNs > cutoff: inc result.pending; continue
    db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,link,mime,rev,vv,device,ino,hardlink) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,1,'',0,?,?)",
            pi owner, ps path, ps foldCase(path), ps rel, ps name, ps fi.kind, pi(if fi.kind == "file": fi.size else: 0'i64), pi fi.mtimeNs, pi fi.mtimeNs,
            pi fi.mode, ps(if fi.kind == "symlink": expandSymlink(p) else: ""), ps(if fi.kind == "file": guessMime(name) else: ""), pi fi.ino,
            pi(if fi.kind == "file" and fi.nlink > 1: fi.ino else: 0'i64))
    inc result.changed
    let sq = db.journal(owner, path, "put", 1, 0); notify(owner, sq, path, "put", "")
    if fi.kind == "file": (let (_, nn) = nodeById(db, db.lastId()); indexTextFile(db, owner, nn))
    if fi.kind == "dir": subdirs.add path
  # live rows whose file/folder vanished from disk
  var gone = false
  for name, n in known:
    if name notin seen:
      db.exec("DELETE FROM nodes WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))", pi owner, ps n.path, ps(n.path & "/"), ps(n.path & "0"))
      let sq = db.journal(owner, n.path, "delete", n.rev, 0); notify(owner, sq, n.path, "delete", "")
      inc result.changed; gone = true
  for sd in subdirs:
    let r = reindexDir(db, owner, sd, true, quietMs)
    result.changed += r.changed; result.pending += r.pending

proc reindexDirFwd(db: Db, owner: int64, rel: string): int = reindexDir(db, owner, rel, false, 0).changed

# ---- chunks derived from the real files --------------------------------------------------------------
proc ensureFresh*(db: Db, owner: int64, path: string): (bool, Node) =
  let root = liveRoot(db, owner)
  discard refreshPath(db, owner, root, path)
  db.getNode(owner, path)

proc manifestOf*(db: Db, owner: int64, n: Node): seq[Chunk] =
  ## chunk list of a file, computed on demand with the server's chunker parameters and cached against
  ## (size, mtime, inode); a host-side edit invalidates it automatically
  if n.kind != "file": return
  let root = liveRoot(db, owner)
  let disk = diskPath(root, n.path)
  let fi = statInfo(disk)
  if not fi.exists or fi.kind != "file": return
  if n.manifest.len > 0 and n.manifestKey == keyOf(fi): return parseManifest(n.manifest)
  var fresh = n
  if n.size != fi.size or n.mtime != fi.mtimeNs:
    discard statToRow(db, owner, n, fi)
    fresh = db.getNode(owner, n.path)[1]
  var cs: seq[Chunk]
  for c in chunkFileSeq(chunkParams, disk): cs.add (hash: c.hash, size: int(c.len))
  db.transaction:
    setChunks(db, fresh.id, cs)
    db.exec("UPDATE nodes SET manifest=?, manifest_key=? WHERE id=?", ps manifestStr(cs), ps keyOf(fi), pi fresh.id)
  cs

proc contentHashOf*(db: Db, owner: int64, n: Node): string =
  if n.chash.len > 0: return n.chash
  let disk = diskPath(liveRoot(db, owner), n.path)
  let fi = statInfo(disk)
  if not fi.exists or fi.kind != "file": return ""
  result = fileSha256(disk)
  if fi.size == n.size and fi.mtimeNs == n.mtime: db.exec("UPDATE nodes SET chash=? WHERE id=?", ps result, pi n.id)

proc findChunk*(db: Db, owner: int64, hash: string): tuple[found: bool, disk: string, off, len: int64] =
  ## where a chunk of this user's data currently lives (verified against the file's stat, never trusted blindly)
  let root = try: liveRoot(db, owner) except TreeError: return
  for r in db.query("SELECT c.off,c.len,n.path,n.manifest_key,n.id FROM chunks c JOIN nodes n ON n.id=c.node WHERE c.hash=? AND n.owner=? AND n.deleted=0 LIMIT 6", ps hash, pi owner):
    try:
      let disk = diskPath(root, r[2])
      let fi = statInfo(disk)
      if fi.exists and fi.kind == "file" and keyOf(fi) == r[3]: return (true, disk, parseBiggestInt(r[0]), parseBiggestInt(r[1]))
      invalidateCache(db, parseBiggestInt(r[4]))
    except TreeError: discard

proc hasChunk*(db: Db, owner: int64, hash: string): bool =
  hasStaged(storageRoot, owner, hash) or findChunk(db, owner, hash).found

proc chunkBytes*(db: Db, owner: int64, hash: string): (bool, string) =
  if hasStaged(storageRoot, owner, hash): return (true, readFile(pathOf(storageRoot, owner, hash)))
  let c = findChunk(db, owner, hash)
  if c.found: return (true, readRange(c.disk, c.off, c.len))
  (false, "")

# ---- writing ----------------------------------------------------------------------------------------------
proc placeFile(tmp, disk: string, mtime, mode: int64) =
  createDir(parentDir(disk))
  renameFs(tmp, disk)
  if mode != 0: setMode(disk, (mode and 0o7777) or 0o600)
  if mtime != 0: setMtimeNs(disk, mtime)

proc stampRow(db: Db, id: int64, disk: string, chash: string, manifest: seq[Chunk]) =
  let fi = statInfo(disk)
  db.exec("UPDATE nodes SET size=?,mtime=?,mode=?,ino=?,chash=?,manifest=?,manifest_key=? WHERE id=?",
          pi fi.size, pi fi.mtimeNs, pi fi.mode, pi fi.ino, ps chash, ps(manifestStr(manifest)), ps(if manifest.len > 0 or fi.size == 0: keyOf(fi) else: ""), pi id)
  if manifest.len > 0: setChunks(db, id, manifest) else: db.exec("DELETE FROM chunks WHERE node=?", pi id)

proc insertFileRow(db: Db, owner: int64, path: string, req: CommitReq, disk: string, vv: string): int64 =
  let fi = statInfo(disk)
  db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,xattrs,link,hardlink,mime,rev,vv,device,ino) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?,?)",
          pi owner, ps path, ps foldCase(path), ps parentOf(path), ps baseName(path), ps req.kind, pi fi.size, pi fi.mtimeNs,
          pi(if req.birthtime != 0: req.birthtime else: fi.mtimeNs), pi fi.mode, ps(if req.xattrs.len > 0: req.xattrs else: "{}"), ps req.link, pi req.hardlink,
          ps(if req.mime.len > 0: req.mime else: guessMime(baseName(path))), ps vv, pi req.deviceId, pi fi.ino)
  result = db.lastId()
  if req.kind == "file": stampRow(db, result, disk, req.chash, req.manifest)

proc commit*(db: Db, owner: int64, req: CommitReq, caseSensitive: bool): CommitResult =
  ## Create or update a file/symlink/dir. For files the content is already in `req.tmpFile` (a temp file
  ## in the library); it is moved into place with one atomic rename. The server is the single arbiter of
  ## ordering; `baseRev` detects concurrent edits (including host-side ones, picked up by refreshPath).
  let path = req.path
  if path == "/": fail 400, "cannot write root"
  reservedCheck(path)
  let root = liveRoot(db, owner)
  let now = nowSec()
  let disk = diskPath(root, path)
  discard refreshPath(db, owner, root, path)
  var cr: CommitResult
  proc finishTmp() = (if req.tmpFile.len > 0: (try: removeFile(req.tmpFile) except OSError: discard))
  try:
    db.transaction:
      ensureDirs(db, owner, root, parentOf(path), req.mtime, req.deviceId, caseSensitive)
      let (exists, ex) = db.getNode(owner, path)
      if req.kind == "dir":
        if exists and ex.kind != "dir": fail 409, "a file already exists at this path"
        if exists: cr = CommitResult(outcome: "unchanged", node: ex)
        else:
          checkCollision(db, owner, path, caseSensitive)
          createDir(disk)
          if req.mode != 0: setMode(disk, (req.mode and 0o7777) or 0o700)
          insertDirRow(db, owner, path, statInfo(disk), req.mtime, req.deviceId)
          let sq = db.journal(owner, path, "put", 1, req.deviceId)
          cr = CommitResult(outcome: "created", node: db.getNode(owner, path)[1]); notify(owner, sq, path, "put", "")
      elif req.kind == "symlink":
        if exists and ex.kind == "dir": fail 409, "a directory already exists at this path"
        if exists and ex.kind == "symlink" and ex.link == req.link: cr = CommitResult(outcome: "unchanged", node: ex)
        else:
          if not exists: checkCollision(db, owner, path, caseSensitive)
          if exists:
            if ex.kind == "file": discard pushVersion(db, root, ex, "edit")
            else: (try: removeFile(disk) except OSError: discard)
            db.exec("DELETE FROM nodes WHERE id=?", pi ex.id)
          if req.link.len == 0 or req.link.len > 4096: fail 400, "bad link target"
          createDir(parentDir(disk)); createSymlink(req.link, disk)
          discard insertFileRow(db, owner, path, req, disk, bumpVv("", req.deviceId))
          let sq = db.journal(owner, path, "put", (if exists: ex.rev + 1 else: 1), req.deviceId)
          cr = CommitResult(outcome: (if exists: "updated" else: "created"), node: db.getNode(owner, path)[1]); notify(owner, sq, path, "put", "")
      elif not exists:
        checkCollision(db, owner, path, caseSensitive)
        placeFile(req.tmpFile, disk, req.mtime, req.mode)
        discard insertFileRow(db, owner, path, req, disk, bumpVv("", req.deviceId))
        let sq = db.journal(owner, path, "put", 1, req.deviceId)
        cr = CommitResult(outcome: "created", node: db.getNode(owner, path)[1]); notify(owner, sq, path, "put", "")
      else:
        if ex.kind == "dir": fail 409, "a directory already exists at this path"
        var same = false
        if req.chash.len > 0 and ex.kind == "file":
          same = ex.chash == req.chash or (ex.size == statInfo(req.tmpFile).size and contentHashOf(db, owner, ex) == req.chash)
        let fresh = req.baseRev < 0 or req.baseRev == ex.rev
        if same:
          finishTmp()
          let fi = statInfo(disk)
          if (req.mtime != 0 and fi.mtimeNs != req.mtime) or (req.mode != 0 and fi.mode != (req.mode and 0o7777)):
            if req.mode != 0: setMode(disk, (req.mode and 0o7777) or 0o600)
            if req.mtime != 0: setMtimeNs(disk, req.mtime)
            let fi2 = statInfo(disk)
            db.exec("UPDATE nodes SET mtime=?, mode=?, ino=?, rev=rev+1, device=?, manifest_key=? WHERE id=?",
                    pi fi2.mtimeNs, pi fi2.mode, pi fi2.ino, pi req.deviceId, ps(if ex.manifest.len > 0: keyOf(fi2) else: ""), pi ex.id)
            let n2 = db.getNode(owner, path)[1]
            let sq = db.journal(owner, path, "put", n2.rev, req.deviceId)
            cr = CommitResult(outcome: "updated", node: n2); notify(owner, sq, path, "put", "")
          else: cr = CommitResult(outcome: "unchanged", node: db.getNode(owner, path)[1])
        elif fresh:
          discard pushVersion(db, root, ex, "edit")
          placeFile(req.tmpFile, disk, req.mtime, req.mode)
          stampRow(db, ex.id, disk, req.chash, req.manifest)
          db.exec("UPDATE nodes SET kind=?,xattrs=?,link='',hardlink=?,mime=?,rev=rev+1,vv=?,device=? WHERE id=?",
                  ps req.kind, ps(if req.xattrs.len > 0: req.xattrs else: ex.xattrs), pi req.hardlink,
                  ps(if req.mime.len > 0: req.mime else: guessMime(baseName(path))), ps bumpVv(ex.vv, req.deviceId), pi req.deviceId, pi ex.id)
          let n2 = db.getNode(owner, path)[1]
          let sq = db.journal(owner, path, "put", n2.rev, req.deviceId)
          cr = CommitResult(outcome: "updated", node: n2); notify(owner, sq, path, "put", "")
        else:
          # concurrent edit: deterministic LWW on (mtime, device id); the loser is kept as exactly one conflict copy
          let incomingWins = (req.mtime, req.deviceId) > (ex.mtime, ex.device)
          let loserDev = if incomingWins: "device-" & $ex.device else: (if req.deviceName.len > 0: req.deviceName else: "device-" & $req.deviceId)
          let cpath = conflictPathFor(path, loserDev, now)
          for old in db.query("SELECT id,path FROM nodes WHERE owner=? AND conflict_of=?", pi owner, pi ex.id):
            (try: removeFile(diskPath(root, old[1])) except CatchableError: discard)
            db.exec("DELETE FROM nodes WHERE id=?", ps old[0])
          ensureDirs(db, owner, root, parentOf(cpath), req.mtime, req.deviceId, true)
          let cdisk = diskPath(root, cpath)
          if incomingWins:
            renameFs(disk, cdisk)                                    # the old content becomes the conflict copy
            placeFile(req.tmpFile, disk, req.mtime, req.mode)
            stampRow(db, ex.id, disk, req.chash, req.manifest)
            db.exec("UPDATE nodes SET kind='file',xattrs=?,hardlink=?,mime=?,rev=rev+1,vv=?,device=? WHERE id=?",
                    ps(if req.xattrs.len > 0: req.xattrs else: ex.xattrs), pi req.hardlink, ps(if req.mime.len > 0: req.mime else: guessMime(baseName(path))),
                    ps bumpVv(ex.vv, req.deviceId), pi req.deviceId, pi ex.id)
          else:
            placeFile(req.tmpFile, cdisk, req.mtime, req.mode)       # the incoming content becomes the conflict copy
          let cfi = statInfo(cdisk)
          db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,mime,rev,device,conflict_of,ino) VALUES(?,?,?,?,?,'file',?,?,?,?,?,1,?,?,?)",
                  pi owner, ps cpath, ps foldCase(cpath), ps parentOf(cpath), ps baseName(cpath), pi cfi.size, pi cfi.mtimeNs, pi cfi.mtimeNs, pi cfi.mode,
                  ps(guessMime(baseName(path))), pi req.deviceId, pi ex.id, pi cfi.ino)
          let sq1 = db.journal(owner, cpath, "put", 1, req.deviceId)
          let n2 = db.getNode(owner, path)[1]
          let sq2 = db.journal(owner, path, "put", n2.rev, req.deviceId)
          cr = CommitResult(outcome: (if incomingWins: "conflict-won" else: "conflict-lost"), node: n2, conflictPath: cpath)
          notify(owner, sq1, cpath, "put", ""); notify(owner, sq2, path, "put", "")
  except CatchableError:
    finishTmp()
    raise
  if cr.node.kind == "file" and cr.outcome in ["created", "updated", "conflict-won"]: indexTextFile(db, owner, cr.node)
  cr

proc listDir*(db: Db, owner: int64, path: string): seq[Node] =
  for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND parent=? AND deleted=0 AND path!='/' ORDER BY kind='dir' DESC, path_ci", pi owner, ps path):
    result.add toNode(r)

proc descendantsRange(path: string): (string, string) =
  # '/' + 1 == '0' : every descendant sorts in [path/, path0)
  (path & "/", path & "0")

# ---- trash (plain files under .opendrive/trash) ---------------------------------------------------------
proc softDeleteTx(db: Db, owner: int64, root, path: string, dev: int64) =
  let (ok, n) = db.getNode(owner, path)
  if not ok: fail 404, "not found"
  let (lo, hi) = descendantsRange(path)
  let disk = diskPath(root, path)
  if not statInfo(disk).exists:           # already gone on the host: just forget it
    db.exec("DELETE FROM nodes WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))", pi owner, ps path, ps lo, ps hi)
  else:
    let stamp = nowNs()
    let store = Meta & "/trash/" & $stamp & "-" & randomHex(3)
    createDir(root / Meta / "trash")
    renameFs(disk, root / store)
    db.exec("UPDATE nodes SET deleted=1, deleted_at=? WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))", pi stamp, pi owner, ps path, ps lo, ps hi)
    db.exec("UPDATE nodes SET trash=? WHERE owner=? AND path=? AND deleted_at=?", ps store, pi owner, ps path, pi stamp)
  let sq = db.journal(owner, path, "delete", n.rev, dev)
  notify(owner, sq, path, "delete", "")

proc softDelete*(db: Db, owner: int64, path: string, dev: int64) =
  if path == "/": fail 400, "cannot delete root"
  reservedCheck(path)
  let root = liveRoot(db, owner)
  discard refreshPath(db, owner, root, path)
  db.transaction: softDeleteTx(db, owner, root, path, dev)

proc trashRoot(db: Db, owner: int64, path: string, id: int64): (bool, Node) =
  if id > 0:
    let (ok, n) = nodeById(db, id)
    return (ok and n.owner == owner and n.deleted and n.trash.len > 0, n)
  let r = db.one("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND path=? AND deleted=1 AND trash!='' ORDER BY deleted_at DESC LIMIT 1", pi owner, ps path)
  if r.len == 0: (false, Node()) else: (true, toNode(r))

proc restore*(db: Db, owner: int64, path: string, dev: int64, cs: bool, id = 0'i64) =
  let root = liveRoot(db, owner)
  db.transaction:
    let (ok, n) = trashRoot(db, owner, path, id)
    if not ok: fail 404, "not in trash"
    let p = n.path
    if db.getNode(owner, p)[0]: fail 409, "something already exists at the original location"
    checkCollision(db, owner, p, cs)
    ensureDirs(db, owner, root, parentOf(p), nowSec(), dev, cs)
    let store = root / n.trash
    if not statInfo(store).exists: fail 410, "the trashed data is no longer on disk"
    let disk = diskPath(root, p)
    if statInfo(disk).exists: fail 409, "something already exists at the original location on disk"
    renameFs(store, disk)
    let (lo, hi) = descendantsRange(p)
    db.exec("UPDATE nodes SET deleted=0, deleted_at=0, trash='', rev=rev+1 WHERE owner=? AND deleted=1 AND deleted_at=? AND (path=? OR (path>=? AND path<?))",
            pi owner, pi n.deletedAt, ps p, ps lo, ps hi)
    let sq = db.journal(owner, p, "restore", n.rev + 1, dev)
    notify(owner, sq, p, "restore", "")

proc trashList*(db: Db, owner: int64): seq[Node] =
  for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND deleted=1 AND trash!='' ORDER BY deleted_at DESC", pi owner):
    result.add toNode(r)

proc purge*(db: Db, owner: int64, path: string, id = 0'i64) =
  let root = liveRoot(db, owner)
  db.transaction:
    let (ok, n) = trashRoot(db, owner, path, id)
    if not ok: fail 404, "not in trash"
    let store = root / n.trash
    (try: (if dirExists(store): removeDir(store) else: removeFile(store)) except OSError: discard)
    let (lo, hi) = descendantsRange(n.path)
    for v in db.query("SELECT id,store FROM versions WHERE owner=? AND (path=? OR (path>=? AND path<?))", pi owner, ps n.path, ps lo, ps hi):
      dropVersionFile(root, v[1])
    db.exec("DELETE FROM versions WHERE owner=? AND (path=? OR (path>=? AND path<?))", pi owner, ps n.path, ps lo, ps hi)
    db.exec("DELETE FROM nodes WHERE owner=? AND deleted=1 AND deleted_at=? AND (path=? OR (path>=? AND path<?))", pi owner, pi n.deletedAt, ps n.path, ps lo, ps hi)

# ---- move / copy ---------------------------------------------------------------------------------------------
proc rewritePath(db: Db, id: int64, owner: int64, newPath: string) =
  db.exec("UPDATE nodes SET path=?, path_ci=?, parent=?, name=? WHERE id=?",
          ps newPath, ps foldCase(newPath), ps parentOf(newPath), ps baseName(newPath), pi id)

proc move*(db: Db, owner: int64, src, dst: string, dev: int64, cs: bool, overwrite = false) =
  ## rename/move is one filesystem rename; chunk caches stay valid (same inode)
  if src == "/" or dst == "/": fail 400, "cannot move root"
  if dst == src: return
  if dst.startsWith(src & "/"): fail 400, "cannot move a folder into itself"
  reservedCheck(src); reservedCheck(dst)
  let root = liveRoot(db, owner)
  discard refreshPath(db, owner, root, src)
  discard refreshPath(db, owner, root, dst)
  db.transaction:
    let (ok, n) = db.getNode(owner, src)
    if not ok: fail 404, "source not found"
    let (dok, d) = db.getNode(owner, dst)
    if dok:
      if not overwrite: fail 412, "destination exists"
      if d.kind == "dir" and n.kind != "dir": fail 409, "destination is a directory"
      softDeleteTx(db, owner, root, dst, dev)
    if foldCase(src) != foldCase(dst): checkCollision(db, owner, dst, cs)
    ensureDirs(db, owner, root, parentOf(dst), nowSec(), dev, cs)
    let dd = diskPath(root, dst)
    if statInfo(dd).exists and foldCase(src) != foldCase(dst): fail 409, "something unindexed already exists at the destination"
    renameFs(diskPath(root, src), dd)
    let (lo, hi) = descendantsRange(src)
    var kids: seq[(int64, string)]
    for r in db.query("SELECT id,path FROM nodes WHERE owner=? AND path>=? AND path<? AND deleted=0", pi owner, ps lo, ps hi):
      kids.add (parseBiggestInt(r[0]), r[1])
    rewritePath(db, n.id, owner, dst)
    for (id, p) in kids: rewritePath(db, id, owner, dst & p[src.len .. ^1])
    db.exec("UPDATE nodes SET rev=rev+1, device=? WHERE id=?", pi dev, pi n.id)
    let sq = db.journal(owner, src, "move", n.rev + 1, dev, dst)
    notify(owner, sq, src, "move", dst)

proc copyDisk(src, dst: string) =
  let fi = statInfo(src)
  case fi.kind
  of "dir":
    createDir(dst)
    for k, p in walkDir(src): copyDisk(p, dst / p.extractFilename())
  of "symlink": createSymlink(expandSymlink(src), dst)
  else:
    copyFile(src, dst); setMode(dst, fi.mode); setMtimeNs(dst, fi.mtimeNs)

proc copyTree*(db: Db, owner: int64, src, dst: string, dev: int64, cs: bool, overwrite = false) =
  if dst == src or dst.startsWith(src & "/"): fail 400, "cannot copy into itself"
  reservedCheck(src); reservedCheck(dst)
  let root = liveRoot(db, owner)
  discard refreshPath(db, owner, root, src)
  db.transaction:
    let (ok, n) = db.getNode(owner, src)
    if not ok: fail 404, "source not found"
    if db.getNode(owner, dst)[0]:
      if not overwrite: fail 412, "destination exists"
      softDeleteTx(db, owner, root, dst, dev)
    checkCollision(db, owner, dst, cs)
    ensureDirs(db, owner, root, parentOf(dst), nowSec(), dev, cs)
    copyDisk(diskPath(root, src), diskPath(root, dst))
    discard reindexDir(db, owner, parentOf(dst), false, 0)

proc versionsOf*(db: Db, owner: int64, path: string): seq[tuple[id: int64, rev: int64, size: int64, mtime: int64, ts: int64, reason, store: string]] =
  for r in db.query("SELECT id,rev,size,mtime,ts,reason,store FROM versions WHERE owner=? AND path=? ORDER BY id DESC", pi owner, ps path):
    result.add (parseBiggestInt(r[0]), parseBiggestInt(r[1]), parseBiggestInt(r[2]), parseBiggestInt(r[3]), parseBiggestInt(r[4]), r[5], r[6])

proc versionDisk*(db: Db, owner: int64, store: string): string =
  liveRoot(db, owner) / store

# ---- library folder management ----------------------------------------------------------------------------------
proc validateLibraryRoot*(db: Db, userId: int64, path: string): string =
  ## returns an error message, or "" when `path` may become this user's library folder
  if not path.isAbsolute: return "the folder must be an absolute path on the host"
  if not dirExists(path): return "that folder does not exist on the host (create it first, or check the drive is connected)"
  let p = path.normalizedPath().strip(chars = {'/'}, leading = false)
  let inside = proc(a, b: string): bool = a == b or a.startsWith(b & "/")
  if inside(p, storageRoot / "staging") or inside(storageRoot / "staging", p) or p == storageRoot or inside(p, storageRoot / "certs") or inside(storageRoot, p):
    return "that folder overlaps Open Drive's own data folder"
  for r in db.query("SELECT id FROM users WHERE id!=?", pi userId):
    let other = libRoot(db, parseBiggestInt(r[0])).strip(chars = {'/'}, leading = false)
    if inside(p, other) or inside(other, p): return "that folder overlaps another user's library"
  ""

proc setLibraryRoot*(db: Db, userId: int64, path: string) =
  ## adopt an existing folder in place: no copy, the files simply become this user's tree
  let err = validateLibraryRoot(db, userId, path)
  if err.len > 0: fail 400, err
  db.transaction:
    db.exec("DELETE FROM nodes WHERE owner=?", pi userId)       # rows only; the files are never touched
    db.exec("DELETE FROM versions WHERE owner=?", pi userId)
    db.exec("UPDATE users SET root=? WHERE id=?", ps path.normalizedPath(), pi userId)
  forgetRoot(userId)

proc changesSince*(db: Db, owner: int64, since: int64, limit = 1000): seq[tuple[seq: int64, path, op, aux: string, rev, device: int64]] =
  for r in db.query("SELECT seq,path,op,aux,rev,device FROM changes WHERE owner=? AND seq>? ORDER BY seq LIMIT ?", pi owner, pi since, pi limit):
    result.add (parseBiggestInt(r[0]), r[1], r[2], r[3], parseBiggestInt(r[4]), parseBiggestInt(r[5]))

proc latestSeq*(db: Db, owner: int64): int64 =
  db.scalarInt("SELECT COALESCE(MAX(seq),0) FROM changes WHERE owner=?", pi owner)

# ---- sharing --------------------------------------------------------------------------------
proc shareCovers*(db: Db, owner, grantee: int64, path: string, needWrite: bool): bool =
  for r in db.query("SELECT path,perm FROM shares WHERE owner=? AND grantee=?", pi owner, pi grantee):
    let sp = r[0]
    if sp == "/" or path == sp or path.startsWith(sp & "/"):
      if not needWrite or r[1] == "write": return true
  false

# ---- search ----------------------------------------------------------------------------------
proc ftsIndex*(db: Db, nodeId: int64, text: string) =
  try:
    db.exec("DELETE FROM fts WHERE rowid=?", pi nodeId)
    db.exec("INSERT INTO fts(rowid,body) VALUES(?,?)", pi nodeId, ps text)
  except DbError: discard

proc likeEsc(s: string): string = s.multiReplace(("\\", "\\\\"), ("%", "\\%"), ("_", "\\_"))

proc search*(db: Db, owner: int64, q: string, limit = 100, hasFts = true): seq[Node] =
  let query = q.strip()
  if query.len == 0: return
  var seen: Table[int64, bool]
  for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND deleted=0 AND conflict_of=0 AND path_ci LIKE ? ESCAPE '\\' ORDER BY mtime DESC LIMIT ?",
                    pi owner, ps("%" & likeEsc(foldCase(query)) & "%"), pi limit):
    let n = toNode(r); seen[n.id] = true; result.add n
  if hasFts:
    var terms: seq[string]
    for w in query.split({' ', '\t'}):
      let c = w.multiReplace(("\"", ""), ("*", ""))
      if c.len > 0: terms.add "\"" & c & "\""
    if terms.len > 0:
      try:
        for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND deleted=0 AND id IN (SELECT rowid FROM fts WHERE fts MATCH ? LIMIT ?)",
                          pi owner, ps terms.join(" "), pi limit):
          let n = toNode(r)
          if n.id notin seen: result.add n
      except DbError: discard
