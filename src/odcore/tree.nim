## The per-user file tree: nodes, versions, trash, moves, change journal, conflict handling.
## Everything here is metadata; content lives in the block store as chunk manifests.
import std/[strutils, tables, times, os]
import sqlite, util

type
  TreeError* = object of CatchableError
    code*: int            # HTTP-ish status
  Chunk* = tuple[hash: string, size: int]
  Node* = object
    id*, owner*: int64
    path*, name*, kind*, link*, manifest*, mime*, xattrs*, vv*: string
    size*, mtime*, birthtime*, mode*, rev*, hardlink*, device*, deletedAt*, conflictOf*: int64
    deleted*: bool
  CommitReq* = object
    path*, kind*, link*, xattrs*, mime*, deviceName*: string
    manifest*: seq[Chunk]
    mtime*, birthtime*, mode*, hardlink*: int64
    baseRev*: int64         # -1 = unconditional overwrite (web upload)
    deviceId*: int64
  CommitResult* = object
    outcome*: string        # created | updated | unchanged | conflict-won | conflict-lost
    node*: Node
    conflictPath*: string

const NodeCols = "id,owner,path,name,kind,link,manifest,mime,xattrs,vv,size,mtime,birthtime,mode,rev,hardlink,device,deleted_at,conflict_of,deleted"
const MaxVersions = 50

var onChange*: proc(owner: int64, seq: int64, path, op, aux: string) = nil

proc fail*(code: int, msg: string) {.noreturn.} =
  var e = newException(TreeError, msg)
  e.code = code
  raise e

proc toNode(r: Row): Node =
  Node(id: parseBiggestInt(r[0]), owner: parseBiggestInt(r[1]), path: r[2], name: r[3], kind: r[4],
       link: r[5], manifest: r[6], mime: r[7], xattrs: r[8], vv: r[9], size: parseBiggestInt(r[10]),
       mtime: parseBiggestInt(r[11]), birthtime: parseBiggestInt(r[12]), mode: parseBiggestInt(r[13]),
       rev: parseBiggestInt(r[14]), hardlink: parseBiggestInt(r[15]), device: parseBiggestInt(r[16]),
       deletedAt: parseBiggestInt(r[17]), conflictOf: parseBiggestInt(r[18]), deleted: r[19] == "1")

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
  let r = db.one("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND path=?" &
                 (if includeDeleted: "" else: " AND deleted=0"), pi owner, ps path)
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

proc checkCollision(db: Db, owner: int64, path: string, caseSensitive: bool) =
  if caseSensitive: return
  let r = db.one("SELECT path FROM nodes WHERE owner=? AND path_ci=? AND path!=? AND deleted=0", pi owner, ps foldCase(path), ps path)
  if r.len > 0: fail 409, "name collides with '" & r[0] & "' in a case-insensitive tree"

proc insertDir(db: Db, owner: int64, path: string, ts, dev: int64) =
  db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,mtime,birthtime,mode,rev,device) VALUES(?,?,?,?,?,'dir',?,?,493,1,?)",
          pi owner, ps path, ps foldCase(path), ps parentOf(path), ps baseName(path), pi ts, pi ts, pi dev)

proc ensureDirs*(db: Db, owner: int64, dirPath: string, ts, dev: int64, cs: bool) =
  ## creates every missing ancestor (and revives deleted ones); fails if a file is in the way
  if dirPath == "/": return
  var cur = ""
  for seg in dirPath.split('/'):
    if seg.len == 0: continue
    cur &= "/" & seg
    let (ok, n) = db.getNode(owner, cur, includeDeleted = true)
    if ok:
      if n.kind != "dir" and not n.deleted: fail 409, "'" & cur & "' is not a directory"
      if n.deleted:
        db.exec("UPDATE nodes SET deleted=0, deleted_at=0, kind='dir', manifest='', size=0, rev=rev+1 WHERE id=?", pi n.id)
    else:
      checkCollision(db, owner, cur, cs)
      insertDir(db, owner, cur, ts, dev)
      let sq = db.journal(owner, cur, "put", 1, dev)
      notify(owner, sq, cur, "put", "")

proc pushVersion(db: Db, n: Node, reason: string) =
  if n.kind != "file" or n.manifest.len == 0: return
  db.exec("INSERT INTO versions(owner,path,rev,manifest,size,mtime,ts,reason) VALUES(?,?,?,?,?,?,?,?)",
          pi n.owner, ps n.path, pi n.rev, ps n.manifest, pi n.size, pi n.mtime, pi nowSec(), ps reason)
  db.exec("DELETE FROM versions WHERE owner=? AND path=? AND id NOT IN (SELECT id FROM versions WHERE owner=? AND path=? ORDER BY id DESC LIMIT ?)",
          pi n.owner, ps n.path, pi n.owner, ps n.path, pi MaxVersions)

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
  parentOf(path).strip(chars = {'/'}, leading = false) & (if parentOf(path) == "/": "" else: "") &
    "/.conflicts/" & baseName(path) & " (conflict " & safeDev & " " & stamp & ")"

proc commit*(db: Db, owner: int64, req: CommitReq, caseSensitive: bool): CommitResult =
  ## Create or update a file/symlink/dir node. Serialised by the SQLite write lock, so the
  ## server is the single arbiter of ordering; `baseRev` detects concurrent edits.
  let path = req.path
  if path == "/": fail 400, "cannot write root"
  let now = nowSec()
  var cr: CommitResult
  db.transaction:
    ensureDirs(db, owner, parentOf(path), req.mtime, req.deviceId, caseSensitive)
    let (exists, ex) = db.getNode(owner, path, includeDeleted = true)
    let sz = totalSize(req.manifest)
    let mime = if req.mime.len > 0: req.mime else: guessMime(baseName(path))
    let manifest = manifestStr(req.manifest)
    if req.kind == "dir":
      if exists and not ex.deleted:
        if ex.kind != "dir": fail 409, "a file already exists at this path"
        cr = CommitResult(outcome: "unchanged", node: ex)
      else:
        if exists: db.exec("DELETE FROM nodes WHERE id=?", pi ex.id)
        checkCollision(db, owner, path, caseSensitive)
        insertDir(db, owner, path, req.mtime, req.deviceId)
        let sq = db.journal(owner, path, "put", 1, req.deviceId)
        cr = CommitResult(outcome: "created", node: db.getNode(owner, path)[1])
        notify(owner, sq, path, "put", "")
    elif not exists or ex.deleted:
      checkCollision(db, owner, path, caseSensitive)
      if exists:
        pushVersion(db, ex, "deleted")
        db.exec("DELETE FROM nodes WHERE id=?", pi ex.id)
      db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,xattrs,link,hardlink,manifest,mime,rev,vv,device) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?)",
              pi owner, ps path, ps foldCase(path), ps parentOf(path), ps baseName(path), ps req.kind, pi sz,
              pi req.mtime, pi(if req.birthtime != 0: req.birthtime else: req.mtime), pi req.mode, ps(if req.xattrs.len > 0: req.xattrs else: "{}"),
              ps req.link, pi req.hardlink, ps manifest, ps mime, ps bumpVv("", req.deviceId), pi req.deviceId)
      let sq = db.journal(owner, path, "put", 1, req.deviceId)
      cr = CommitResult(outcome: "created", node: db.getNode(owner, path)[1])
      notify(owner, sq, path, "put", "")
    else:
      if ex.kind == "dir": fail 409, "a directory already exists at this path"
      let sameContent = ex.manifest == manifest and ex.link == req.link and ex.kind == req.kind
      let fresh = req.baseRev < 0 or req.baseRev == ex.rev
      if sameContent and (fresh or true):
        # idempotent retry or metadata-only touch
        if ex.mtime != req.mtime or ex.mode != req.mode:
          db.exec("UPDATE nodes SET mtime=?, mode=?, rev=rev+1, device=? WHERE id=?", pi req.mtime, pi req.mode, pi req.deviceId, pi ex.id)
          let n2 = db.getNode(owner, path)[1]
          let sq = db.journal(owner, path, "put", n2.rev, req.deviceId)
          cr = CommitResult(outcome: "updated", node: n2)
          notify(owner, sq, path, "put", "")
        else:
          cr = CommitResult(outcome: "unchanged", node: ex)
      elif fresh:
        pushVersion(db, ex, "edit")
        db.exec("UPDATE nodes SET kind=?,size=?,mtime=?,mode=?,xattrs=?,link=?,hardlink=?,manifest=?,mime=?,rev=rev+1,vv=?,device=? WHERE id=?",
                ps req.kind, pi sz, pi req.mtime, pi req.mode, ps(if req.xattrs.len > 0: req.xattrs else: ex.xattrs), ps req.link,
                pi req.hardlink, ps manifest, ps mime, ps bumpVv(ex.vv, req.deviceId), pi req.deviceId, pi ex.id)
        let n2 = db.getNode(owner, path)[1]
        let sq = db.journal(owner, path, "put", n2.rev, req.deviceId)
        cr = CommitResult(outcome: "updated", node: n2)
        notify(owner, sq, path, "put", "")
      else:
        # concurrent edit: deterministic LWW on (mtime, device id); loser is kept exactly once
        let incomingWins = (req.mtime, req.deviceId) > (ex.mtime, ex.device)
        var loserManifest, loserDev: string
        var loserMtime, loserSize: int64
        if incomingWins:
          loserManifest = ex.manifest; loserMtime = ex.mtime; loserSize = ex.size
          loserDev = "device-" & $ex.device
          pushVersion(db, ex, "conflict")
          db.exec("UPDATE nodes SET kind=?,size=?,mtime=?,mode=?,xattrs=?,link=?,hardlink=?,manifest=?,mime=?,rev=rev+1,vv=?,device=? WHERE id=?",
                  ps req.kind, pi sz, pi req.mtime, pi req.mode, ps(if req.xattrs.len > 0: req.xattrs else: ex.xattrs), ps req.link,
                  pi req.hardlink, ps manifest, ps mime, ps bumpVv(ex.vv, req.deviceId), pi req.deviceId, pi ex.id)
        else:
          loserManifest = manifest; loserMtime = req.mtime; loserSize = sz
          loserDev = if req.deviceName.len > 0: req.deviceName else: "device-" & $req.deviceId
        let cpath = conflictPathFor(path, loserDev, now)
        # at most one conflict copy per node: drop any earlier one first
        db.exec("DELETE FROM nodes WHERE owner=? AND conflict_of=?", pi owner, pi ex.id)
        ensureDirs(db, owner, parentOf(cpath), now, req.deviceId, true)
        db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,manifest,mime,rev,device,conflict_of) VALUES(?,?,?,?,?,'file',?,?,?,?,?,?,1,?,?)",
                pi owner, ps cpath, ps foldCase(cpath), ps parentOf(cpath), ps baseName(cpath), pi loserSize, pi loserMtime,
                pi loserMtime, pi req.mode, ps loserManifest, ps mime, pi req.deviceId, pi ex.id)
        let sq1 = db.journal(owner, cpath, "put", 1, req.deviceId)
        let n2 = db.getNode(owner, path)[1]
        let sq2 = db.journal(owner, path, "put", n2.rev, req.deviceId)
        cr = CommitResult(outcome: (if incomingWins: "conflict-won" else: "conflict-lost"), node: n2, conflictPath: cpath)
        notify(owner, sq1, cpath, "put", ""); notify(owner, sq2, path, "put", "")
  cr

proc listDir*(db: Db, owner: int64, path: string): seq[Node] =
  for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND parent=? AND deleted=0 AND path!='/' ORDER BY kind='dir' DESC, path_ci", pi owner, ps path):
    result.add toNode(r)

proc descendantsRange(path: string): (string, string) =
  # '/' + 1 == '0' : every descendant sorts in [path/, path0)
  (path & "/", path & "0")

proc softDelete*(db: Db, owner: int64, path: string, dev: int64) =
  if path == "/": fail 400, "cannot delete root"
  db.transaction:
    let (ok, n) = db.getNode(owner, path)
    if not ok: fail 404, "not found"
    let ts = nowSec()
    let (lo, hi) = descendantsRange(path)
    db.exec("UPDATE nodes SET deleted=1, deleted_at=? WHERE owner=? AND deleted=0 AND (path=? OR (path>=? AND path<?))",
            pi ts, pi owner, ps path, ps lo, ps hi)
    let sq = db.journal(owner, path, "delete", n.rev, dev)
    notify(owner, sq, path, "delete", "")

proc restore*(db: Db, owner: int64, path: string, dev: int64, cs: bool) =
  db.transaction:
    let (ok, n) = db.getNode(owner, path, includeDeleted = true)
    if not ok or not n.deleted: fail 404, "not in trash"
    let live = db.getNode(owner, path)
    if live[0]: fail 409, "something already exists at the original location"
    checkCollision(db, owner, path, cs)
    ensureDirs(db, owner, parentOf(path), nowSec(), dev, cs)
    let (lo, hi) = descendantsRange(path)
    db.exec("UPDATE nodes SET deleted=0, deleted_at=0, rev=rev+1 WHERE owner=? AND deleted=1 AND deleted_at=? AND (path=? OR (path>=? AND path<?))",
            pi owner, pi n.deletedAt, ps path, ps lo, ps hi)
    let sq = db.journal(owner, path, "restore", n.rev + 1, dev)
    notify(owner, sq, path, "restore", "")

proc trashList*(db: Db, owner: int64): seq[Node] =
  for r in db.query("SELECT " & NodeCols & " FROM nodes n WHERE owner=? AND deleted=1 AND NOT EXISTS (SELECT 1 FROM nodes p WHERE p.owner=n.owner AND p.path=n.parent AND p.deleted=1 AND p.deleted_at=n.deleted_at) ORDER BY deleted_at DESC", pi owner):
    result.add toNode(r)

proc purge*(db: Db, owner: int64, path: string) =
  db.transaction:
    let (ok, n) = db.getNode(owner, path, includeDeleted = true)
    if not ok or not n.deleted: fail 404, "not in trash"
    let (lo, hi) = descendantsRange(path)
    db.exec("DELETE FROM fts WHERE rowid IN (SELECT id FROM nodes WHERE owner=? AND deleted=1 AND deleted_at=? AND (path=? OR (path>=? AND path<?)))",
            pi owner, pi n.deletedAt, ps path, ps lo, ps hi) # no-op without fts rows
    db.exec("DELETE FROM nodes WHERE owner=? AND deleted=1 AND deleted_at=? AND (path=? OR (path>=? AND path<?))",
            pi owner, pi n.deletedAt, ps path, ps lo, ps hi)
    db.exec("DELETE FROM versions WHERE owner=? AND (path=? OR (path>=? AND path<?))", pi owner, ps path, ps lo, ps hi)

proc rewritePath(db: Db, id: int64, owner: int64, newPath: string) =
  db.exec("UPDATE nodes SET path=?, path_ci=?, parent=?, name=? WHERE id=?",
          ps newPath, ps foldCase(newPath), ps parentOf(newPath), ps baseName(newPath), pi id)

proc move*(db: Db, owner: int64, src, dst: string, dev: int64, cs: bool, overwrite = false) =
  ## rename/move is metadata-only: chunk manifests are untouched
  if src == "/" or dst == "/": fail 400, "cannot move root"
  if dst == src: return
  if dst.startsWith(src & "/"): fail 400, "cannot move a folder into itself"
  db.transaction:
    let (ok, n) = db.getNode(owner, src)
    if not ok: fail 404, "source not found"
    let (dok, d) = db.getNode(owner, dst, includeDeleted = true)
    if dok and not d.deleted:
      if not overwrite: fail 412, "destination exists"
      if d.kind == "dir" and n.kind != "dir": fail 409, "destination is a directory"
      softDelete(db, owner, dst, dev)
    if dok:   # deleted placeholder row or the item we just trashed: free the path
      db.exec("DELETE FROM nodes WHERE owner=? AND (path=? OR (path>=? AND path<?)) AND deleted=1", pi owner, ps dst, ps(dst & "/"), ps(dst & "0"))
    if foldCase(src) != foldCase(dst): checkCollision(db, owner, dst, cs)
    ensureDirs(db, owner, parentOf(dst), nowSec(), dev, cs)
    let (lo, hi) = descendantsRange(src)
    var kids: seq[(int64, string)]
    for r in db.query("SELECT id,path FROM nodes WHERE owner=? AND path>=? AND path<?", pi owner, ps lo, ps hi):
      kids.add (parseBiggestInt(r[0]), r[1])
    rewritePath(db, n.id, owner, dst)
    for (id, p) in kids: rewritePath(db, id, owner, dst & p[src.len .. ^1])
    db.exec("UPDATE nodes SET rev=rev+1, device=? WHERE id=?", pi dev, pi n.id)
    let sq = db.journal(owner, src, "move", n.rev + 1, dev, dst)
    notify(owner, sq, src, "move", dst)

proc copyTree*(db: Db, owner: int64, src, dst: string, dev: int64, cs: bool, overwrite = false) =
  ## copy shares chunks: no data is duplicated
  if dst == src or dst.startsWith(src & "/"): fail 400, "cannot copy into itself"
  db.transaction:
    let (ok, n) = db.getNode(owner, src)
    if not ok: fail 404, "source not found"
    let (dok, d) = db.getNode(owner, dst)
    if dok:
      if not overwrite: fail 412, "destination exists"
      softDelete(db, owner, dst, dev)
      db.exec("DELETE FROM nodes WHERE owner=? AND (path=? OR (path>=? AND path<?)) AND deleted=1", pi owner, ps dst, ps(dst & "/"), ps(dst & "0"))
    checkCollision(db, owner, dst, cs)
    ensureDirs(db, owner, parentOf(dst), nowSec(), dev, cs)
    var items = @[n]
    let (lo, hi) = descendantsRange(src)
    for r in db.query("SELECT " & NodeCols & " FROM nodes WHERE owner=? AND path>=? AND path<? AND deleted=0 AND conflict_of=0 ORDER BY path", pi owner, ps lo, ps hi):
      items.add toNode(r)
    for it in items:
      let np = dst & it.path[src.len .. ^1]
      db.exec("INSERT INTO nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,xattrs,link,manifest,mime,rev,device) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?)",
              pi owner, ps np, ps foldCase(np), ps parentOf(np), ps baseName(np), ps it.kind, pi it.size, pi it.mtime,
              pi it.birthtime, pi it.mode, ps it.xattrs, ps it.link, ps it.manifest, ps it.mime, pi dev)
    let sq = db.journal(owner, dst, "put", 1, dev)
    notify(owner, sq, dst, "restore", "")   # subtree appeared

proc changesSince*(db: Db, owner: int64, since: int64, limit = 1000): seq[tuple[seq: int64, path, op, aux: string, rev, device: int64]] =
  for r in db.query("SELECT seq,path,op,aux,rev,device FROM changes WHERE owner=? AND seq>? ORDER BY seq LIMIT ?", pi owner, pi since, pi limit):
    result.add (parseBiggestInt(r[0]), r[1], r[2], r[3], parseBiggestInt(r[4]), parseBiggestInt(r[5]))

proc latestSeq*(db: Db, owner: int64): int64 =
  db.scalarInt("SELECT COALESCE(MAX(seq),0) FROM changes WHERE owner=?", pi owner)

proc versionsOf*(db: Db, owner: int64, path: string): seq[tuple[id: int64, rev: int64, size: int64, mtime: int64, ts: int64, reason, manifest: string]] =
  for r in db.query("SELECT id,rev,size,mtime,ts,reason,manifest FROM versions WHERE owner=? AND path=? ORDER BY id DESC", pi owner, ps path):
    result.add (parseBiggestInt(r[0]), parseBiggestInt(r[1]), parseBiggestInt(r[2]), parseBiggestInt(r[3]), parseBiggestInt(r[4]), r[5], r[6])

# ---- block ownership (dedup is global on disk, but visibility is per user) -------------
proc claimBlock*(db: Db, owner: int64, hash: string) =
  db.exec("INSERT OR IGNORE INTO block_owners(hash,owner) VALUES(?,?)", ps hash, pi owner)

proc ownsBlock*(db: Db, owner: int64, hash: string): bool =
  db.scalarInt("SELECT 1 FROM block_owners WHERE hash=? AND owner=?", ps hash, pi owner) == 1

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
