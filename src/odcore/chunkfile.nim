## Content-defined chunking of a file on disk (shared by the host index and the client).
import chunker, ffi

type ChunkRef* = tuple[hash: string, off, len: int64]

proc chunkFileSeq*(params: ChunkParams, full: string): seq[ChunkRef] =
  type Acc = ref object
    items: seq[ChunkRef]
    off: int64
  let acc = Acc()
  var ch = newChunker(params)
  var f = open(full, fmRead)
  defer: close(f)
  let emit = proc(c: string) =
    acc.items.add (hash: sha256Hex(c), off: acc.off, len: int64(c.len))
    acc.off += c.len
  var buf = newString(1 shl 20)
  while true:
    let n = f.readBuffer(addr buf[0], buf.len)
    if n <= 0: break
    ch.feed(buf[0 ..< n], emit)
  ch.finish(emit)
  acc.items

proc readRange*(full: string, off, len: int64): string =
  var f = open(full, fmRead)
  defer: close(f)
  f.setFilePos(off)
  result = newString(len)
  if len > 0 and f.readBuffer(addr result[0], int(len)) != int(len): raise newException(IOError, "short read (file changed)")

proc fileSha256*(full: string): string =
  var s = initSha256()
  var f = open(full, fmRead)
  defer: close(f)
  var buf = newString(1 shl 20)
  while true:
    let n = f.readBuffer(addr buf[0], buf.len)
    if n <= 0: break
    s.update(addr buf[0], n)
  toHex(s.final())
