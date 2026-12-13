## Local bridge on 127.0.0.1 forwarding to the Open Drive host over pinned TLS 1.3:
##   1) WebDAV drive share:  http://localhost:PORT/OpenDrive/...  ->  https://HOST:7778/dav/...
##   2) Full Open Drive UI:  http://localhost:PORT/...            ->  https://HOST:7778/...
## Because the bridge terminates the pinned TLS 1.3 connection to the host's self-signed CA,
## the Nim-WebUI window loads the full Open Drive interface cleanly with zero browser cert warnings.
import std/[net, strutils, base64, tables, locks, selectors]
import trust

const
  BasePath* = "/OpenDrive"
  DavHopHeaders = [
    "connection", "keep-alive", "proxy-connection", "proxy-authenticate",
    "proxy-authorization", "te", "trailer", "upgrade", "host",
    "authorization", "origin", "accept-encoding", "expect"
  ]
  WebHopHeaders = [
    "connection", "keep-alive", "proxy-connection", "proxy-authenticate",
    "proxy-authorization", "te", "trailer", "host", "accept-encoding", "expect"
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

proc getWebUrl*(): string =
  "http://127.0.0.1:" & $getBridgePort() & "/"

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

proc handleDavRootProbe(client: Socket, meth, path: string, reqHeaders: Table[string, string]) =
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

proc tunnelBidirectional(a, b: Socket) =
  ## Bidirectional raw tunnel for WebSocket (101 Switching Protocols) connections.
  var buf = newString(8192)
  while true:
    var progressed = false
    try:
      let n = a.recv(addr buf[0], buf.len, timeout = 25)
      if n > 0:
        b.send(buf[0 ..< n])
        progressed = true
      elif n == 0:
        break
    except TimeoutError:
      discard
    except CatchableError:
      break

    try:
      let n = b.recv(addr buf[0], buf.len, timeout = 25)
      if n > 0:
        a.send(buf[0 ..< n])
        progressed = true
      elif n == 0:
        break
    except TimeoutError:
      discard
    except CatchableError:
      break
    if not progressed:
      continue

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

  if not isLocalHostHeader(reqHeaders.getOrDefault("host", "")):
    sendSimple(client, "403 Forbidden", [], "forbidden")
    return

  let isDavPath = rawPath == BasePath or rawPath.startsWith(BasePath & "/") or rawPath.startsWith(BasePath & "?")
  let isDavRootProbe = (rawPath == "/" or rawPath == "") and (meth == "PROPFIND" or meth == "OPTIONS")

  if isDavPath:
    let secFetch = reqHeaders.getOrDefault("sec-fetch-site", "")
    if reqHeaders.hasKey("origin") or (secFetch.len > 0 and secFetch != "none"):
      sendSimple(client, "403 Forbidden", [], "forbidden")
      return
  elif isDavRootProbe:
    handleDavRootProbe(client, meth, rawPath, reqHeaders)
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

  let isWs = reqHeaders.getOrDefault("upgrade", "").toLowerAscii() == "websocket"
  let upPath = if isDavPath: "/dav" & rawPath[BasePath.len .. ^1] else: rawPath
  let hostHdr = if hostPort == 443: host else: host & ":" & $hostPort

  var upReq = meth & " " & upPath & " HTTP/1.1\r\n"
  upReq.add("Host: " & hostHdr & "\r\n")
  if isDavPath:
    upReq.add("Authorization: " & authHeader & "\r\n")
  upReq.add("Accept-Encoding: identity\r\n")
  if isWs:
    upReq.add("Connection: Upgrade\r\n")
  else:
    upReq.add("Connection: close\r\n")

  for k, v in reqHeaders:
    if isDavPath:
      if k in DavHopHeaders: continue
      if k == "destination":
        let idx = v.find(BasePath)
        if idx >= 0:
          upReq.add("Destination: https://" & hostHdr & "/dav" & v[idx + BasePath.len .. ^1] & "\r\n")
        continue
      upReq.add(k & ": " & v & "\r\n")
    else:
      if k in WebHopHeaders: continue
      if k == "origin":
        upReq.add("Origin: https://" & hostHdr & "\r\n")
        continue
      if k == "referer":
        let r = v.replace("http://127.0.0.1:" & $getBridgePort(), "https://" & hostHdr)
                 .replace("http://localhost:" & $getBridgePort(), "https://" & hostHdr)
        upReq.add("Referer: " & r & "\r\n")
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

    # Read upstream response headers first
    var upRaw = ""
    var buf = newString(262144)
    var sep = -1
    while sep < 0:
      let n = up.recv(addr buf[0], buf.len, timeout = 60000)
      if n <= 0: break
      upRaw.add(buf[0 ..< n])
      sep = upRaw.find("\r\n\r\n")

    if sep < 0:
      sendSimple(client, "502 Bad Gateway", [], "Open Drive host unreachable")
      return

    let headRaw = upRaw[0 ..< sep]
    var body = upRaw[sep + 4 .. ^1]
    let headLines = headRaw.split("\r\n")
    let statusLine = if headLines.len > 0: headLines[0] else: "HTTP/1.1 502 Bad Gateway"
    let statusParts = statusLine.splitWhitespace()
    let statusCode = if statusParts.len >= 2: statusParts[1] else: "502"

    # WebSocket upgrade: forward 101 headers and tunnel bidirectionally
    if isWs and statusCode == "101":
      client.send(headRaw & "\r\n\r\n")
      if body.len > 0: client.send(body)
      tunnelBidirectional(client, up)
      return

    # Read remaining upstream body until EOF (Connection: close)
    while true:
      let n = up.recv(addr buf[0], buf.len, timeout = 60000)
      if n <= 0: break
      body.add(buf[0 ..< n])

    withLock(bridgeLock):
      bridgeState.status = if isDavPath and statusCode == "401": "auth" else: "online"

    if isDavPath and statusCode == "401":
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
      if kl in ["connection", "keep-alive", "transfer-encoding", "content-length"]:
        continue
      if isDavPath and kl == "www-authenticate":
        continue
      if kl == "content-type" and "xml" in v.toLowerAscii():
        isXml = true
      if kl == "location":
        if isDavPath:
          let davIdx = v.find("/dav")
          if davIdx >= 0:
            v = BasePath & v[davIdx + 4 .. ^1]
        else:
          v = v.replace("https://" & hostHdr, "http://127.0.0.1:" & $getBridgePort())
      if not isDavPath and kl == "set-cookie":
        # Strip Secure attribute so cookies work on http://127.0.0.1
        v = v.replace("; Secure", "").replace("; secure", "")
      outHeaders.add((k, v))

    if isDavPath and isXml and statusCode != "204":
      body = rewriteHref(body)

    let statusText = if statusLine.startsWith("HTTP/"): statusLine[statusLine.find(' ') + 1 .. ^1] else: statusCode
    sendSimple(client, statusText, outHeaders, body)
  except CatchableError:
    withLock(bridgeLock):
      bridgeState.status = "offline"
    sendSimple(client, "502 Bad Gateway", [("Content-Type", "text/plain")], "Open Drive host unreachable")

type
  ClientJob = object
    client: Socket
    host: string
    hostPort: int
    caPem: string
    authHeader: string

proc clientWorker(job: ClientJob) {.thread.} =
  {.cast(gcsafe).}:
    handleClient(job.client, job.host, job.hostPort, job.caPem, job.authHeader)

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
          var t: Thread[ClientJob]
          createThread(t, clientWorker, ClientJob(
            client: client, host: host, hostPort: hostPort,
            caPem: caPem, authHeader: authHeader
          ))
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
