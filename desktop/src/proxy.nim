## Local WebDAV bridge on 127.0.0.1 forwarding to the Open Drive host over pinned TLS 1.3.
##   local http://localhost:PORT/OpenDrive/...  ->  host https://HOST:7778/dav/...
import std/[net, strutils, base64, tables, locks]
import trust

const
  BasePath* = "/OpenDrive"
  HopHeaders = [
    "connection", "keep-alive", "proxy-connection", "proxy-authenticate",
    "proxy-authorization", "te", "trailer", "upgrade", "host",
    "authorization", "origin", "accept-encoding", "expect"
  ]

type
  BridgeState* = object
    running*: bool
    port*: int
    host*: string
    hostPort*: int
    caPem*: string
    authHeader*: string
    status*: string
    serverSock*: Socket

var
  bridgeLock: Lock
  bridgeState: BridgeState
  bridgeThread: Thread[void]

initLock(bridgeLock)

proc getBridgeStatus*(): string =
  withLock(bridgeLock):
    result = bridgeState.status

proc getBridgePort*(): int =
  withLock(bridgeLock):
    result = bridgeState.port

proc getBridgeUrl*(): string =
  "http://localhost:" & $getBridgePort() & BasePath & "/"

proc isLocalHostHeader(h: string): bool =
  let low = h.toLowerAscii().strip()
  low == "localhost" or low.startsWith("localhost:") or
  low == "127.0.0.1" or low.startsWith("127.0.0.1:")

proc rewriteHref(xml: string): string =
  result = xml.replace("<D:href>/dav", "<D:href>" & BasePath)
  result = result.replace("<d:href>/dav", "<d:href>" & BasePath)
  result = result.replace("<href>/dav", "<href>" & BasePath)

proc sendSimple(client: Socket, status: string, headers: openArray[(string, string)], body = "") =
  var resp = "HTTP/1.1 " & status & "\r\n"
  for (k, v) in headers:
    resp.add(k & ": " & v & "\r\n")
  resp.add("Content-Length: " & $body.len & "\r\n")
  resp.add("Connection: close\r\n\r\n")
  resp.add(body)
  try:
    client.send(resp)
  except CatchableError:
    discard

proc handleRootProbe(client: Socket, meth, path: string, reqHeaders: Table[string, string]) =
  if meth == "OPTIONS":
    sendSimple(client, "200 OK", [
      ("DAV", "1, 2"),
      ("MS-Author-Via", "DAV"),
      ("Allow", "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH, LOCK, UNLOCK")
    ])
    return
  if meth == "PROPFIND" and (path == "/" or path == ""):
    let depth = if reqHeaders.getOrDefault("depth", "1") == "0": 0 else: 1
    let rootEntry = "<D:response><D:href>/</D:href><D:propstat><D:prop><D:displayname></D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
    let shareEntry = "<D:response><D:href>" & BasePath & "/</D:href><D:propstat><D:prop><D:displayname>OpenDrive</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
    let body = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">" &
               rootEntry & (if depth != 0: shareEntry else: "") & "</D:multistatus>"
    sendSimple(client, "207 Multi-Status", [("Content-Type", "application/xml; charset=utf-8")], body)
    return
  sendSimple(client, "404 Not Found", [])

proc handleClient(client: Socket, host: string, hostPort: int, caPem, authHeader: string) =
  defer:
    try: client.close()
    except CatchableError: discard

  var reqLine = ""
  try:
    reqLine = client.recvLine(timeout = 30000)
  except CatchableError:
    return
  let parts = reqLine.strip().splitWhitespace()
  if parts.len < 2:
    return
  let meth = parts[0]
  let rawPath = parts[1]

  var reqHeaders = initTable[string, string]()
  while true:
    var line = ""
    try:
      line = client.recvLine(timeout = 30000)
    except CatchableError:
      return
    let s = line.strip()
    if s.len == 0: break
    let colon = s.find(':')
    if colon > 0:
      let k = s[0 ..< colon].strip().toLowerAscii()
      let v = s[colon+1 .. ^1].strip()
      reqHeaders[k] = v

  # Security checks: refuse non-local Host and browser-initiated cross-origin requests
  if not isLocalHostHeader(reqHeaders.getOrDefault("host", "")):
    sendSimple(client, "403 Forbidden", [], "forbidden")
    return
  let secFetch = reqHeaders.getOrDefault("sec-fetch-site", "")
  if reqHeaders.hasKey("origin") or (secFetch.len > 0 and secFetch != "none"):
    sendSimple(client, "403 Forbidden", [], "forbidden")
    return

  if rawPath != BasePath and not rawPath.startsWith(BasePath & "/") and not rawPath.startsWith(BasePath & "?"):
    handleRootProbe(client, meth, rawPath, reqHeaders)
    return

  # Read request body if Content-Length is present
  var reqBody = ""
  let clStr = reqHeaders.getOrDefault("content-length", "0")
  var cl = 0
  try: cl = parseInt(clStr)
  except ValueError: cl = 0
  if cl > 0:
    reqBody = newString(cl)
    var got = 0
    while got < cl:
      let n = client.recv(addr reqBody[got], cl - got, timeout = 60000)
      if n <= 0: break
      got += n
    reqBody.setLen(got)

  # Forward to host over pinned TLS 1.3
  let upPath = "/dav" & rawPath[BasePath.len .. ^1]
  let hostHdr = if hostPort == 443: host else: host & ":" & $hostPort
  var upReq = meth & " " & upPath & " HTTP/1.1\r\n"
  upReq.add("Host: " & hostHdr & "\r\n")
  upReq.add("Authorization: " & authHeader & "\r\n")
  upReq.add("Accept-Encoding: identity\r\n")
  upReq.add("Connection: close\r\n")
  for k, v in reqHeaders:
    if k in HopHeaders: continue
    if k == "destination":
      let idx = v.find(BasePath)
      if idx >= 0:
        upReq.add("Destination: https://" & hostHdr & "/dav" & v[idx + BasePath.len .. ^1] & "\r\n")
      continue
    upReq.add(k & ": " & v & "\r\n")
  upReq.add("\r\n")

  let up = newSocket()
  defer:
    try: up.close()
    except CatchableError: discard
  try:
    let ctx = newPinnedContext(caPem)
    ctx.wrapSocket(up)
    up.connect(host, Port(hostPort), timeout = 10000)
    up.send(upReq)
    if reqBody.len > 0:
      up.send(reqBody)

    # Read upstream response
    var upRaw = ""
    var buf = newString(16384)
    while true:
      let n = up.recv(addr buf[0], buf.len, timeout = 60000)
      if n <= 0: break
      upRaw.add(buf[0 ..< n])

    let sep = upRaw.find("\r\n\r\n")
    if sep < 0:
      sendSimple(client, "502 Bad Gateway", [], "Open Drive host unreachable")
      return
    let headLines = upRaw[0 ..< sep].split("\r\n")
    var body = upRaw[sep + 4 .. ^1]
    let statusLine = if headLines.len > 0: headLines[0] else: "HTTP/1.1 502 Bad Gateway"
    let statusParts = statusLine.splitWhitespace()
    let statusCode = if statusParts.len >= 2: statusParts[1] else: "502"

    withLock(bridgeLock):
      bridgeState.status = if statusCode == "401": "auth" else: "online"

    if statusCode == "401":
      sendSimple(client, "403 Forbidden", [])
      return

    var outHeaders: seq[(string, string)] = @[]
    var isXml = false
    for i in 1 ..< headLines.len:
      let colon = headLines[i].find(':')
      if colon <= 0: continue
      let k = headLines[i][0 ..< colon].strip()
      let kl = k.toLowerAscii()
      var v = headLines[i][colon+1 .. ^1].strip()
      if kl in ["connection", "keep-alive", "transfer-encoding", "www-authenticate", "content-length"]:
        continue
      if kl == "content-type" and "xml" in v.toLowerAscii():
        isXml = true
      if kl == "location":
        let davIdx = v.find("/dav")
        if davIdx >= 0:
          v = BasePath & v[davIdx + 4 .. ^1]
      outHeaders.add((k, v))

    if isXml and statusCode != "204":
      body = rewriteHref(body)

    let statusText = if statusLine.startsWith("HTTP/"): statusLine[statusLine.find(' ') + 1 .. ^1] else: statusCode
    sendSimple(client, statusText, outHeaders, body)
  except CatchableError:
    withLock(bridgeLock):
      bridgeState.status = "offline"
    sendSimple(client, "502 Bad Gateway", [("Content-Type", "text/plain")], "Open Drive host unreachable")

proc bridgeLoop() {.thread.} =
  {.cast(gcsafe).}:
    while true:
      var srv: Socket
      var host, caPem, authHeader: string
      var hostPort: int
      var running: bool
      withLock(bridgeLock):
        running = bridgeState.running
        srv = bridgeState.serverSock
        host = bridgeState.host
        hostPort = bridgeState.hostPort
        caPem = bridgeState.caPem
        authHeader = bridgeState.authHeader
      if not running or srv == nil:
        break
      var client: Socket
      try:
        srv.accept(client)
        if client != nil:
          handleClient(client, host, hostPort, caPem, authHeader)
      except CatchableError:
        withLock(bridgeLock):
          if not bridgeState.running: break

proc startBridge*(address, caPem, email, secret: string, preferredPort = 0): int =
  let (host, hostPort) = splitAddr(address)
  let srv = newSocket()
  srv.setSockOpt(OptReuseAddr, true)
  try:
    srv.bindAddr(Port(preferredPort), "127.0.0.1")
  except CatchableError:
    srv.bindAddr(Port(0), "127.0.0.1")
  srv.listen()
  let (_, actualPort) = srv.getLocalAddr()

  withLock(bridgeLock):
    bridgeState.running = true
    bridgeState.port = int(actualPort)
    bridgeState.host = host
    bridgeState.hostPort = hostPort
    bridgeState.caPem = caPem
    bridgeState.authHeader = "Basic " & encode(email & ":" & secret)
    bridgeState.status = "online"
    bridgeState.serverSock = srv

  createThread(bridgeThread, bridgeLoop)
  int(actualPort)

proc stopBridge*() =
  var srv: Socket = nil
  withLock(bridgeLock):
    bridgeState.running = false
    srv = bridgeState.serverSock
    bridgeState.serverSock = nil
  if srv != nil:
    try: srv.close()
    except CatchableError: discard
