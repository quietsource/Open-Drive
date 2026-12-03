## WebDAV (class 1+2 subset) so any OS can map the drive without the native client.
## Auth: HTTP Basic with the account email + account password (no app passwords).
## Accounts with two-factor authentication cannot use Basic auth (there is nowhere to
## put the second factor); they sign in through the web interface or a paired device.
import std/[asyncdispatch, asyncnet, strutils, uri, times, json, tables]
import ../odcore/[sqlite, util, tree, identity, ffi]
import http, state, auth, files

proc xmlEsc(s: string): string =
  ## Escape element text, dropping bytes that are illegal in XML 1.0 even when escaped
  ## (control characters other than tab/LF/CR, which a strict parser rejects with a
  ## fatal error — file names on disk may legally contain them, e.g. form feed).
  ## Byte-level filtering is safe for UTF-8: all dropped bytes are single-byte chars,
  ## multibyte sequences never contain bytes below 0x80.
  var clean = newStringOfCap(s.len)
  for c in s:
    if ord(c) < 0x20 and c notin {'\t', '\n', '\r'}: continue
    clean.add c
  clean.multiReplace(("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;"))

proc href(path: string, isDir: bool): string =
  let p = if path == "/": "" else: path
  "/dav" & urlEncodePath(p) & (if isDir: "/" else: "")

proc httpDate(ns: int64): string =
  fromUnix(ns div 1_000_000_000).utc().format("ddd, dd MMM yyyy HH:mm:ss 'GMT'")

proc volumeQuota(root: string): string =
  ## RFC 4331 quota properties of the disk the library lives on. Windows Explorer and Finder read these to show the drive's
  ## size and free space (without them Windows shows an unrelated local disk).
  let sp = volumeSpace(root)
  if not sp.ok: return ""
  "<D:quota-available-bytes>" & $sp.avail & "</D:quota-available-bytes><D:quota-used-bytes>" & $sp.used & "</D:quota-used-bytes>"

proc entry(n: Node, quota = ""): string =
  let dir = n.kind == "dir"
  result = "<D:response><D:href>" & xmlEsc(href(n.path, dir)) & "</D:href><D:propstat><D:prop>" &
    "<D:displayname>" & xmlEsc(n.name) & "</D:displayname>" &
    (if dir: "<D:resourcetype><D:collection/></D:resourcetype>" & quota else: "<D:resourcetype/>") &
    "<D:getlastmodified>" & httpDate(n.mtime) & "</D:getlastmodified>" &
    "<D:creationdate>" & fromUnix(max(n.birthtime, n.mtime) div 1_000_000_000).utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'") & "</D:creationdate>"
  if not dir:
    result.add "<D:getcontentlength>" & $n.size & "</D:getcontentlength><D:getcontenttype>" & xmlEsc(n.mime.split(';')[0]) &
                "</D:getcontenttype><D:getetag>\"" & $n.rev & "-" & $n.id & "\"</D:getetag>"
  result.add "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"

proc davPath(r: Request): string = r.path["/dav".len .. ^1]

proc destinationPath(r: Request): string =
  let d = r.header("destination")
  if d.len == 0: raise httpErr(400, "Destination header required")
  var p = d
  if "://" in d: p = parseUri(d).path
  p = pathDecode(p)
  if not p.startsWith("/dav"): raise httpErr(502, "destination outside this server")
  try: cleanPath(p["/dav".len .. ^1])
  except ValueError: raise httpErr(400, "bad destination")

proc handleDav*(r: Request) {.async.} =
  if r.meth == "OPTIONS":
    await r.respond(200, "", "text/plain", [("DAV", "1, 2"), ("MS-Author-Via", "DAV"),
      ("Allow", "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH, LOCK, UNLOCK")])
    return
  try: authenticate(r, allowBasic = true)
  except HttpError as e:
    if e.status == 401:
      # diagnostics for picky clients (Windows' WebDAV mini-redirector): what did it try, and with which scheme?
      let scheme = if r.header("authorization").len > 0: r.header("authorization").split(' ')[0] else: "none"
      if not rateLimited("dav401:" & clientIp(r), 40, 60):
        audit("dav.challenge", "", clientIp(r), r.meth & " " & r.path & " auth=" & scheme & " ua=" & r.header("user-agent"))
      # plain `Basic realm` only: the optional charset parameter is legal but some Windows clients choke on it
      await r.respond(401, "authentication required", "text/plain", [("WWW-Authenticate", "Basic realm=\"Open Drive\"")])
      return
    raise
  let me = r.session.user
  let relRaw = davPath(r)
  case r.meth
  of "GET", "HEAD":
    let acc = resolve(r, relRaw, false)
    let (ok, n) = app.db.getNode(acc.owner, acc.path)
    if ok and n.kind == "dir":
      await r.respond(200, "<html><body>Open Drive WebDAV collection</body></html>", "text/html; charset=utf-8"); return
    await handleGet(r, acc)
  of "PUT": await handlePut(r, resolve(r, relRaw, true))
  of "DELETE": await handleDelete(r, resolve(r, relRaw, true))
  of "MKCOL":
    let acc = resolve(r, relRaw, true)
    if app.db.getNode(acc.owner, acc.path)[0]: raise httpErr(405, "already exists")
    discard await r.readBody(1024)
    try:
      discard app.db.commit(acc.owner, CommitReq(path: acc.path, kind: "dir", mtime: nowNs(), mode: 493, baseRev: -1, deviceId: 0), caseSens(acc.owner))
    except TreeError as e: raise httpErr(if e.code == 409: 409 else: e.code, e.msg)
    await r.respond(201, "")
  of "PROPFIND":
    let acc = resolve(r, relRaw, false)
    discard await r.readBody(65536)
    let depth = r.header("depth", "1")
    if depth == "infinity": raise httpErr(403, "Depth: infinity is not supported")
    var nodes: seq[Node]
    if acc.path == "/":
      nodes.add Node(path: "/", name: "", kind: "dir", mtime: nowNs(), birthtime: nowNs())
    else:
      let (ok, n) = app.db.getNode(acc.owner, acc.path)
      if not ok: raise httpErr(404, "not found")
      nodes.add n
    if depth != "0" and nodes[0].kind == "dir":
      for c in app.db.listDir(acc.owner, acc.path):
        nodes.add c
    var body = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
    var quota = ""
    try: quota = volumeQuota(liveRoot(app.db, acc.owner)) except CatchableError: discard
    for n in nodes: body.add entry(n, quota)
    body.add "</D:multistatus>"
    await r.respond(207, body, "application/xml; charset=utf-8")
  of "PROPPATCH":
    discard await r.readBody(65536)
    await r.respond(207, "<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\"><D:response><D:href>" & xmlEsc(r.path) &
      "</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>", "application/xml; charset=utf-8")
  of "MOVE", "COPY":
    let src = resolve(r, relRaw, true)
    let dst = destinationPath(r)
    let overwrite = r.header("overwrite", "T").toUpperAscii != "F"
    let existed = app.db.getNode(src.owner, dst)[0]
    try:
      if r.meth == "MOVE": app.db.move(src.owner, src.path, dst, r.deviceId, caseSens(src.owner), overwrite)
      else: app.db.copyTree(src.owner, src.path, dst, r.deviceId, caseSens(src.owner), overwrite)
    except TreeError as e: raise httpErr(e.code, e.msg)
    await r.respond(if existed: 204 else: 201, "")
  of "LOCK":
    # advisory, stateless locks: enough for Finder / Office, which refuse to write without LOCK support
    discard await r.readBody(65536)
    let token = "opaquelocktoken:" & randomHex(8)
    await r.respond(200, "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:prop xmlns:D=\"DAV:\"><D:lockdiscovery><D:activelock>" &
      "<D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>infinity</D:depth>" &
      "<D:owner>" & xmlEsc(me.email) & "</D:owner><D:timeout>Second-3600</D:timeout><D:locktoken><D:href>" & token &
      "</D:href></D:locktoken></D:activelock></D:lockdiscovery></D:prop>", "application/xml; charset=utf-8", [("Lock-Token", "<" & token & ">")])
  of "UNLOCK": await r.respond(204, "")
  else: raise httpErr(405, "method not allowed")
