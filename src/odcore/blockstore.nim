## Content-addressed, append-only block store.
##   blocks/ab/cd/<sha256>   loose chunks
##   packs/pack-NNNNNN       small chunks appended git-pack style (index lives in SQLite)
import std/[os, strutils]
import ffi, sqlite, util

when defined(posix):
  proc fsync(fd: cint): cint {.importc, header: "<unistd.h>".}
  proc fileno(f: File): cint {.importc, header: "<stdio.h>".}

type
  BlockStore* = ref object
    root*: string
    db*: Db
    packThreshold*: int
    packMax*: int64
    curPack: int64
    curFile: File
    curSize: int64
    dirty: bool

proc loosePath*(bs: BlockStore, h: string): string =
  bs.root / "blocks" / h[0..1] / h[2..3] / h

proc packPath(bs: BlockStore, n: int64): string = bs.root / "packs" / ("pack-" & align($n, 6, '0'))

proc openBlockStore*(root: string, db: Db, packThreshold = 128 * 1024): BlockStore =
  createDir(root / "blocks"); createDir(root / "packs")
  result = BlockStore(root: root, db: db, packThreshold: packThreshold, packMax: 256'i64 * 1024 * 1024)
  result.curPack = db.scalarInt("SELECT COALESCE(MAX(pack),0) FROM blocks")
  if result.curPack == 0: result.curPack = 1

proc rollPack(bs: BlockStore) =
  if bs.curFile != nil: close(bs.curFile); bs.curFile = nil
  inc bs.curPack
  bs.curSize = 0

proc ensurePack(bs: BlockStore) =
  if bs.curFile == nil:
    let p = bs.packPath(bs.curPack)
    bs.curFile = open(p, fmAppend)
    bs.curSize = getFileSize(p)
  if bs.curSize >= bs.packMax:
    bs.rollPack()
    bs.curFile = open(bs.packPath(bs.curPack), fmAppend)

proc sync*(bs: BlockStore) =
  ## make everything written so far durable (call before committing metadata that references it)
  if bs.dirty and bs.curFile != nil:
    flushFile(bs.curFile)
    when defined(posix): discard fsync(fileno(bs.curFile))
    bs.dirty = false

proc hasBlock*(bs: BlockStore, h: string): bool =
  bs.db.scalarInt("SELECT 1 FROM blocks WHERE hash=?", ps h) == 1

proc putBlock*(bs: BlockStore, h: string, data: string): bool =
  ## Stores data under its hash. Returns true when new bytes were written.
  if bs.hasBlock(h): return false
  if data.len < bs.packThreshold:
    bs.ensurePack()
    let off = bs.curSize
    bs.curFile.write(data)
    bs.curSize += data.len
    bs.dirty = true
    bs.db.exec("INSERT OR IGNORE INTO blocks(hash,size,pack,off,len,ts) VALUES(?,?,?,?,?,?)",
               ps h, pi data.len, pi bs.curPack, pi off, pi data.len, pi nowSec())
  else:
    let p = bs.loosePath(h)
    createDir(parentDir(p))
    let tmp = p & ".tmp" & randomHex(4)
    var f = open(tmp, fmWrite)
    f.write(data)
    flushFile(f)
    when defined(posix): discard fsync(fileno(f))
    close(f)
    moveFile(tmp, p)
    bs.db.exec("INSERT OR IGNORE INTO blocks(hash,size,pack,off,len,ts) VALUES(?,?,NULL,0,?,?)",
               ps h, pi data.len, pi data.len, pi nowSec())
  true

proc getBlock*(bs: BlockStore, h: string, verify = false): string =
  let r = bs.db.one("SELECT pack,off,len FROM blocks WHERE hash=?", ps h)
  if r.len == 0: raise newException(IOError, "missing block " & h)
  let len = parseInt(r[2])
  if r[0].len == 0:
    result = readFile(bs.loosePath(h))
  else:
    bs.sync()   # make sure a not-yet-flushed append is visible to the reader
    var f = open(bs.packPath(parseBiggestInt(r[0])), fmRead)
    defer: close(f)
    f.setFilePos(parseBiggestInt(r[1]))
    result = newString(len)
    if len > 0 and f.readBuffer(addr result[0], len) != len: raise newException(IOError, "short pack read " & h)
  if verify and sha256Hex(result) != h: raise newException(IOError, "block corrupt " & h)

proc deleteLoose*(bs: BlockStore, h: string) =
  try: removeFile(bs.loosePath(h)) except OSError: discard
  bs.db.exec("DELETE FROM blocks WHERE hash=? AND pack IS NULL", ps h)
