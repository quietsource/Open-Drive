## FastCDC (normalized chunking, level 2) with a streaming interface.
## Gear table is derived from a fixed splitmix64 seed so every implementation
## (server, odmount) cuts identical boundaries.
import std/math

type
  ChunkParams* = object
    minSize*, avgSize*, maxSize*: int
  Chunker* = object
    p: ChunkParams
    maskS, maskL: uint64
    buf: string        # pending bytes (unchunked)
    done: bool

const KiB* = 1024
const MiB* = 1024 * 1024

proc defaultParams*(): ChunkParams = ChunkParams(minSize: 512*KiB, avgSize: 4*MiB, maxSize: 8*MiB)

proc makeGear(): array[256, uint64] =
  var x = 0x4F70656E44726976'u64   # "OpenDriv"
  for i in 0 ..< 256:
    x += 0x9E3779B97F4A7C15'u64
    var z = x
    z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
    z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
    result[i] = z xor (z shr 31)
let gear = makeGear()

proc highMask(bits: int): uint64 =
  if bits <= 0: 0'u64 elif bits >= 64: high(uint64) else: ((1'u64 shl bits) - 1) shl (64 - bits)

proc newChunker*(p: ChunkParams): Chunker =
  let bits = int(log2(float(p.avgSize)) + 0.5)
  Chunker(p: p, maskS: highMask(bits + 2), maskL: highMask(bits - 2))

proc cutPoint(c: Chunker, data: string, n: int): int =
  ## offset of the first cut in data[0..<n]; n if none found (caller decides)
  if n <= c.p.minSize: return n
  let limit = min(n, c.p.maxSize)
  let normal = min(limit, c.p.avgSize)
  let d = cast[ptr UncheckedArray[byte]](unsafeAddr data[0])   # hot loop: no bounds checks, indices proven < n
  let maskS = c.maskS
  let maskL = c.maskL
  var fp = 0'u64
  var i = c.p.minSize
  {.push boundChecks: off, overflowChecks: off.}
  while i < normal:
    fp = (fp shl 1) + gear[d[i]]
    if (fp and maskS) == 0: return i + 1
    inc i
  while i < limit:
    fp = (fp shl 1) + gear[d[i]]
    if (fp and maskL) == 0: return i + 1
    inc i
  {.pop.}
  limit

proc feed*(c: var Chunker, data: string, emit: proc(chunk: string)) =
  ## Append bytes; emits every chunk that is certain (needs >= maxSize lookahead).
  c.buf.add data
  var start = 0
  while c.buf.len - start >= c.p.maxSize:
    let view = c.buf[start ..< start + c.p.maxSize]
    let cut = c.cutPoint(view, view.len)
    emit(view[0 ..< cut])
    start += cut
  if start > 0: c.buf = c.buf[start .. ^1]

proc finish*(c: var Chunker, emit: proc(chunk: string)) =
  var start = 0
  while c.buf.len - start > 0:
    let rem = c.buf.len - start
    let view = c.buf[start ..< start + min(rem, c.p.maxSize)]
    let cut = if view.len < c.p.maxSize: c.cutPoint(view, view.len) else: c.cutPoint(view, view.len)
    emit(view[0 ..< cut])
    start += cut
  c.buf = ""
