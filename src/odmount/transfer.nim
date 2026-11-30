## Chunked upload shared by mirror mode and the FUSE mount.
import std/[sets, json]
import httpc
import ../odcore/[chunker, ffi]

type ChunkRef* = tuple[hash: string, off, len: int64]

proc readRange*(full: string, off, len: int64): string =
  var f = open(full, fmRead)
  defer: close(f)
  f.setFilePos(off)
  result = newString(len)
  if len > 0 and f.readBuffer(addr result[0], int(len)) != int(len): raise newException(IOError, "short read (file changed while uploading)")

proc chunkFile*(params: ChunkParams, full: string): seq[ChunkRef] =
  ## content-defined chunking of a local file with the server's parameters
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

proc uploadMissing*(cl: Client, full: string, chunks: seq[ChunkRef]): tuple[sentBytes, sentChunks: int64] =
  ## ask which chunks the server lacks, send only those
  var hashes = newJArray(); var seen = initHashSet[string]()
  for c in chunks:
    if c.hash notin seen: seen.incl c.hash; hashes.add %c.hash
  var missing = initHashSet[string]()
  if hashes.len > 0:
    let (st, r) = cl.jsonReq("POST", "/api/v1/sync/have", %*{"hashes": hashes})
    if st != 200: raise newException(IOError, "have failed: " & $r)
    for m in r["missing"]: missing.incl m.getStr()
  var sent = initHashSet[string]()
  for c in chunks:
    if c.hash in missing and c.hash notin sent:
      sent.incl c.hash
      let r = cl.request("PUT", "/api/v1/sync/chunk/" & c.hash, readRange(full, c.off, c.len), @[("Content-Type", "application/octet-stream")])
      if r.status >= 300: raise newException(IOError, "chunk upload failed: " & $r.status)
      result.sentBytes += c.len; inc result.sentChunks
