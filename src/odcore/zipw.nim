## Streaming ZIP writer (deflate or store, ZIP64 when needed). Entries are compressed and written as they are read, so a
## whole folder of any size can be downloaded without building the archive in memory or on disk.
import std/times
{.passL: "-lz".}

type ZStream = object                       # zlib's z_stream (64-bit layout)
  nextIn: pointer
  availIn: cuint
  totalIn: culong
  nextOut: pointer
  availOut: cuint
  totalOut: culong
  msg: cstring
  state, zalloc, zfree, opaque: pointer
  dataType: cint
  adler, reserved: culong
proc deflateInit2(s: ptr ZStream, level, meth, windowBits, memLevel, strategy: cint, version: cstring, size: cint): cint {.importc: "deflateInit2_", cdecl.}
proc zdeflate(s: ptr ZStream, flush: cint): cint {.importc: "deflate", cdecl.}
proc deflateEnd(s: ptr ZStream): cint {.importc, cdecl.}

type Deflater* = ref object
  z: ZStream
  obuf: string

proc newDeflater*(level = 5): Deflater =
  result = Deflater(obuf: newString(256 * 1024))
  if deflateInit2(addr result.z, level.cint, 8, -15, 8, 0, "1.2.11", cint(sizeof(ZStream))) != 0: raise newException(IOError, "zlib init failed")

proc feed*(d: Deflater, data: string, n: int, finish: bool): string =
  ## compressed bytes produced by this input (all of it consumed)
  d.z.nextIn = if n > 0: unsafeAddr data[0] else: nil
  d.z.availIn = cuint(n)
  while true:
    d.z.nextOut = addr d.obuf[0]; d.z.availOut = cuint(d.obuf.len)
    let rc = zdeflate(addr d.z, if finish: 4.cint else: 0.cint)       # Z_FINISH / Z_NO_FLUSH
    if rc < 0 and rc != -5: raise newException(IOError, "zlib error")
    let produced = d.obuf.len - int(d.z.availOut)
    if produced > 0: result.add d.obuf[0 ..< produced]
    if finish: (if rc == 1: break)                                        # Z_STREAM_END
    elif d.z.availIn == 0 and d.z.availOut != 0: break
proc close*(d: Deflater) = discard deflateEnd(addr d.z)

type ZEntry* = object
  name*: string
  crc*: uint32
  size*: int64
  offset*: int64
  dosTime*, dosDate*: int
  csize*: int64        # stored size (differs from size when compressed)
  deflated*: bool
  z64*: bool           # this entry's data is 4 GiB or more
  isDir*: bool

const Big = 0xFFFFFFFF'i64

var crcTab: array[256, uint32]
for n in 0 ..< 256:
  var c = uint32(n)
  for _ in 0 ..< 8: c = if (c and 1) != 0: 0xEDB88320'u32 xor (c shr 1) else: c shr 1
  crcTab[n] = c

proc crcInit*(): uint32 = 0xFFFFFFFF'u32
proc crcUpdate*(c: uint32, buf: string, n: int): uint32 =
  result = c
  for i in 0 ..< n: result = crcTab[(result xor uint32(ord(buf[i]))) and 0xFF] xor (result shr 8)
proc crcFinal*(c: uint32): uint32 = c xor 0xFFFFFFFF'u32

proc le(v: int64, bytes: int): string =
  result = newString(bytes)
  var x = uint64(v)
  for i in 0 ..< bytes:
    result[i] = char(x and 0xFF); x = x shr 8

proc dosStamp*(unixSec: int64): (int, int) =
  let t = fromUnix(max(unixSec, 315532800)).utc       # DOS time starts in 1980
  (int(t.hour) shl 11 or int(t.minute) shl 5 or int(t.second div 2), ((t.year - 1980) shl 9) or (ord(t.month) shl 5) or int(t.monthday))

proc localHeader*(e: ZEntry): string =
  let flags = if e.isDir: 0x0800 else: 0x0808          # bit 11: UTF-8 names; bit 3: sizes follow the data
  result = "PK\x03\x04" & le(if e.z64: 45 else: 20, 2) & le(flags, 2) & le(if e.deflated: 8 else: 0, 2) & le(e.dosTime, 2) & le(e.dosDate, 2) &
           le(0, 4) & le(if e.z64: Big else: 0, 4) & le(if e.z64: Big else: 0, 4) & le(e.name.len, 2) & le(if e.z64: 20 else: 0, 2) & e.name
  if e.z64: result.add le(1, 2) & le(16, 2) & le(0, 8) & le(0, 8)

proc dataDescriptor*(e: ZEntry): string =
  if e.isDir: return ""
  result = "PK\x07\x08" & le(int64(e.crc), 4)
  result.add (if e.z64: le(e.csize, 8) & le(e.size, 8) else: le(e.csize, 4) & le(e.size, 4))

proc centralEntry*(e: ZEntry): string =
  let off64 = e.offset >= Big
  var extra = ""
  if e.z64 or off64:
    var body = ""
    if e.z64: body.add le(e.size, 8) & le(e.csize, 8)
    if off64: body.add le(e.offset, 8)
    extra = le(1, 2) & le(body.len, 2) & body
  let flags = if e.isDir: 0x0800 else: 0x0808
  result = "PK\x01\x02" & le(45, 2) & le(if e.z64 or off64: 45 else: 20, 2) & le(flags, 2) & le(if e.deflated: 8 else: 0, 2) & le(e.dosTime, 2) & le(e.dosDate, 2) &
           le(int64(e.crc), 4) & le(if e.z64: Big else: e.csize, 4) & le(if e.z64: Big else: e.size, 4) & le(e.name.len, 2) & le(extra.len, 2) &
           le(0, 2) & le(0, 2) & le(0, 2) & le(if e.isDir: 0x10 else: 0, 4) & le(if off64: Big else: e.offset, 4) & e.name & extra

proc endRecords*(count: int, cdOffset, cdSize: int64): string =
  let big = count >= 0xFFFF or cdOffset >= Big or cdSize >= Big
  if big:
    result = "PK\x06\x06" & le(44, 8) & le(45, 2) & le(45, 2) & le(0, 4) & le(0, 4) & le(count, 8) & le(count, 8) & le(cdSize, 8) & le(cdOffset, 8) &
             "PK\x06\x07" & le(0, 4) & le(cdOffset + cdSize, 8) & le(1, 4)
  result.add "PK\x05\x06" & le(0, 2) & le(0, 2) & le(if big: 0xFFFF else: count, 2) & le(if big: 0xFFFF else: count, 2) &
             le(if big: Big else: cdSize, 4) & le(if big: Big else: cdOffset, 4) & le(0, 2)
