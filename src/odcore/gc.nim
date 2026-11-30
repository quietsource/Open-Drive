## Housekeeping for a file-based library: nothing to "collect" from a chunk store any more, only leftovers.
import std/[os, strutils, times, sets]
import sqlite, tree, util, staging, chunkfile, localfs

type GcReport* = object
  stagedFiles*, tmpFiles*, orphanVersions*: int
  bytes*: int64

proc collectGarbage*(db: Db, dryRun = false): GcReport =
  ## removes abandoned upload staging (> 24 h), stale temp files, and version files no longer referenced
  if not dryRun:
    let s = sweepStaged(storageRoot)
    result.stagedFiles = s.files; result.bytes += s.bytes
  elif dirExists(storageRoot / "staging"):
    for p in walkDirRec(storageRoot / "staging"): inc result.stagedFiles; result.bytes += getFileSize(p)
  let cutoff = getTime() - initDuration(hours = 24)
  for u in db.query("SELECT id FROM users"):
    let owner = parseBiggestInt(u[0])
    if not libOnline(db, owner): continue
    let root = libRoot(db, owner)
    let tmp = root / ".opendrive" / "tmp"
    if dirExists(tmp):
      for p in walkFiles(tmp / "*"):
        if getFileInfo(p).lastWriteTime < cutoff:
          inc result.tmpFiles; result.bytes += getFileSize(p)
          if not dryRun: (try: removeFile(p) except OSError: discard)
    var referenced = initHashSet[string]()
    for v in db.query("SELECT store FROM versions WHERE owner=?", pi owner): referenced.incl v[0]
    let vdir = root / ".opendrive" / "versions"
    if dirExists(vdir):
      for p in walkFiles(vdir / "*"):
        let rel = ".opendrive/versions/" & p.extractFilename()
        if rel notin referenced and getFileInfo(p).lastWriteTime < cutoff:
          inc result.orphanVersions; result.bytes += getFileSize(p)
          if not dryRun: (try: removeFile(p) except OSError: discard)

type ScrubReport* = object
  checked*, baselined*, corrupt*, missing*, offline*: int

proc scrub*(db: Db, onProblem: proc(msg: string)): ScrubReport =
  ## Re-hashes every file whose size/mtime still match what was recorded when Open Drive last saw it.
  ## A mismatch therefore means the bytes changed WITHOUT the file being modified: silent disk corruption.
  for u in db.query("SELECT id FROM users"):
    let owner = parseBiggestInt(u[0])
    if not libOnline(db, owner): inc result.offline; onProblem("library of user " & u[0] & " is offline"); continue
    let root = libRoot(db, owner)
    for r in db.query("SELECT path,size,mtime,chash FROM nodes WHERE owner=? AND kind='file' AND deleted=0", pi owner):
      let disk = diskPath(root, r[0])
      let fi = statInfo(disk)
      if not fi.exists: inc result.missing; onProblem("MISSING " & r[0]); continue
      if fi.size != parseBiggestInt(r[1]) or fi.mtimeNs != parseBiggestInt(r[2]): continue    # edited on the host: not corruption
      if r[3].len == 0:
        # first time we see this file: record its fingerprint so a later scrub can detect bit rot
        db.exec("UPDATE nodes SET chash=? WHERE owner=? AND path=? AND deleted=0", ps fileSha256(disk), pi owner, ps r[0]); inc result.baselined; continue
      inc result.checked
      if fileSha256(disk) != r[3]: inc result.corrupt; onProblem("CORRUPT " & r[0])
