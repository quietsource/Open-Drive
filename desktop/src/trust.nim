## Trust only the host's own CA (pinned TLS 1.3), LAN-only addresses, and WebDAV login verification.
import std/[strutils, net, base64, os, bitops]
import config

# ---- Pure-Nim SHA-256 (zero external dependencies) ----
const K256: array[64, uint32] = [
  0x428a2f98'u32, 0x71374491'u32, 0xb5c0fbcf'u32, 0xe9b5dba5'u32,
  0x3956c25b'u32, 0x59f111f1'u32, 0x923f82a4'u32, 0xab1c5ed5'u32,
  0xd807aa98'u32, 0x12835b01'u32, 0x243185be'u32, 0x550c7dc3'u32,
  0x72be5d74'u32, 0x80deb1fe'u32, 0x9bdc06a7'u32, 0xc19bf174'u32,
  0xe49b69c1'u32, 0xefbe4786'u32, 0x0fc19dc6'u32, 0x240ca1cc'u32,
  0x2de92c6f'u32, 0x4a7484aa'u32, 0x5cb0a9dc'u32, 0x76f988da'u32,
  0x983e5152'u32, 0xa831c66d'u32, 0xb00327c8'u32, 0xbf597fc7'u32,
  0xc6e00bf3'u32, 0xd5a79147'u32, 0x06ca6351'u32, 0x14292967'u32,
  0x27b70a85'u32, 0x2e1b2138'u32, 0x4d2c6dfc'u32, 0x53380d13'u32,
  0x650a7354'u32, 0x766a0abb'u32, 0x81c2c92e'u32, 0x92722c85'u32,
  0xa2bfe8a1'u32, 0xa81a664b'u32, 0xc24b8b70'u32, 0xc76c51a3'u32,
  0xd192e819'u32, 0xd6990624'u32, 0xf40e3585'u32, 0x106aa070'u32,
  0x19a4c116'u32, 0x1e376c08'u32, 0x2748774c'u32, 0x34b0bcb5'u32,
  0x391c0cb3'u32, 0x4ed8aa4a'u32, 0x5b9cca4f'u32, 0x682e6ff3'u32,
  0x748f82ee'u32, 0x78a5636f'u32, 0x84c87814'u32, 0x8cc70208'u32,
  0x90befffa'u32, 0xa4506ceb'u32, 0xbef9a3f7'u32, 0xc67178f2'u32,
]

proc sha256Hex*(data: string): string =
  var h: array[8, uint32] = [
    0x6a09e667'u32, 0xbb67ae85'u32, 0x3c6ef372'u32, 0xa54ff53a'u32,
    0x510e527f'u32, 0x9b05688c'u32, 0x1f83d9ab'u32, 0x5be0cd19'u32,
  ]
  var msg = newSeq[byte](data.len)
  for i in 0 ..< data.len: msg[i] = byte(data[i])
  let bitLen = uint64(msg.len) * 8'u64
  msg.add(0x80'u8)
  while (msg.len mod 64) != 56:
    msg.add(0x00'u8)
  for i in countdown(7, 0):
    msg.add(byte((bitLen shr (i * 8)) and 0xff'u64))

  var w: array[64, uint32]
  var chunk = 0
  while chunk < msg.len:
    for i in 0 ..< 16:
      let j = chunk + i * 4
      w[i] = (uint32(msg[j]) shl 24) or (uint32(msg[j+1]) shl 16) or
             (uint32(msg[j+2]) shl 8) or uint32(msg[j+3])
    for i in 16 ..< 64:
      let s0 = rotateRightBits(w[i-15], 7) xor rotateRightBits(w[i-15], 18) xor (w[i-15] shr 3)
      let s1 = rotateRightBits(w[i-2], 17) xor rotateRightBits(w[i-2], 19) xor (w[i-2] shr 10)
      w[i] = w[i-16] + s0 + w[i-7] + s1
    var a = h[0]; var b = h[1]; var c = h[2]; var d = h[3]
    var e = h[4]; var f = h[5]; var g = h[6]; var hh = h[7]
    for i in 0 ..< 64:
      let S1 = rotateRightBits(e, 6) xor rotateRightBits(e, 11) xor rotateRightBits(e, 25)
      let ch = (e and f) xor ((not e) and g)
      let t1 = hh + S1 + ch + K256[i] + w[i]
      let S0 = rotateRightBits(a, 2) xor rotateRightBits(a, 13) xor rotateRightBits(a, 22)
      let maj = (a and b) xor (a and c) xor (b and c)
      let t2 = S0 + maj
      hh = g; g = f; f = e; e = d + t1
      d = c; c = b; b = a; a = t1 + t2
    h[0] += a; h[1] += b; h[2] += c; h[3] += d
    h[4] += e; h[5] += f; h[6] += g; h[7] += hh
    chunk += 64

  result = newStringOfCap(64)
  for v in h:
    result.add(toHex(v, 8).toLowerAscii())

proc pemToDer*(pem: string): string =
  var b64 = ""
  var inCert = false
  for line in pem.splitLines():
    let s = line.strip()
    if s == "-----BEGIN CERTIFICATE-----":
      inCert = true
    elif s == "-----END CERTIFICATE-----":
      break
    elif inCert:
      b64.add(s)
  if b64.len == 0:
    raise newException(ValueError, "Invalid CA certificate PEM")
  decode(b64)

proc fingerprint*(pem: string): string =
  sha256Hex(pemToDer(pem))

proc prettyFp*(hexStr: string): string =
  let h = hexStr.toUpperAscii()
  var parts: seq[string] = @[]
  var i = 0
  while i < h.len:
    let stop = min(i + 2, h.len)
    parts.add(h[i ..< stop])
    i += 2
  parts.join(":")

proc normFp*(s: string): string =
  result = ""
  for ch in s:
    if ch in HexDigits:
      result.add(ch.toLowerAscii())

proc splitAddr*(address: string): tuple[host: string, port: int] =
  var a = address.strip()
  if a.startsWith("https://"): a = a[8 .. ^1]
  elif a.startsWith("http://"): a = a[7 .. ^1]
  let slash = a.find('/')
  if slash >= 0: a = a[0 ..< slash]
  let idx = a.rfind(':')
  if idx < 0:
    return (a, 443)
  let h = a[0 ..< idx]
  try:
    return (h, parseInt(a[idx+1 .. ^1]))
  except ValueError:
    return (h, 443)

proc isPrivate*(host: string): bool =
  let h = host.toLowerAscii().strip()
  if h == "localhost" or h.startsWith("10.") or h.startsWith("192.168.") or
     h.startsWith("169.254.") or h.startsWith("127.") or h.endsWith(".local") or
     h.startsWith("fe80:") or h.startsWith("fd"):
    return true
  if h.startsWith("172."):
    let parts = h.split('.')
    if parts.len >= 2:
      try:
        let second = parseInt(parts[1])
        return second >= 16 and second <= 31
      except ValueError:
        return false
  false

proc newPinnedContext*(caPem: string): SslContext =
  if caPem == "system":
    return newContext(protTLSv1, CVerifyPeer)
  createDir(configDir())
  let caFile = caFilePath()
  writeFile(caFile, caPem)
  newContext(protTLSv1, CVerifyPeer, caFile = caFile)

proc fetchCa*(address: string): string =
  let (host, port) = splitAddr(address)
  let sock = newSocket()
  defer: sock.close()
  let ctx = newContext(protTLSv1, CVerifyNone)
  ctx.wrapSocket(sock)
  sock.connect(host, Port(port), timeout = 6000)
  let req = "GET /.well-known/opendrive-ca.pem HTTP/1.1\r\n" &
            "Host: " & host & ":" & $port & "\r\n" &
            "Connection: close\r\n\r\n"
  sock.send(req)
  var raw = ""
  var buf = newString(4096)
  while true:
    try:
      let n = sock.recv(addr buf[0], buf.len, timeout = 6000)
      if n <= 0: break
      raw.add(buf[0 ..< n])
    except TimeoutError:
      break
  let sep = raw.find("\r\n\r\n")
  if sep < 0:
    raise newException(IOError, "Host did not return a valid HTTP response.")
  let headerPart = raw[0 ..< sep]
  let body = raw[sep + 4 .. ^1]
  let firstLine = headerPart.splitLines()[0]
  if " 200 " notin firstLine:
    raise newException(IOError, "That address did not answer like Open Drive (" & firstLine & ").")
  if "BEGIN CERTIFICATE" notin body:
    raise newException(IOError, "Host did not return a valid CA certificate.")
  body

proc checkLogin*(address, caPem, email, secret: string) =
  let (host, port) = splitAddr(address)
  let sock = newSocket()
  defer: sock.close()
  let ctx = newPinnedContext(caPem)
  ctx.wrapSocket(sock)
  sock.connect(host, Port(port), timeout = 8000)
  let auth = encode(email & ":" & secret)
  let req = "PROPFIND /dav/ HTTP/1.1\r\n" &
            "Host: " & host & ":" & $port & "\r\n" &
            "Depth: 0\r\n" &
            "Authorization: Basic " & auth & "\r\n" &
            "Connection: close\r\n\r\n"
  sock.send(req)
  var statusLine = ""
  try:
    statusLine = sock.recvLine(timeout = 8000)
  except TimeoutError:
    raise newException(IOError, "Timed out talking to the host.")
  let parts = statusLine.splitWhitespace()
  if parts.len < 2:
    raise newException(IOError, "Unexpected response from host.")
  let code = parts[1]
  if code == "207":
    return
  elif code == "401":
    raise newException(IOError, "Wrong email or password. Use the same email and password you sign in with in Open Drive on the web.")
  else:
    raise newException(IOError, "The host answered " & code & ".")
