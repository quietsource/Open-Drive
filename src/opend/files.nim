## File API, chunked sync endpoints (ODS/1), sharing, trash, versions, search.
import std/[asyncdispatch, asyncnet, json, strutils, tables, os, sets, posix]

template guardTree(body: untyped) =
  try: body
  except TreeError as e: raise httpErr(e.code, e.msg)

import ../odcore/[sqlite, identity, util, ffi, tree, chunker, gc, localfs, staging, chunkfile, zipw]
import http, state, auth

type Access* = tuple[owner: int64, path: string]

proc volumeSpace*(root: string): tuple[ok: bool, avail, used: int64] =
  ## free and used bytes of the disk the library lives on
  var v: Statvfs
  if root.len == 0 or statvfs(root.cstring, v) != 0: return (false, 0'i64, 0'i64)
  let frs = if v.f_frsize.int64 > 0: v.f_frsize.int64 else: v.f_bsize.int64
  (true, v.f_bavail.int64 * frs, max(0'i64, (v.f_blocks.int64 - v.f_bfree.int64) * frs))

proc nsFromMs(ms: int64): int64 = ms * 1_000_000

proc nodeJson*(n: Node, chunks = false): JsonNode =
  result = %*{"id": n.id, "path": n.path, "name": n.name, "kind": n.kind, "size": n.size,
              "mtime": n.mtime div 1_000_000, "mtime_ns": $n.mtime, "birthtime_ns": $n.birthtime, "mode": n.mode,
              "rev": n.rev, "mime": n.mime, "deleted": n.deleted}
  if n.hardlink != 0: result["hardlink"] = %n.hardlink
  if n.link.len > 0: result["link"] = %n.link
  if n.xattrs.len > 2: result["xattrs"] = (try: parseJson(n.xattrs) except CatchableError: newJObject())
  if n.conflictOf != 0: result["conflict"] = %true
  if n.deleted: result["deleted_at"] = %(n.deletedAt div 1_000_000_000)
  if chunks:
    var a = newJArray()
    if n.kind == "file":
      try:
        for c in manifestOf(app.db, n.owner, n): a.add %*{"h": c.hash, "s": c.size}
      except CatchableError: discard
    result["chunks"] = a

proc writable(u: User): bool = u.role != "guest"

proc resolve*(r: Request, rawPath: string, needWrite: bool): Access =
  ## Who owns the tree being addressed and may the caller do this there?
  authenticate(r)
  let me = r.session.user
  var path: string
  try: path = cleanPath(rawPath)
  except ValueError: raise httpErr(400, "invalid path")
  if needWrite and not me.writable: raise httpErr(403, "guest accounts are read-only")
  if r.session.kind == "web" and path.startsWith("/.conflicts") and needWrite: discard
  if r.query.hasKey("as") and r.query["as"] != $me.id:
    var owner: int64
    try: owner = parseBiggestInt(r.query["as"])
    except ValueError: raise httpErr(400, "bad owner")
    if app.db.shareCovers(owner, me.id, path, needWrite): return (owner, path)
    # administrator audit access: opt-in (owner switch), read-only, only where the admin panel itself is available,
    # and every request is written to the audit log
    if adminBrowseOn() and me.role in ["owner", "admin"] and (r.admin or app.cfg.adminFromLan) and app.db.userById(owner)[0]:
      if needWrite: raise httpErr(403, "administrator access to other people's files is read-only")
      audit("admin.browse", me.email, clientIp(r), $app.db.userById(owner)[1].email & " " & r.meth & " " & path)
      return (owner, path)
    raise httpErr(403, "not shared with you")
  (me.id, path)

proc caseSens*(owner: int64): bool = app.db.userById(owner)[1].caseSensitive

proc deviceName(id: int64): string =
  if id == 0: "web" else: app.db.one("SELECT name FROM devices WHERE id=?", pi id).join("")

proc parseIntHdr(r: Request, name: string, d: int64): int64 =
  try: parseBiggestInt(r.header(name, $d)) except ValueError: d

proc reqMtime(r: Request): int64 =
  if r.headers.hasKey("x-od-mtime-ns"):
    try: return parseBiggestInt(r.header("x-od-mtime-ns")) except ValueError: discard
  if r.headers.hasKey("x-od-mtime"):
    try: return nsFromMs(parseBiggestInt(r.header("x-od-mtime"))) except ValueError: discard
  nowNs()

proc reportCommit(r: Request, cr: CommitResult, code = 200) {.async.} =
  var j = %*{"outcome": cr.outcome, "node": nodeJson(cr.node, true)}
  if cr.conflictPath.len > 0: j["conflict_path"] = %cr.conflictPath
  await r.respondJson(if cr.outcome == "created": 201 else: code, $j)

# ---- download -------------------------------------------------------------------------------
proc parseRange(h: string, size: int64): (bool, int64, int64) =
  ## (ok, start, endInclusive); single range only
  if not h.startsWith("bytes="): return (false, 0, 0)
  let spec = h[6 .. ^1].split(',')[0].strip()
  let dash = spec.find('-')
  if dash < 0: return (false, 0, 0)
  try:
    if dash == 0:
      let n = parseBiggestInt(spec[1 .. ^1])
      return (true, max(0'i64, size - n), size - 1)
    let a = parseBiggestInt(spec[0 ..< dash])
    let b = if dash == spec.len - 1: size - 1 else: min(parseBiggestInt(spec[dash+1 .. ^1]), size - 1)
    if a > b or a >= size: return (false, 0, 0)
    (true, a, b)
  except ValueError: (false, 0, 0)

proc contentDisposition(name: string, attach: bool): string =
  (if attach: "attachment" else: "inline") & "; filename=\"" & name.multiReplace(("\"", "_"), ("\\", "_"), ("\r", ""), ("\n", "")).replace("/", "_") &
    "\"; filename*=UTF-8''" & urlEncodePath(name)

proc safeMime(m: string): string =
  # user HTML/SVG/XML is never rendered same-origin as the app
  let base = m.split(';')[0].toLowerAscii
  if base in ["text/html", "application/xhtml+xml", "text/xml", "application/xml", "image/svg+xml", "text/javascript"]:
    "text/plain; charset=utf-8"
  else: m

proc serveDisk*(r: Request, n: Node, disk: string, attach = false) {.async.} =
  ## streams a real file from the library; Range, ETag and 304 are answered from the file's own stat
  let fi = statInfo(disk)
  if not fi.exists or fi.kind != "file": raise httpErr(404, "not found")
  let size = fi.size
  let etag = "\"" & sha256Hex($fi.size & ":" & $fi.mtimeNs & ":" & $fi.ino)[0 ..< 24] & "\""
  var hs = @[("ETag", etag), ("Accept-Ranges", "bytes"), ("Content-Type", (if attach: "application/octet-stream" else: safeMime(n.mime))),
             ("Content-Disposition", contentDisposition(n.name, attach)),
             ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; img-src data:; media-src 'self'"),
             ("Cache-Control", "private, no-cache")]
  if r.header("if-none-match") == etag:
    await r.sendHead(304, [("ETag", etag)], 0); return
  var start = 0'i64
  var stop = size - 1
  var code = 200
  if r.headers.hasKey("range"):
    let (ok, a, b) = parseRange(r.header("range"), size)
    if not ok:
      await r.sendHead(416, [("Content-Range", "bytes */" & $size)], 0); return
    start = a; stop = b; code = 206
    hs.add ("Content-Range", "bytes " & $a & "-" & $b & "/" & $size)
  let length = if size == 0: 0'i64 else: stop - start + 1
  await r.sendHead(code, hs, length)
  if r.meth == "HEAD" or length == 0: return
  var f = open(disk, fmRead)
  try:
    f.setFilePos(start)
    var left = length
    var buf = newString(4 shl 20)
    while left > 0:
      let want = int(min(left, int64(buf.len)))
      let got = f.readBuffer(addr buf[0], want)
      if got <= 0: break
      await r.conn.sock.send(if got == buf.len: buf else: buf[0 ..< got])
      left -= got
      noteStreamed(got)
  finally: close(f)

proc handleGet*(r: Request, acc: Access) {.async.} =
  var n: Node
  var root: string
  guardTree:
    root = liveRoot(app.db, acc.owner)
    let (ok, nn) = app.db.ensureFresh(acc.owner, acc.path)     # picks up a host-side edit/delete first
    if not ok: raise httpErr(404, "not found")
    n = nn
  if n.kind == "dir": raise httpErr(400, "is a directory")
  let attach = r.query.getOrDefault("download", "") == "1"
  if r.query.hasKey("version"):
    for v in app.db.versionsOf(acc.owner, acc.path):
      if $v.id == r.query["version"]:
        await serveDisk(r, n, root / v.store, attach); return
    raise httpErr(404, "no such version")
  if n.kind == "symlink": await r.respondJson(200, $nodeJson(n)); return
  await serveDisk(r, n, diskPath(root, n.path), attach)

# ---- upload ---------------------------------------------------------------------------------
proc handlePutInner(r: Request, acc: Access) {.async.} =
  var kind = r.header("x-od-kind", "file")
  if kind notin ["file", "dir", "symlink"]: raise httpErr(400, "bad kind")
  if acc.path == "/": raise httpErr(400, "cannot write root")
  if r.header("if-none-match") == "*" and app.db.getNode(acc.owner, acc.path)[0]: raise httpErr(412, "already exists")
  var req = CommitReq(path: acc.path, kind: kind, mtime: reqMtime(r), mode: parseIntHdr(r, "x-od-mode", (if kind == "dir": 493 else: 420)),
                      baseRev: parseIntHdr(r, "x-od-base-rev", -1), deviceId: r.deviceId, link: r.header("x-od-link-target"),
                      birthtime: 0, hardlink: parseIntHdr(r, "x-od-hardlink", 0), mime: "")
  req.deviceName = deviceName(r.deviceId)
  if r.headers.hasKey("x-od-xattrs"):
    try: req.xattrs = $parseJson(r.header("x-od-xattrs")) except CatchableError: raise httpErr(400, "bad xattrs")
  if kind == "file":
    # stream straight into a temp file in the library (same filesystem -> the final step is one atomic rename)
    var root: string
    guardTree: root = liveRoot(app.db, acc.owner)
    let tmp = tmpFileIn(root)
    var f = open(tmp, fmWrite)
    var sha = initSha256()
    var ch = newChunker(chunkParams)
    var manifest: seq[Chunk]
    let emit = proc(c: string) = manifest.add (hash: sha256Hex(c), size: c.len)
    var sinceYield = 0
    try:
      while true:
        let part = await r.nextBodyPart()
        if part.len == 0: break
        f.write(part); sha.update(part)
        ch.feed(part, emit)
        sinceYield += part.len
        if sinceYield > 8 * 1024 * 1024:      # let other connections run even when this upload never has to wait
          sinceYield = 0
          await sleepAsync(0)
      ch.finish(emit)
      flushFile(f)
    except IOError, OSError:
      close(f); (try: removeFile(tmp) except OSError: discard)
      raise httpErr(507, "could not write to the library folder (disk full?)")
    except CatchableError:
      close(f); (try: removeFile(tmp) except OSError: discard)
      raise
    close(f)
    req.tmpFile = tmp; req.chash = toHex(sha.final()); req.manifest = manifest
  else:
    discard await r.readBody(64 * 1024)
  var cr: CommitResult
  try: cr = app.db.commit(acc.owner, req, caseSens(acc.owner))
  except TreeError as e: raise httpErr(e.code, e.msg)
  audit("file.put", r.session.user.email, clientIp(r), acc.path & " " & cr.outcome)
  await reportCommit(r, cr)

proc handlePut*(r: Request, acc: Access) {.async.} =
  try: await handlePutInner(r, acc)
  except HttpError as e:
    # leave a trace of WHY an upload was refused (the browser may only show "network error")
    if not rateLimited("putfail:" & clientIp(r), 120, 60):
      audit("file.put.fail", (if r.authed: r.session.user.email else: ""), clientIp(r), acc.path & " -> " & $e.status & " " & e.msg)
    raise

# ---- directory listing, metadata, delete --------------------------------------------------
proc handleTree(r: Request, rawPath: string) {.async.} =
  let acc = resolve(r, rawPath, false)
  guardTree:
    discard liveRoot(app.db, acc.owner)                                    # 503 if the library folder is offline
    discard app.db.reindexDir(acc.owner, acc.path, false)                  # always show what is really on disk
  var cur: Node
  if acc.path == "/":
    cur = Node(path: "/", kind: "dir", name: "", mode: 493, rev: 1)
  else:
    let (ok, n) = app.db.getNode(acc.owner, acc.path)
    if not ok: raise httpErr(404, "not found")
    if n.kind != "dir": raise httpErr(400, "not a directory")
    cur = n
  var entries = newJArray()
  for n in app.db.listDir(acc.owner, acc.path):
    if n.name == ".conflicts" and r.query.getOrDefault("hidden", "") != "1": continue
    entries.add nodeJson(n)
  await r.respondJson(200, $(%*{"node": nodeJson(cur), "entries": entries, "owner": acc.owner}))

proc handleMeta(r: Request, rawPath: string) {.async.} =
  let writing = r.meth == "PATCH"
  let acc = resolve(r, rawPath, writing)
  var ok = false
  var n: Node
  guardTree:
    (ok, n) = app.db.ensureFresh(acc.owner, acc.path)
  if not ok: raise httpErr(404, "not found")
  if not writing:
    var j = nodeJson(n, true)
    var vs = newJArray()
    for v in app.db.versionsOf(acc.owner, acc.path): vs.add %*{"id": v.id, "rev": v.rev, "size": v.size, "ts": v.ts, "reason": v.reason}
    j["versions"] = vs
    await r.respondJson(200, $j); return
  let b = await parseJsonBody(r)
  var j = nodeJson(n)
  guardTree:
    # mtime/mode are real file attributes: apply them to the file, then let the index pick the change up
    let root = liveRoot(app.db, acc.owner)
    let disk = diskPath(root, acc.path)
    if b.hasKey("mtime_ns"): setMtimeNs(disk, parseBiggestInt(b["mtime_ns"].getStr("0")))
    elif b.hasKey("mtime"): setMtimeNs(disk, nsFromMs(b["mtime"].getBiggestInt()))
    if b.hasKey("mode"): setMode(disk, (int64(b["mode"].getInt()) and 0o7777) or 0o600)
    if b.hasKey("xattrs"): app.db.exec("UPDATE nodes SET xattrs=? WHERE id=?", ps $b["xattrs"], pi n.id)
    discard refreshPath(app.db, acc.owner, root, acc.path)
    j = nodeJson(app.db.getNode(acc.owner, acc.path)[1])
  if b.hasKey("name") and b["name"].kind == JString:
    let nn = b["name"].getStr()
    if nn.len == 0 or '/' in nn or nn in [".", ".."]: raise httpErr(400, "bad name")
    let dst = (if parentOf(acc.path) == "/": "" else: parentOf(acc.path)) & "/" & nn
    try: app.db.move(acc.owner, acc.path, dst, r.deviceId, caseSens(acc.owner))
    except TreeError as e: raise httpErr(e.code, e.msg)
    j = nodeJson(app.db.getNode(acc.owner, dst)[1])
  await r.respondJson(200, $j)

proc handleDelete*(r: Request, acc: Access) {.async.} =
  try: app.db.softDelete(acc.owner, acc.path, r.deviceId)
  except TreeError as e: raise httpErr(e.code, e.msg)
  audit("file.delete", r.session.user.email, clientIp(r), acc.path)
  await r.respondJson(200, "{\"ok\":true,\"trashed\":true}")

proc handleMoveCopy(r: Request, copy: bool) {.async.} =
  authenticate(r)
  let b = await parseJsonBody(r)
  let src = resolve(r, b.getOrDefault("from").getStr(), true)
  let dstPath = (try: cleanPath(b.getOrDefault("to").getStr()) except ValueError: raise httpErr(400, "bad destination"))
  let overwrite = b.getOrDefault("overwrite").getBool(false)
  try:
    if copy: app.db.copyTree(src.owner, src.path, dstPath, r.deviceId, caseSens(src.owner), overwrite)
    else: app.db.move(src.owner, src.path, dstPath, r.deviceId, caseSens(src.owner), overwrite)
  except TreeError as e: raise httpErr(e.code, e.msg)
  audit(if copy: "file.copy" else: "file.move", r.session.user.email, clientIp(r), src.path & " -> " & dstPath)
  await r.respondJson(200, $(%*{"ok": true, "node": nodeJson(app.db.getNode(src.owner, dstPath)[1])}))

# ---- trash & versions & search & shares ------------------------------------------------
proc handleTrash(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  if r.meth == "GET":
    var a = newJArray()
    for n in app.db.trashList(me.id): a.add nodeJson(n)
    await r.respondJson(200, $(%*{"entries": a})); return
  if not me.writable: raise httpErr(403, "guest accounts are read-only")
  let b = await parseJsonBody(r)
  let action = b.getOrDefault("action").getStr()
  try:
    case action
    of "restore": app.db.restore(me.id, (if b.hasKey("path"): cleanPath(b["path"].getStr()) else: ""), r.deviceId, me.caseSensitive, b.getOrDefault("id").getBiggestInt(0))
    of "purge": app.db.purge(me.id, (if b.hasKey("path"): cleanPath(b["path"].getStr()) else: ""), b.getOrDefault("id").getBiggestInt(0))
    of "empty":
      for n in app.db.trashList(me.id): app.db.purge(me.id, n.path, n.id)
    else: raise httpErr(400, "unknown action")
  except TreeError as e: raise httpErr(e.code, e.msg)
  except ValueError: raise httpErr(400, "invalid path")
  audit("trash." & action, me.email, clientIp(r), b.getOrDefault("path").getStr())
  await r.respondJson(200, "{\"ok\":true}")

proc handleVersions(r: Request) {.async.} =
  let acc = resolve(r, r.query.getOrDefault("path", ""), r.meth == "POST")
  if r.meth == "GET":
    var vs = newJArray()
    for v in app.db.versionsOf(acc.owner, acc.path): vs.add %*{"id": v.id, "rev": v.rev, "size": v.size, "mtime": v.mtime div 1_000_000, "ts": v.ts, "reason": v.reason}
    await r.respondJson(200, $(%*{"versions": vs})); return
  let b = await parseJsonBody(r)
  let vid = $b.getOrDefault("id").getInt()
  for v in app.db.versionsOf(acc.owner, acc.path):
    if $v.id == vid:
      let (_, cur) = app.db.getNode(acc.owner, acc.path, true)
      try:
        let root = liveRoot(app.db, acc.owner)
        let tmp = tmpFileIn(root)
        copyFile(root / v.store, tmp)                      # restoring keeps the old version; the current one becomes a version too
        let req = CommitReq(path: acc.path, kind: "file", tmpFile: tmp, chash: fileSha256(tmp), mtime: nowNs(), mode: (if cur.mode != 0: cur.mode else: 420), baseRev: -1, deviceId: r.deviceId)
        let cr = app.db.commit(acc.owner, req, caseSens(acc.owner))
        await reportCommit(r, cr)
      except TreeError as e: raise httpErr(e.code, e.msg)
      return
  raise httpErr(404, "no such version")

proc handleSearch(r: Request) {.async.} =
  authenticate(r)
  let q = r.query.getOrDefault("q", "")
  if q.len > 200: raise httpErr(400, "query too long")
  var a = newJArray()
  for n in app.db.search(r.session.user.id, q, 100, app.hasFts): a.add nodeJson(n)
  await r.respondJson(200, $(%*{"results": a}))

proc handleShare(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  case r.meth
  of "POST":
    if not me.writable: raise httpErr(403, "guest accounts are read-only")
    let b = await parseJsonBody(r)
    var path: string
    try: path = cleanPath(b.getOrDefault("path").getStr())
    except ValueError: raise httpErr(400, "invalid path")
    let perm = b.getOrDefault("perm").getStr("read")
    if perm notin ["read", "write"]: raise httpErr(400, "perm must be read or write")
    if path != "/" and not app.db.getNode(me.id, path)[0]: raise httpErr(404, "path not found")
    let (ok, g) = app.db.userByEmail(b.getOrDefault("email").getStr())
    if not ok or g.state != "active": raise httpErr(404, "no active user with that email")
    if g.id == me.id: raise httpErr(400, "cannot share with yourself")
    app.db.exec("INSERT INTO shares(owner,path,grantee,perm,created) VALUES(?,?,?,?,?) ON CONFLICT(owner,path,grantee) DO UPDATE SET perm=excluded.perm",
                pi me.id, ps path, pi g.id, ps perm, pi nowSec())
    audit("share.create", me.email, clientIp(r), path & " -> " & g.email & " " & perm)
    await r.respondJson(200, "{\"ok\":true}")
  of "DELETE":
    let id = r.query.getOrDefault("id")
    app.db.exec("DELETE FROM shares WHERE id=? AND (owner=? OR grantee=?)", ps id, pi me.id, pi me.id)
    await r.respondJson(200, "{\"ok\":true}")
  else:
    var mine = newJArray(); var withMe = newJArray()
    for s in app.db.query("SELECT s.id,s.path,s.perm,u.email FROM shares s JOIN users u ON u.id=s.grantee WHERE s.owner=?", pi me.id):
      mine.add %*{"id": parseInt(s[0]), "path": s[1], "perm": s[2], "email": s[3]}
    for s in app.db.query("SELECT s.id,s.path,s.perm,u.email,s.owner FROM shares s JOIN users u ON u.id=s.owner WHERE s.grantee=?", pi me.id):
      withMe.add %*{"id": parseInt(s[0]), "path": s[1], "perm": s[2], "email": s[3], "owner": parseInt(s[4])}
    await r.respondJson(200, $(%*{"by_me": mine, "with_me": withMe}))

proc handleMe(r: Request) {.async.} =
  authenticate(r)
  let me = r.session.user
  if r.meth == "PATCH":
    let b = await parseJsonBody(r)
    if b.hasKey("prefs"):
      let s = $b["prefs"]
      if s.len > 65536: raise httpErr(413, "prefs too large")
      app.db.exec("UPDATE users SET prefs=? WHERE id=?", ps s, pi me.id)
    if b.hasKey("caseSensitive"):
      app.db.exec("UPDATE users SET case_sensitive=? WHERE id=?", pi(if b["caseSensitive"].getBool(): 1 else: 0), pi me.id)
  let u = app.db.userById(me.id)[1]
  let usage = app.db.one("SELECT COUNT(*), COALESCE(SUM(size),0) FROM nodes WHERE owner=? AND kind='file' AND deleted=0", pi me.id)
  var j = %*{"user": userJson(u), "usage": {"files": parseInt(usage[0]), "bytes": parseBiggestInt(usage[1])}, "adminCanBrowse": adminBrowseOn()}
  try:
    let sp = volumeSpace(libRoot(app.db, me.id))     # for "used / available" in the sidebar
    if sp.ok and libOnline(app.db, me.id): j["usage"]["free"] = %sp.avail
  except CatchableError: discard
  if me.role in ["owner", "admin"]:      # where the files live on the host is only shown to administrators
    j["library"] = %*{"path": libRoot(app.db, me.id), "online": libOnline(app.db, me.id), "custom": app.db.scalarInt("SELECT root!='' FROM users WHERE id=?", pi me.id) == 1}
  await r.respondJson(200, $j)

# ---- ODS/1: chunk-level sync -----------------------------------------------------------------
proc handleSync(r: Request, sub: string) {.async.} =
  authenticate(r)
  let me = r.session.user
  case sub
  of "handshake":
    let name = if r.deviceId != 0: deviceName(r.deviceId) else: "web"
    await r.respondJson(200, $(%*{"protocol": "ods/1", "server": app.cfg.instanceName,
        "chunker": {"min": chunkParams.minSize, "avg": chunkParams.avgSize, "max": chunkParams.maxSize, "algorithm": "fastcdc-gear64-n2"},
        "cursor": app.db.latestSeq(me.id), "user": userJson(me), "device_id": r.deviceId, "device_name": name,
        "features": ["chunk-have", "chunk-put", "commit", "changes", "ws-push", "ranges"]}))
  of "changes":
    let since = try: parseBiggestInt(r.query.getOrDefault("since", "0")) except ValueError: 0'i64
    let floor = app.db.scalarInt("SELECT COALESCE((SELECT v FROM meta WHERE k='journal_floor'),0)")
    if since > 0 and since < floor:
      await r.respondJson(200, $(%*{"reset": true, "changes": [], "latest": app.db.latestSeq(me.id)})); return
    # long-poll: hold the request until the journal moves (<= 30 s) so clients get pushes without rescans
    var waitMs = (try: min(30, parseInt(r.query.getOrDefault("wait", "0"))) except ValueError: 0) * 1000
    while waitMs > 0 and app.db.latestSeq(me.id) <= since:
      await sleepAsync(150); waitMs -= 150
    var a = newJArray()
    for c in app.db.changesSince(me.id, since, 2000):
      a.add %*{"seq": c.seq, "path": c.path, "op": c.op, "aux": c.aux, "rev": c.rev, "device": c.device}
    await r.respondJson(200, $(%*{"changes": a, "latest": app.db.latestSeq(me.id)}))
  of "snapshot":
    # paged full listing used once at first sync; afterwards only the journal is read
    let after = r.query.getOrDefault("after", "")
    var a = newJArray()
    var last = after
    for row in app.db.query("SELECT id FROM nodes WHERE owner=? AND deleted=0 AND path>? AND path!='/' ORDER BY path LIMIT 2000", pi me.id, ps after):
      let n = app.db.nodeById(parseBiggestInt(row[0]))[1]
      a.add nodeJson(n, true); last = n.path
    await r.respondJson(200, $(%*{"nodes": a, "next": (if a.len == 2000: last else: ""), "cursor": app.db.latestSeq(me.id)}))
  of "have":
    if not me.writable: raise httpErr(403, "read-only")
    let b = await parseJsonBody(r)
    var missing = newJArray()
    if b.hasKey("hashes"):
      for h in b["hashes"]:
        let hs = h.getStr()
        if hs.len != 64 or not isHex(hs): raise httpErr(400, "bad hash")
        # only chunks of THIS user's own files (or their pending uploads) count: `have` can never be
        # used to probe what other users store
        if not app.db.hasChunk(me.id, hs): missing.add %hs
    await r.respondJson(200, $(%*{"missing": missing}))
  of "commit":
    if not me.writable: raise httpErr(403, "read-only")
    let b = await parseJsonBody(r)
    var path: string
    try: path = cleanPath(b.getOrDefault("path").getStr())
    except ValueError: raise httpErr(400, "invalid path")
    var req = CommitReq(path: path, kind: b.getOrDefault("kind").getStr("file"), mode: b.getOrDefault("mode").getInt(420),
                        baseRev: (if b.hasKey("base_rev"): b["base_rev"].getBiggestInt() else: -1), deviceId: r.deviceId,
                        link: b.getOrDefault("link").getStr(), hardlink: b.getOrDefault("hardlink").getBiggestInt(0))
    req.deviceName = deviceName(r.deviceId)
    req.mtime = (try: parseBiggestInt(b.getOrDefault("mtime_ns").getStr("0")) except ValueError: 0'i64)
    if req.mtime == 0: req.mtime = nowNs()
    req.birthtime = (try: parseBiggestInt(b.getOrDefault("birthtime_ns").getStr("0")) except ValueError: 0'i64)
    if b.hasKey("xattrs"): req.xattrs = $b["xattrs"]
    var missing = newJArray()
    if b.hasKey("chunks"):
      for c in b["chunks"]:
        let h = c.getOrDefault("h").getStr()
        if h.len != 64 or not isHex(h): raise httpErr(400, "bad chunk hash")
        if not app.db.hasChunk(me.id, h): missing.add %h
        req.manifest.add (hash: h, size: c.getOrDefault("s").getInt())
    if missing.len > 0: await r.respondJson(409, $(%*{"error": "chunks missing", "missing": missing})); return
    if req.kind == "file":
      # assemble the file from staged uploads and byte ranges of files already in this library,
      # verifying every chunk's hash as it is copied
      var root: string
      guardTree: root = liveRoot(app.db, me.id)
      let tmp = tmpFileIn(root)
      var f = open(tmp, fmWrite)
      var sha = initSha256()
      var bad = ""
      try:
        for c in req.manifest:
          let (ok, data) = app.db.chunkBytes(me.id, c.hash)
          if not ok or data.len != c.size or sha256Hex(data) != c.hash: bad = c.hash; break
          f.write(data); sha.update(data)
        flushFile(f)
      except IOError, OSError:
        close(f); (try: removeFile(tmp) except OSError: discard)
        raise httpErr(507, "could not write to the library folder (disk full?)")
      close(f)
      if bad.len > 0:
        (try: removeFile(tmp) except OSError: discard)
        await r.respondJson(409, $(%*{"error": "chunks missing", "missing": [bad]})); return
      req.tmpFile = tmp; req.chash = toHex(sha.final())
    else: req.manifest = @[]
    var cr: CommitResult
    try: cr = app.db.commit(me.id, req, me.caseSensitive)
    except TreeError as e: raise httpErr(e.code, e.msg)
    for c in req.manifest: dropStaged(storageRoot, me.id, c.hash)
    await reportCommit(r, cr)
  else:
    if sub.startsWith("chunk/"):
      let h = sub[6 .. ^1]
      if h.len != 64 or not isHex(h): raise httpErr(400, "bad hash")
      if r.meth == "PUT":
        if not me.writable: raise httpErr(403, "read-only")
        var body = ""
        while true:
          let p = await r.nextBodyPart()
          if p.len == 0: break
          body.add p
          if body.len > 16 * 1024 * 1024: raise httpErr(413, "chunk too large")
        if sha256Hex(body) != h: raise httpErr(400, "hash mismatch")
        let fresh = putStaged(storageRoot, me.id, h, body)
        await r.respondJson(if fresh: 201 else: 200, "{\"ok\":true}")
      elif r.meth == "GET" or r.meth == "HEAD":
        let (found, data) = app.db.chunkBytes(me.id, h)
        if not found: raise httpErr(404, "no such chunk")
        await r.respond(200, data, "application/octet-stream", [("Cache-Control", "private, immutable")])
      else: raise httpErr(405, "method not allowed")
    else: raise httpErr(404, "not found")

proc handleFileRoute*(r: Request, prefix, rest: string) {.async.} =
  case prefix
  of "tree": await handleTree(r, rest)
  of "meta": await handleMeta(r, rest)
  of "file":
    # spec alias: /file/{path}/meta -> metadata, unless a real file called "meta" exists there
    var p = rest
    if p.endsWith("/meta") or p == "meta":
      let base = p[0 ..< max(0, p.len - 5)]
      authenticate(r)
      var full = ""
      try: full = cleanPath(p) except ValueError: discard
      if r.meth in ["GET", "PATCH"] and not app.db.getNode(r.session.user.id, full)[0] and r.query.getOrDefault("as", "") == "":
        await handleMeta(r, base); return
    case r.meth
    of "GET", "HEAD": await handleGet(r, resolve(r, p, false))
    of "PUT": await handlePut(r, resolve(r, p, true))
    of "DELETE": await handleDelete(r, resolve(r, p, true))
    else: raise httpErr(405, "method not allowed")
  else: raise httpErr(404, "not found")


# ---- folder / multi-file download as a streamed ZIP ----------------------------------------------
type ZItem = object
  zname, path: string
  isDir: bool
  size, mtime: int64

proc alreadyCompressed(name: string): bool =
  let ext = name.rsplit('.', maxsplit = 1)[^1].toLowerAscii
  ext in ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "mp3", "m4a", "aac", "ogg", "opus", "flac", "mp4", "m4v", "mov", "mkv", "webm", "avi",
          "zip", "7z", "rar", "gz", "tgz", "bz2", "xz", "zst", "dmg", "iso", "pdf", "docx", "xlsx", "pptx", "odt", "apk", "jar"]

proc handleZip(r: Request) {.async.} =
  if r.meth notin ["GET", "HEAD"]: raise httpErr(405, "GET only")
  var paths: seq[string]
  try:
    for x in parseJson(r.query.getOrDefault("paths", "[]")): paths.add x.getStr
  except CatchableError: raise httpErr(400, "bad paths")
  if paths.len == 0 or paths.len > 2000: raise httpErr(400, "choose between 1 and 2000 items")
  var owner = 0'i64
  var items: seq[ZItem]
  var root: string
  var top = ""
  proc walk(path, prefix: string) =
    if items.len > 250_000: raise httpErr(413, "too many files for one download")
    let (ok, n) = app.db.ensureFresh(owner, path)
    if not ok or n.conflictOf != 0: return
    if n.kind == "dir":
      items.add ZItem(zname: prefix & n.name & "/", path: path, isDir: true, mtime: n.mtime div 1_000_000_000)
      discard app.db.reindexDir(owner, path, false)
      for c in app.db.listDir(owner, path): walk(c.path, prefix & n.name & "/")
    elif n.kind == "file":
      items.add ZItem(zname: prefix & n.name, path: path, size: n.size, mtime: n.mtime div 1_000_000_000)
  guardTree:
    var first = true
    for p in paths:
      let acc = resolve(r, p, false)
      if first: owner = acc.owner; root = liveRoot(app.db, acc.owner); first = false
      elif acc.owner != owner: raise httpErr(400, "items must come from one library")
      if acc.path == "/":
        for c in app.db.listDir(owner, "/"): walk(c.path, "")
        top = "Open Drive"
      else:
        walk(acc.path, "")
        if paths.len == 1: top = baseName(acc.path)
  if top.len == 0: top = "Open Drive"
  let fname = r.query.getOrDefault("name", "")
  let zipName = (if fname.len > 0: fname else: top) & ".zip"
  await r.sendHead(200, [("Content-Type", "application/zip"), ("Content-Disposition", contentDisposition(zipName, true)),
                         ("Cache-Control", "no-store"), ("X-Accel-Buffering", "no")])
  if r.meth == "HEAD": return
  var offset = 0'i64
  var central = ""
  var count = 0
  var buf = newString(1 shl 20)
  proc emit(data: string) {.async.} =
    if data.len == 0: return
    await r.writeBody(data, true)
    offset += data.len
  for it in items:
    var e = ZEntry(name: it.zname, offset: offset, isDir: it.isDir, size: 0)
    (e.dosTime, e.dosDate) = dosStamp(it.mtime)
    if it.isDir:
      await emit(localHeader(e)); central.add centralEntry(e); inc count; continue
    var f: File
    try: f = open(diskPath(root, it.path), fmRead)
    except CatchableError: continue                       # vanished while zipping: leave it out
    try:
      e.z64 = it.size >= 0xFFFFFFFF'i64
      e.deflated = it.size > 0 and not alreadyCompressed(it.zname)      # photos, video, archives gain nothing: store them
      await emit(localHeader(e))
      var crc = crcInit(); var total = 0'i64; var stored = 0'i64
      let dz = if e.deflated: newDeflater(5) else: nil
      try:
        while true:
          let got = f.readBuffer(addr buf[0], buf.len)
          if got <= 0: break
          crc = crcUpdate(crc, buf, got); total += got
          if e.deflated:
            let z = dz.feed(buf, got, false)
            if z.len > 0: stored += z.len; await emit(z)
          else: stored += got; await emit(buf[0 ..< got])
          noteStreamed(got)
        if e.deflated:
          let z = dz.feed("", 0, true)
          if z.len > 0: stored += z.len; await emit(z)
      finally: (if dz != nil: dz.close())
      e.crc = crcFinal(crc); e.size = total; e.csize = stored
      await emit(dataDescriptor(e)); central.add centralEntry(e); inc count
    finally: close(f)
  let cdOffset = offset
  await emit(central)
  await emit(endRecords(count, cdOffset, central.len.int64))
  await r.endChunked()

proc handleApiMisc*(r: Request, name: string, rest: string) {.async.} =
  case name
  of "move": await handleMoveCopy(r, false)
  of "copy": await handleMoveCopy(r, true)
  of "trash": await handleTrash(r)
  of "zip": await handleZip(r)
  of "versions": await handleVersions(r)
  of "search": await handleSearch(r)
  of "share": await handleShare(r)
  of "me": await handleMe(r)
  of "sync": await handleSync(r, rest)
  else: raise httpErr(404, "not found")
