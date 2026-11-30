## Local IPv4 interface addresses (getifaddrs) without any dependency.
import std/[posix, strutils]

type
  IfAddrs {.importc: "struct ifaddrs", header: "<ifaddrs.h>".} = object
    ifa_next: ptr IfAddrs
    ifa_name: cstring
    ifa_flags: cuint
    ifa_addr: ptr SockAddr
proc getifaddrs(p: ptr ptr IfAddrs): cint {.importc, header: "<ifaddrs.h>".}
proc freeifaddrs(p: ptr IfAddrs) {.importc, header: "<ifaddrs.h>".}

const IFF_UP = 0x1'u32
const IFF_LOOPBACK = 0x8'u32

proc localIPv4s*(includeLoopback = false): seq[string] =
  var head: ptr IfAddrs
  if getifaddrs(addr head) != 0: return
  var p = head
  while p != nil:
    if p.ifa_addr != nil and cint(p.ifa_addr.sa_family) == cint(AF_INET) and (p.ifa_flags and IFF_UP) != 0 and
       (includeLoopback or (p.ifa_flags and IFF_LOOPBACK) == 0):
      let sin = cast[ptr Sockaddr_in](p.ifa_addr)
      let a = cast[array[4, uint8]](sin.sin_addr.s_addr)
      let ip = $a[0] & "." & $a[1] & "." & $a[2] & "." & $a[3]
      if not ip.startsWith("169.254.") and ip notin result: result.add ip
    p = p.ifa_next
  freeifaddrs(head)

proc inCaConstraints*(ip: string): bool =
  ## true when the address is inside the ranges the host CA is allowed to certify
  let p = ip.split('.')
  if p.len != 4: return false
  let a = parseInt(p[0]); let b = parseInt(p[1])
  a == 10 or a == 127 or (a == 172 and b in 16 .. 31) or (a == 192 and b == 168) or (a == 169 and b == 254) or (a == 100 and b in 64 .. 127)

proc certIps*(): seq[string] =
  ## SAN addresses for the host certificate. Public/odd addresses are skipped: clients reach the
  ## host via its .local name, and the name-constrained CA could not vouch for them anyway.
  result = @["127.0.0.1"]
  for ip in localIPv4s():
    if inCaConstraints(ip) and ip notin result: result.add ip
