## Find an Open Drive host on the local network (mDNS / DNS-SD _opendrive._tcp.local).
import std/[net, strutils, times, tables]

type
  DiscoveredHost* = object
    found*: bool
    ip*: string
    port*: int
    name*: string
    fp*: string

proc encodeDnsName(name: string): string =
  result = ""
  for label in name.split('.'):
    if label.len > 0:
      result.add(char(label.len))
      result.add(label)
  result.add('\0')

proc buildPtrQuery(service: string): string =
  # DNS header: ID=0, Flags=0, QDCOUNT=1, ANCOUNT=0, NSCOUNT=0, ARCOUNT=0
  result = "\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00"
  result.add(encodeDnsName(service))
  result.add("\x00\x0c") # QTYPE = PTR (12)
  result.add("\x00\x01") # QCLASS = IN (1)

proc readDnsName(pkt: string, offset: var int): string =
  var labels: seq[string] = @[]
  var jumped = false
  var origOffset = offset
  var hops = 0
  while offset < pkt.len and hops < 32:
    inc hops
    let length = ord(pkt[offset])
    if length == 0:
      inc offset
      break
    elif (length and 0xC0) == 0xC0:
      if offset + 1 >= pkt.len: break
      let ptrVal = ((length and 0x3F) shl 8) or ord(pkt[offset + 1])
      if not jumped:
        origOffset = offset + 2
        jumped = true
      offset = ptrVal
    else:
      inc offset
      if offset + length > pkt.len: break
      labels.add(pkt[offset ..< offset + length])
      offset += length
  if jumped:
    offset = origOffset
  labels.join(".")

proc readU16(pkt: string, offset: var int): uint16 =
  if offset + 2 > pkt.len: return 0
  result = (uint16(ord(pkt[offset])) shl 8) or uint16(ord(pkt[offset + 1]))
  offset += 2

proc discoverHost*(timeoutMs = 3500): DiscoveredHost =
  const svc = "_opendrive._tcp.local"
  var sock: Socket
  try:
    sock = newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    sock.setSockOpt(OptReuseAddr, true)
    sock.bindAddr(Port(0))
  except CatchableError:
    return DiscoveredHost(found: false)
  defer:
    try: sock.close()
    except CatchableError: discard

  let query = buildPtrQuery(svc)
  try:
    sock.sendTo("224.0.0.251", Port(5353), query)
  except CatchableError:
    return DiscoveredHost(found: false)

  var srvTarget = ""
  var srvPort = 0
  var txtKv = initTable[string, string]()
  var aRecords = initTable[string, string]()
  let deadline = epochTime() + float(timeoutMs) / 1000.0
  var resent = false

  while epochTime() < deadline:
    if not resent and (deadline - epochTime()) < (float(timeoutMs) / 1000.0 - 1.2):
      resent = true
      try: sock.sendTo("224.0.0.251", Port(5353), query)
      except CatchableError: discard

    var data = newString(4096)
    var srcAddr = ""
    var srcPort = Port(0)
    try:
      let n = sock.recvFrom(data, 4096, srcAddr, srcPort)
      if n < 12: continue
      let pkt = data[0 ..< n]
      var off = 4
      let qdCount = int(readU16(pkt, off))
      let anCount = int(readU16(pkt, off))
      let nsCount = int(readU16(pkt, off))
      let arCount = int(readU16(pkt, off))

      for _ in 0 ..< qdCount:
        discard readDnsName(pkt, off)
        off += 4

      let totalRR = anCount + nsCount + arCount
      for _ in 0 ..< totalRR:
        if off >= pkt.len: break
        let rname = readDnsName(pkt, off).toLowerAscii()
        let rtype = readU16(pkt, off)
        discard readU16(pkt, off) # rclass
        off += 4 # ttl
        let rdlen = int(readU16(pkt, off))
        let rdStart = off
        if rdStart + rdlen > pkt.len: break
        if rtype == 33 and rname.endsWith(svc): # SRV
          off += 4 # priority + weight
          srvPort = int(readU16(pkt, off))
          srvTarget = readDnsName(pkt, off).toLowerAscii()
        elif rtype == 16 and rname.endsWith(svc): # TXT
          var pos = rdStart
          while pos < rdStart + rdlen:
            let slen = ord(pkt[pos])
            inc pos
            if pos + slen <= rdStart + rdlen:
              let entry = pkt[pos ..< pos + slen]
              let eq = entry.find('=')
              if eq > 0:
                txtKv[entry[0 ..< eq]] = entry[eq+1 .. ^1]
            pos += slen
        elif rtype == 1 and rdlen == 4: # A
          let ip = $ord(pkt[rdStart]) & "." & $ord(pkt[rdStart+1]) & "." &
                   $ord(pkt[rdStart+2]) & "." & $ord(pkt[rdStart+3])
          aRecords[rname] = ip
        off = rdStart + rdlen

      if srvTarget.len > 0 and aRecords.hasKey(srvTarget):
        let ip = aRecords[srvTarget]
        var port = srvPort
        if txtKv.hasKey("port"):
          try: port = parseInt(txtKv["port"])
          except ValueError: discard
        if port <= 0: port = 7778
        return DiscoveredHost(
          found: true,
          ip: ip,
          port: port,
          name: txtKv.getOrDefault("name", ""),
          fp: txtKv.getOrDefault("fp", ""),
        )
    except TimeoutError, OSError:
      break
  DiscoveredHost(found: false)
