## RFC 6455 server side: handshake, text/binary frames, ping/pong, close.
import std/[asyncdispatch, asyncnet, strutils, base64, sha1]
import http

const Guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

type WebSocket* = ref object
  sock*: AsyncSocket
  open*: bool
  outq: seq[string]
  pumping: bool

proc acceptKey(k: string): string =
  var raw = ""
  let d = secureHash(k & Guid)
  for b in Sha1Digest(d): raw.add chr(int(b))
  base64.encode(raw)

proc frame(opcode: int, payload: string): string =
  result.add chr(0x80 or opcode)
  if payload.len < 126: result.add chr(payload.len)
  elif payload.len < 65536:
    result.add chr(126); result.add chr(payload.len shr 8); result.add chr(payload.len and 255)
  else:
    result.add chr(127)
    for i in countdown(7, 0): result.add chr((payload.len shr (8 * i)) and 255)
  result.add payload

proc pump(ws: WebSocket) {.async.} =
  if ws.pumping: return
  ws.pumping = true
  try:
    while ws.outq.len > 0 and ws.open:
      let f = ws.outq[0]; ws.outq.delete(0)
      await ws.sock.send(f)
  except CatchableError: ws.open = false
  ws.pumping = false

proc sendText*(ws: WebSocket, s: string) =
  if not ws.open: return
  if ws.outq.len > 1000: ws.open = false; return    # slow consumer: drop it
  ws.outq.add frame(1, s)
  asyncCheck ws.pump()

proc upgrade*(r: Request): Future[WebSocket] {.async.} =
  let key = r.header("sec-websocket-key")
  if r.header("upgrade").toLowerAscii != "websocket" or key.len == 0 or r.header("sec-websocket-version") != "13":
    raise httpErr(400, "websocket upgrade required")
  await r.sendHead(101, [("Upgrade", "websocket"), ("Connection", "Upgrade"),
                         ("Sec-WebSocket-Accept", acceptKey(key))])
  r.conn.upgraded = true
  WebSocket(sock: r.conn.sock, open: true)

proc recvExact(s: AsyncSocket, n: int): Future[string] {.async.} =
  while result.len < n:
    let p = await s.recv(n - result.len)
    if p.len == 0: raise newException(IOError, "closed")
    result.add p

proc readLoop*(ws: WebSocket, onText: proc(s: string)) {.async.} =
  ## returns when the peer closes. Client frames must be masked (RFC 6455 5.1).
  try:
    while ws.open:
      let h = await recvExact(ws.sock, 2)
      let fin = (ord(h[0]) and 0x80) != 0
      let op = ord(h[0]) and 0x0f
      let masked = (ord(h[1]) and 0x80) != 0
      var len = ord(h[1]) and 0x7f
      if len == 126:
        let e = await recvExact(ws.sock, 2); len = (ord(e[0]) shl 8) or ord(e[1])
      elif len == 127:
        let e = await recvExact(ws.sock, 8); len = 0
        for i in 0 .. 7: len = (len shl 8) or ord(e[i])
      if not masked or len > 1_000_000 or not fin: break
      let mask = await recvExact(ws.sock, 4)
      var data = await recvExact(ws.sock, len)
      for i in 0 ..< data.len: data[i] = chr(ord(data[i]) xor ord(mask[i and 3]))
      case op
      of 1: onText(data)
      of 8: break
      of 9: ws.outq.add frame(10, data); asyncCheck ws.pump()
      else: discard
  except CatchableError: discard
  ws.open = false
  try: ws.sock.close() except CatchableError: discard
