## Blocking HTTPS/1.1 client with keep-alive, pinned CA, optional device certificate and bearer
## tokens (with automatic refresh-token rotation).
import std/[net, strutils, tables, json, os, posix]
import ../odcore/[tlsutil, util]

type
  Resp* = object
    status*: int
    headers*: Table[string, string]
    body*: string
  Client* = ref object
    host*: string
    port*: int
    ctx*: SslContext
    sock: Socket
    buf: string
    access*, refresh*: string
    onTokens*: proc(access, refresh: string)
  HttpFail* = object of CatchableError
    status*: int

proc close*(c: Client) =
  if c.sock != nil:
    try: c.sock.close() except CatchableError: discard
    c.sock = nil
  c.buf = ""

proc connect(c: Client) =
  c.close()
  c.sock = newSocket(buffered = false)
  c.sock.connect(c.host, Port(c.port), timeout = 15000)
  # Nim's timeout recv() loops until `size` bytes arrive, so use a kernel receive timeout and
  # single-shot reads instead.
  var tv = Timeval(tv_sec: posix.Time(60), tv_usec: 0)
  discard setsockopt(c.sock.getFd(), SOL_SOCKET, SO_RCVTIMEO, addr tv, SockLen(sizeof(tv)))
  c.ctx.wrapConnectedSocket(c.sock, handshakeAsClient, c.host)

proc fill(c: Client): bool =
  var tmp = newString(65536)
  let n = c.sock.recv(addr tmp[0], 65536)       # one SSL_read: returns whatever has arrived
  if n <= 0: return false
  tmp.setLen n
  c.buf.add tmp
  true

proc readLine(c: Client): string =
  while true:
    let e = c.buf.find("\r\n")
    if e >= 0:
      result = c.buf[0 ..< e]; c.buf = c.buf[e+2 .. ^1]; return
    if not c.fill(): raise newException(IOError, "connection closed")

proc readN(c: Client, n: int): string =
  while c.buf.len < n:
    if not c.fill(): raise newException(IOError, "connection closed")
  result = c.buf[0 ..< n]; c.buf = c.buf[n .. ^1]

proc once(c: Client, meth, path: string, body: string, headers: seq[(string, string)]): Resp =
  if c.sock == nil: c.connect()
  var h = meth & " " & path & " HTTP/1.1\r\nHost: " & c.host & ":" & $c.port & "\r\n"
  for (k, v) in headers: h.add k & ": " & v & "\r\n"
  if c.access.len > 0: h.add "Authorization: Bearer " & c.access & "\r\n"
  if body.len > 0 or meth in ["PUT", "POST", "PATCH"]: h.add "Content-Length: " & $body.len & "\r\n"
  h.add "\r\n"
  c.sock.send(h)
  if body.len > 0: c.sock.send(body)
  let sl = c.readLine().split(' ', maxsplit = 2)
  result.status = parseInt(sl[1])
  while true:
    let l = c.readLine()
    if l.len == 0: break
    let i = l.find(':')
    result.headers[l[0 ..< i].toLowerAscii] = l[i+1 .. ^1].strip()
  if meth == "HEAD" or result.status in [204, 304] or result.status < 200: return
  if result.headers.getOrDefault("transfer-encoding").toLowerAscii == "chunked":
    while true:
      let n = parseHexInt(c.readLine().split(';')[0])
      if n == 0: discard c.readLine(); break
      result.body.add c.readN(n); discard c.readLine()
  elif "content-length" in result.headers:
    result.body = c.readN(parseInt(result.headers["content-length"]))
  if result.headers.getOrDefault("connection").toLowerAscii == "close": c.close()

proc peerCertFpSyncOf*(c: Client): string = peerCertFpSync(c.sock)

proc doRefresh(c: Client): bool =
  if c.refresh.len == 0: return false
  let saved = c.access; c.access = ""
  try:
    let r = c.once("POST", "/api/v1/auth/refresh", $(%*{"refresh_token": c.refresh}), @[("Content-Type", "application/json")])
    if r.status != 200: c.access = saved; return false
    let j = parseJson(r.body)
    c.access = j["access_token"].getStr(); c.refresh = j["refresh_token"].getStr()
    if c.onTokens != nil: c.onTokens(c.access, c.refresh)
    true
  except CatchableError: c.access = saved; false

proc request*(c: Client, meth, path: string, body = "", headers: seq[(string, string)] = @[]): Resp =
  for attempt in 0 .. 2:
    try:
      result = c.once(meth, path, body, headers)
      if result.status == 401 and attempt == 0 and c.doRefresh(): continue
      return
    except OSError, IOError, TimeoutError, SslError:
      c.close()
      if attempt == 2: raise
      sleep(300 * (attempt + 1))

proc jsonReq*(c: Client, meth, path: string, j: JsonNode = nil, headers: seq[(string, string)] = @[]): (int, JsonNode) =
  var hs = headers
  hs.add ("Content-Type", "application/json")
  let r = c.request(meth, path, (if j == nil: "" else: $j), hs)
  var body: JsonNode
  try: body = if r.body.len > 0: parseJson(r.body) else: newJObject()
  except CatchableError: body = %*{"error": r.body[0 ..< min(200, r.body.len)]}
  (r.status, body)

proc encodePath*(p: string): string = urlEncodePath(p)
