## Transient holding area for chunks a client has uploaded but not yet committed into a file.
## Content-addressed per user; swept by `odctl gc` / housekeeping after 24 h. Not a long-term store:
## user data lives only as ordinary files in the library folders.
import std/[os, times]
import ffi, util

proc dirFor*(storageRoot: string, owner: int64): string = storageRoot / "staging" / $owner
proc pathOf*(storageRoot: string, owner: int64, hash: string): string = dirFor(storageRoot, owner) / hash

proc hasStaged*(storageRoot: string, owner: int64, hash: string): bool = fileExists(pathOf(storageRoot, owner, hash))

proc putStaged*(storageRoot: string, owner: int64, hash, data: string): bool =
  ## returns true when new bytes were written; the caller has already verified sha256(data) == hash
  let p = pathOf(storageRoot, owner, hash)
  if fileExists(p): return false
  createDir(dirFor(storageRoot, owner))
  let tmp = p & ".t" & randomHex(3)
  writeFile(tmp, data); moveFile(tmp, p)
  true

proc dropStaged*(storageRoot: string, owner: int64, hash: string) =
  try: removeFile(pathOf(storageRoot, owner, hash)) except OSError: discard

proc sweepStaged*(storageRoot: string, maxAgeSec = 24 * 3600): tuple[files: int, bytes: int64] =
  let cutoff = getTime() - initDuration(seconds = maxAgeSec)
  if not dirExists(storageRoot / "staging"): return
  for p in walkDirRec(storageRoot / "staging"):
    try:
      let i = getFileInfo(p)
      if i.lastWriteTime < cutoff: result.bytes += i.size; inc result.files; removeFile(p)
    except OSError: discard
