## Chunked upload shared by mirror mode and the FUSE mount.
import std/[sets, json]
import httpc
import ../odcore/[chunker, ffi, chunkfile]
export chunkfile

proc chunkFile*(params: ChunkParams, full: string): seq[ChunkRef] = chunkFileSeq(params, full)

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
