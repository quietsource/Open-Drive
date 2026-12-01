## Minimal HTTP/1.1 server over async sockets (TLS or plain). Streaming request bodies,
## streaming/chunked responses, keep-alive, Expect: 100-continue, hard header limits.
import std/[asyncdispatch, asyncnet, net, strutils, tables, times, uri, hashes]
import ../odcore/[util, tlsutil, identity]

type
  Conn* = ref object
    sock*: AsyncSocket
    buf: string
    pos: int
    peerIp*: string
    certFp*: string
    upgraded*: bool
    lastActive*: int64       # monotonic seconds, maintained by fill()
    idleLimit*: int64        # seconds of silence tolerated in the current phase
  BodyKind = enum bkNone, bkLength, bkChunked
  Request* = ref object
    conn*: Conn
    meth*, target*, path*, rawQuery*: string
    query*: Table[string, string]
    headers*: Table[string, string]
    bkind: BodyKind
    remaining: int64
    chunkLeft: int64
    bodyDone: bool
    keepAlive*: bool
    responded*: bool
    headReq: bool
    admin*: bool                 # arrived on the loopback admin listener
    lport*: int                  # port of the listener that accepted the connection
    plain*: bool                 # arrived on the plaintext redirect listener
    deviceId*, userIdFromCert*: int64
    authed*: bool
    session*: Session
    sessionVia*: string          # cookie | bearer | basic | cert
    cookies*: Table[string, string]
    setCookies*: seq[string]
  Handler* = proc(req: Request): Future[void]
  HttpError* = object of CatchableError
    status*: int

const MaxHeaderBytes = 64 * 1024
const ReadChunk = 256 * 1024
const MaxConns = 2048
var streamedSinceGc = 0

proc noteStreamed*(n: int) =
  ## Under ORC the Future objects created per streamed slice form reference cycles that otherwise
  ## linger (and with them every slice's bytes). Collect cycles every ~16 MiB moved.
  streamedSinceGc += n
  if streamedSinceGc >= 16 * 1024 * 1024:
    streamedSinceGc = 0
    GC_runOrc()
var openConns = 0

proc httpErr*(status: int, msg: string): ref HttpError =
  result = newException(HttpError, msg)
  result.status = status

proc reason(code: int): string =
  case code
  of 100: "Continue"
  of 101: "Switching Protocols"
  of 200: "OK"
  of 201: "Created"
  of 204: "No Content"
  of 206: "Partial Content"
  of 207: "Multi-Status"
  of 301: "Moved Permanently"
  of 304: "Not Modified"
  of 308: "Permanent Redirect"
  of 400: "Bad Request"
  of 401: "Unauthorized"
  of 403: "Forbidden"
  of 404: "Not Found"
  of 405: "Method Not Allowed"
  of 409: "Conflict"
  of 412: "Precondition Failed"
  of 413: "Payload Too Large"
  of 416: "Range Not Satisfiable"
  of 421: "Misdirected Request"
  of 423: "Locked"
  of 429: "Too Many Requests"
  of 431: "Request Header Fields Too Large"
  of 500: "Internal Server Error"
  of 501: "Not Implemented"
  of 507: "Insufficient Storage"
  else: "Status"

import std/[monotimes, sets]
proc hash(c: Conn): Hash = hash(cast[pointer](c))
var liveConns = initHashSet[Conn]()
proc nowSecMono(): int64 = getMonoTime().ticks div 1_000_000_000

proc fill(c: Conn, idleSec: int): Future[bool] {.async.} =
  ## Plain recv, NO per-read withTimeout: withTimeout parks a timer (holding the completed read's
  ## bytes) for its whole duration, which leaks ~every upload byte for up to 2 minutes.
  ## Stalled peers are handled by one sweeper (see `sweep`) using Conn.lastActive/idleLimit.
  c.idleLimit = idleSec
  var s: string
  try: s = await c.sock.recv(65536)
  except CatchableError: return false
  if s.len == 0: return false
  c.lastActive = nowSecMono()
  if c.pos > 0 and c.pos >= c.buf.len div 2:
    c.buf = c.buf[c.pos .. ^1]; c.pos = 0
  c.buf.add s
  true

proc sweep() {.async.} =
  var last = nowSecMono()
  while true:
    await sleepAsync(5000)
    let n = nowSecMono()
    if n - last > 8:
      # The loop itself was stalled (slow disk flush, heavy work). Peers did nothing wrong: give every
      # live connection a fresh idle window instead of cutting them all off.
      for c in liveConns: c.lastActive = n
      last = n
      continue
    last = n
    var stale: seq[Conn]
    for c in liveConns:
      if not c.upgraded and n - c.lastActive > c.idleLimit: stale.add c
    for c in stale:
      try: c.sock.close() except CatchableError: discard

proc readHeaderBlock(c: Conn, idleSec: int): Future[string] {.async.} =
  while true:
    let e = c.buf.find("\r\n\r\n", c.pos)
    if e >= 0:
      result = c.buf[c.pos ..< e]
      c.pos = e + 4
      return
    if c.buf.len - c.pos > MaxHeaderBytes: raise httpErr(431, "headers too large")
    if not await c.fill(idleSec): return ""

proc readLine(c: Conn): Future[string] {.async.} =
  while true:
    let e = c.buf.find("\r\n", c.pos)
    if e >= 0:
      result = c.buf[c.pos ..< e]; c.pos = e + 2; return
    if c.buf.len - c.pos > 4096: raise httpErr(400, "line too long")
    if not await c.fill(120): raise httpErr(400, "connection closed mid-body")

proc parseQuery(q: string): Table[string, string] =
  for part in q.split('&'):
    if part.len == 0: continue
    let i = part.find('=')
    if i < 0: result[urlDecode(part)] = ""
    else: result[urlDecode(part[0 ..< i])] = urlDecode(part[i+1 .. ^1])

proc parseRequest(c: Conn, head: string): Request =
  let lines = head.split("\r\n")
  let rl = lines[0].split(' ')
  if rl.len != 3 or not rl[2].startsWith("HTTP/1."): raise httpErr(400, "bad request line")
  result = Request(conn: c, meth: rl[0].toUpperAscii, target: rl[1], keepAlive: rl[2] == "HTTP/1.1")
  let q = rl[1].find('?')
  let rawPath = if q >= 0: rl[1][0 ..< q] else: rl[1]
  result.rawQuery = if q >= 0: rl[1][q+1 .. ^1] else: ""
  result.query = parseQuery(result.rawQuery)
  result.path = pathDecode(rawPath)
  if '\0' in result.path: raise httpErr(400, "bad path")
  for i in 1 ..< lines.len:
    let l = lines[i]
    let k = l.find(':')
    if k <= 0: raise httpErr(400, "bad header")
    let name = l[0 ..< k].toLowerAscii
    let val = l[k+1 .. ^1].strip()
    if name in result.headers and name in ["content-length", "host", "transfer-encoding"]:
      raise httpErr(400, "duplicate header")      # request-smuggling hygiene
    result.headers[name] = val
  result.headReq = result.meth == "HEAD"
  if "transfer-encoding" in result.headers:
    if result.headers["transfer-encoding"].toLowerAscii != "chunked" or "content-length" in result.headers:
      raise httpErr(400, "unsupported transfer-encoding")
    result.bkind = bkChunked
  elif "content-length" in result.headers:
    try: result.remaining = parseBiggestInt(result.headers["content-length"])
    except ValueError: raise httpErr(400, "bad content-length")
    if result.remaining < 0: raise httpErr(400, "bad content-length")
    result.bkind = if result.remaining > 0: bkLength else: bkNone
  else:
    result.bkind = bkNone
  result.bodyDone = result.bkind == bkNone
  let conn = result.headers.getOrDefault("connection", "").toLowerAscii
  if "close" in conn: result.keepAlive = false
  elif "keep-alive" in conn: result.keepAlive = true
  for part in result.headers.getOrDefault("cookie", "").split(';'):
    let p = part.strip(); let e = p.find('=')
    if e > 0: result.cookies[p[0 ..< e]] = p[e+1 .. ^1]

proc header*(r: Request, name: string, default = ""): string = r.headers.getOrDefault(name, default)

# ---- request body --------------------------------------------------------------------------
proc nextBodyPart*(r: Request): Future[string] {.async.} =
  ## next slice of the request body, "" once the body is complete
  if r.bodyDone: return ""
  let c = r.conn
  if r.bkind == bkLength:
    if c.pos >= c.buf.len:
      if not await c.fill(120): raise httpErr(400, "client closed during upload")
    let n = int(min(min(r.remaining, int64(c.buf.len - c.pos)), int64(ReadChunk)))
    result = c.buf[c.pos ..< c.pos + n]
    c.pos += n
    r.remaining -= n
    noteStreamed(n)
    if r.remaining == 0: r.bodyDone = true
  else:
    if r.chunkLeft == 0:
      let ln = (await c.readLine()).split(';')[0].strip()
      var sz: int64
      try: sz = parseHexInt(ln)
      except ValueError: raise httpErr(400, "bad chunk size")
      if sz == 0:
        while (await c.readLine()).len > 0: discard   # trailers
        r.bodyDone = true
        return ""
      r.chunkLeft = sz
    if c.pos >= c.buf.len:
      if not await c.fill(120): raise httpErr(400, "client closed during upload")
    let n = int(min(min(r.chunkLeft, int64(c.buf.len - c.pos)), int64(ReadChunk)))
    result = c.buf[c.pos ..< c.pos + n]
    c.pos += n
    r.chunkLeft -= n
    noteStreamed(n)
    if r.chunkLeft == 0:
      discard await c.readLine()   # CRLF after chunk data

proc readBody*(r: Request, maxBytes = 1_000_000): Future[string] {.async.} =
  var total = 0
  while true:
    let part = await r.nextBodyPart()
    if part.len == 0: break
    total += part.len
    if total > maxBytes: raise httpErr(413, "body too large")
    result.add part

proc drainBody(r: Request, limit = 4'i64 * 1024 * 1024): Future[bool] {.async.} =
  var n = 0'i64
  while not r.bodyDone:
    let p = await r.nextBodyPart()
    n += p.len
    if n > limit: return false
  true

# ---- responses -----------------------------------------------------------------------------
proc securityHeaders(r: Request): string =
  result = "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n" &
           "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Resource-Policy: same-origin\r\n"
  if not r.plain:
    result.add "Strict-Transport-Security: max-age=63072000; includeSubDomains\r\n"

proc sendHeadImpl(r: Request, code: int, headers: seq[(string, string)], contentLength: int64) {.async.} =
  var h = "HTTP/1.1 " & $code & " " & reason(code) & "\r\n"
  h.add securityHeaders(r)
  for (k, v) in headers:
    if '\r' in v or '\n' in v: continue
    h.add k & ": " & v & "\r\n"
  for c in r.setCookies: h.add "Set-Cookie: " & c & "\r\n"
  if contentLength >= 0: h.add "Content-Length: " & $contentLength & "\r\n"
  elif code notin [101, 204, 304]: h.add "Transfer-Encoding: chunked\r\n"
  if code != 101: h.add (if r.keepAlive: "Connection: keep-alive\r\n" else: "Connection: close\r\n")
  h.add "\r\n"
  r.responded = true
  await r.conn.sock.send(h)

proc sendHead*(r: Request, code: int, headers: openArray[(string, string)] = [], contentLength: int64 = -1): Future[void] =
  sendHeadImpl(r, code, @headers, contentLength)

proc respondImpl(r: Request, code: int, body: string, contentType: string, extra: seq[(string, string)]) {.async.} =
  var hs = @[("Content-Type", contentType), ("Cache-Control", "no-store")]
  for e in extra: hs.add e
  await r.sendHead(code, hs, int64(body.len))
  if not r.headReq and body.len > 0: await r.conn.sock.send(body)

proc respond*(r: Request, code: int, body: string, contentType = "text/plain; charset=utf-8",
              extra: openArray[(string, string)] = []): Future[void] =
  respondImpl(r, code, body, contentType, @extra)

proc respondJson*(r: Request, code: int, json: string) {.async.} =
  await r.respond(code, json, "application/json")

proc respondError*(r: Request, code: int, msg: string) {.async.} =
  await r.respondJson(code, "{\"error\":" & jsonEsc(msg) & "}")

proc writeBody*(r: Request, data: string, chunked: bool) {.async.} =
  if data.len == 0 or r.headReq: return
  if chunked:
    await r.conn.sock.send(toHex(data.len) & "\r\n" & data & "\r\n")
  else:
    await r.conn.sock.send(data)

proc endChunked*(r: Request) {.async.} =
  await r.conn.sock.send("0\r\n\r\n")

# ---- server loop ------------------------------------------------------------------------------
type
  Listener* = object
    bindAddr*: string
    port*: int
    ctx*: SslContext       # nil => plain HTTP listener
    admin*: bool
    name*: string

proc logErr(msg: string) = stderr.writeLine "[" & now().format("HH:mm:ss") & "] " & msg

proc serveConn(l: Listener, client: AsyncSocket, handler: Handler, onRequest: proc(r: Request)) {.async.} =
  var peer = ""
  try: peer = client.getPeerAddr()[0]
  except CatchableError: discard
  let conn = Conn(sock: client, peerIp: peer)
  if openConns >= MaxConns:
    try: client.close() except CatchableError: discard
    return
  inc openConns
  conn.lastActive = nowSecMono(); conn.idleLimit = 30
  liveConns.incl conn
  try:
    var tlsOn = l.ctx != nil
    if tlsOn:
      # Someone typed http://host:7778 (Safari does this for bare IP:port addresses). A TLS record starts with
      # 0x16; anything else is plain HTTP, which gets a redirect to https instead of a dropped connection.
      let first = await client.recv(1, {SocketFlag.Peek, SocketFlag.SafeDisconn})
      if first.len == 0: return
      if first[0] != '\x16': tlsOn = false
    if tlsOn: l.ctx.wrapConnectedSocket(client, handshakeAsServer)
    var first = true
    while true:
      var head: string
      try: head = await conn.readHeaderBlock(if first: 30 else: 120)
      except HttpError as e:
        let r = Request(conn: conn, keepAlive: false, plain: not tlsOn)
        try: await r.respondError(e.status, e.msg) except CatchableError: discard
        break
      if head.len == 0: break
      if first:
        first = false
        if tlsOn: conn.certFp = peerCertFp(client)
      var req: Request
      try:
        req = parseRequest(conn, head)
      except HttpError as e:
        let r = Request(conn: conn, keepAlive: false, plain: not tlsOn)
        try: await r.respondError(e.status, e.msg) except CatchableError: discard
        break
      req.admin = l.admin
      req.lport = l.port
      req.plain = not tlsOn
      if l.admin:
        # DNS-rebinding defence: the loopback admin panel only answers to loopback host names
        let h = req.header("host").toLowerAscii
        let hn = if h.startsWith("["): h[0 .. h.find(']')] else: h.split(':')[0]
        if hn notin ["localhost", "127.0.0.1", "[::1]"]:
          req.keepAlive = false
          await req.respondError(421, "admin panel is only reachable as localhost")
          break
      if req.header("expect").toLowerAscii == "100-continue":
        await client.send("HTTP/1.1 100 Continue\r\n\r\n")
      onRequest(req)
      try:
        await handler(req)
      except HttpError as e:
        if not req.responded: await req.respondError(e.status, e.msg)
        else: req.keepAlive = false
      except CatchableError as e:
        logErr("handler error " & req.meth & " " & req.path & ": " & e.msg)
        if not req.responded: await req.respondError(500, "internal error")
        req.keepAlive = false
      if conn.upgraded: return
      # A response was sent while the client was still uploading (rejected early, or failed part-way): read and
      # discard the rest so the browser receives the answer. Closing with unread data makes the kernel reset the
      # connection, and the browser then reports a useless "network error" instead of the real reason.
      var drained = true
      try: drained = await drainBody(req, 4 * 1024 * 1024 * 1024)
      except CatchableError: drained = false
      if not req.keepAlive or not drained: break
  except CatchableError as e:
    if "alert" notin e.msg and "closed" notin e.msg.toLowerAscii and "reset" notin e.msg.toLowerAscii:
      logErr(l.name & " conn: " & e.msg.splitLines()[0])
  finally:
    dec openConns
    liveConns.excl conn
    if not conn.upgraded:
      try: client.close() except CatchableError: discard

var sweeperStarted = false
proc serve*(l: Listener, handler: Handler, onRequest: proc(r: Request)) {.async.} =
  if not sweeperStarted: sweeperStarted = true; asyncCheck sweep()
  let s = newAsyncSocket(buffered = false)   # unbuffered: recv returns what is available
  s.setSockOpt(OptReuseAddr, true)
  s.bindAddr(Port(l.port), l.bindAddr)
  s.listen(512)
  while true:
    let c = await s.accept()
    asyncCheck serveConn(l, c, handler, onRequest)

proc cookieHeader*(name, value: string, maxAge = -1, httpOnly = true): string =
  result = name & "=" & value & "; Path=/; Secure; SameSite=Strict"
  if httpOnly: result.add "; HttpOnly"
  if maxAge >= 0: result.add "; Max-Age=" & $maxAge
