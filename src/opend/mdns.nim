## Minimal mDNS / DNS-SD responder advertising _opendrive._tcp.
## Published data is public by design: instance name, port, CA fingerprint. Nothing else.
import std/[asyncdispatch, asyncnet, nativesockets, net, strutils, posix, osproc]
import ../odcore/[netif]

const MdnsAddr = "224.0.0.251"
const MdnsPort = 5353
const Service = "_opendrive._tcp.local"

type Mdns* = ref object
  instance*, host*, fp*: string
  port*: int
  sock: AsyncSocket

proc labels(name: string): string =
  for l in name.split('.'):
    if l.len == 0: continue
    result.add chr(min(l.len, 63)); result.add l[0 ..< min(l.len, 63)]
  result.add '\0'

proc u16(v: int): string = $chr((v shr 8) and 255) & $chr(v and 255)
proc u32(v: int): string = u16((v shr 16) and 0xffff) & u16(v and 0xffff)

proc rr(name: string, typ: int, ttl: int, data: string, flush = true): string =
  labels(name) & u16(typ) & u16(if flush: 0x8001 else: 1) & u32(ttl) & u16(data.len) & data

proc announcement*(m: Mdns, ips: seq[string]): string =
  let inst = m.instance & "." & Service
  var answers: seq[string]
  answers.add rr(Service, 12, 4500, labels(inst), flush = false)
  answers.add rr(inst, 33, 120, u16(0) & u16(0) & u16(m.port) & labels(m.host & ".local"))
  var txt = ""
  for kv in ["name=" & m.instance, "port=" & $m.port, "fp=" & m.fp]:
    txt.add chr(kv.len) & kv
  answers.add rr(inst, 16, 4500, txt)
  for ip in ips:
    let p = ip.split('.')
    if p.len == 4:
      answers.add rr(m.host & ".local", 1, 120, $chr(parseInt(p[0])) & $chr(parseInt(p[1])) & $chr(parseInt(p[2])) & $chr(parseInt(p[3])))
  result = u16(0) & u16(0x8400) & u16(0) & u16(answers.len) & u16(0) & u16(0)
  for a in answers: result.add a

proc parseQuestions(pkt: string): seq[(string, int)] =
  if pkt.len < 12 or (ord(pkt[2]) and 0x80) != 0: return     # ignore responses
  let qd = (ord(pkt[4]) shl 8) or ord(pkt[5])
  var i = 12
  for _ in 0 ..< qd:
    var name = ""
    var jumped = false
    var j = i
    while j < pkt.len:
      let l = ord(pkt[j])
      if l == 0: inc j; break
      if (l and 0xc0) == 0xc0: j += 2; jumped = true; break
      if j + 1 + l > pkt.len: return
      name.add pkt[j+1 ..< j+1+l] & "."
      j += 1 + l
    i = j
    if i + 4 > pkt.len: return
    let typ = (ord(pkt[i]) shl 8) or ord(pkt[i+1])
    i += 4
    result.add (name.strip(chars = {'.'}).toLowerAscii, typ)

proc send(m: Mdns, ips: seq[string]) {.async.} =
  try: await m.sock.sendTo(MdnsAddr, Port(MdnsPort), m.announcement(ips))
  except CatchableError: discard

proc startInner(m: Mdns, currentIps: proc(): seq[string]) {.async.} =
  m.sock = newAsyncSocket(Domain.AF_INET, SockType.SOCK_DGRAM, Protocol.IPPROTO_UDP, buffered = false)
  let fd = m.sock.getFd()
  var one: cint = 1
  discard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, addr one, SockLen(sizeof(one)))
  when defined(macosx) or defined(bsd): discard setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, addr one, SockLen(sizeof(one)))
  else: discard setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, addr one, SockLen(sizeof(one)))
  m.sock.bindAddr(Port(MdnsPort))
  type IpMreq = object
    multiaddr: InAddr
    iface: InAddr
  proc join(ip: string) =
    var mr: IpMreq
    mr.multiaddr.s_addr = inet_addr(MdnsAddr)
    mr.iface.s_addr = inet_addr(ip)
    discard setsockopt(fd, IPPROTO_IP.cint, (when defined(macosx): 12.cint else: 35.cint), addr mr, SockLen(sizeof(mr)))
  var tick = 0
  for ip in currentIps(): join(ip)
  await m.send(currentIps())
  proc announceLoop() {.async.} =
    while true:
      await sleepAsync(60_000)
      for ip in currentIps(): join(ip)
      await m.send(currentIps())
  asyncCheck announceLoop()
  while true:
    let (data, _, _) = await m.sock.recvFrom(1500)
    for (name, typ) in parseQuestions(data):
      if (name == Service or name == (m.instance & "." & Service).toLowerAscii or name == (m.host & ".local").toLowerAscii) and typ in [1, 12, 16, 33, 255]:
        await m.send(currentIps()); break
    inc tick

proc start*(m: Mdns, currentIps: proc(): seq[string]) {.async.} =
  ## Best effort. On a Mac, Bonjour (mDNSResponder) already owns port 5353 and may refuse a second listener;
  ## the drive is still reachable at <host>.local (published by macOS itself) or by IP, so a failure here is not fatal.
  when defined(macosx):
    # macOS already runs Bonjour: ask it to publish the service (it dies with us, so there are never stale entries).
    try:
      discard startProcess("/usr/bin/dns-sd", args = @["-R", m.instance, "_opendrive._tcp", "local", $m.port, "name=" & m.instance, "port=" & $m.port, "fp=" & m.fp], options = {poParentStreams})
      return
    except CatchableError as e: stderr.writeLine "mdns: Bonjour registration failed (" & e.msg.splitLines()[0] & "), trying our own announcer"
  try: await startInner(m, currentIps)
  except CatchableError as e: stderr.writeLine "mdns: service announcement disabled (" & e.msg.splitLines()[0] & ")"
