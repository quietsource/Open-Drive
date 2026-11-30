## Mark-and-sweep garbage collection of unreferenced chunks.
import std/strutils
import sqlite, blockstore, util

proc collectGarbage*(db: Db, bs: BlockStore, graceSec = 3600, dryRun = false): tuple[blocks: int, bytes: int64, packedBlocks: int] =
  ## Marks every chunk referenced by a node or retained version, then removes blocks that are
  ## unreferenced AND older than `graceSec` (so in-flight uploads are never collected).
  ## Loose chunks are deleted from disk; packed chunks only lose their index row, and the pack's
  ## dead space is reclaimed by `compactPacks` (offline).
  db.exec("CREATE TEMP TABLE IF NOT EXISTS live(hash TEXT PRIMARY KEY) WITHOUT ROWID")
  db.exec("DELETE FROM live")
  db.transaction:
    for tbl in ["nodes", "versions"]:
      for r in db.query("SELECT manifest FROM " & tbl & " WHERE manifest != ''"):
        for part in r[0].split(','):
          if part.len > 64: db.exec("INSERT OR IGNORE INTO live(hash) VALUES(?)", ps part[0 ..< 64])
  let cutoff = nowSec() - graceSec
  let dead = db.query("SELECT hash,size,pack FROM blocks WHERE ts<? AND hash NOT IN (SELECT hash FROM live)", pi cutoff)
  for r in dead:
    result.bytes += parseBiggestInt(r[1])
    if r[2].len == 0: inc result.blocks else: inc result.packedBlocks
    if not dryRun:
      if r[2].len == 0: bs.deleteLoose(r[0])
      else: db.exec("DELETE FROM blocks WHERE hash=?", ps r[0])
      db.exec("DELETE FROM block_owners WHERE hash=?", ps r[0])
  db.exec("DELETE FROM live")

proc verifyAll*(db: Db, bs: BlockStore, onBad: proc(h: string)): int =
  ## scrub: re-hash every block
  for r in db.query("SELECT hash FROM blocks"):
    inc result
    try: discard bs.getBlock(r[0], verify = true)
    except CatchableError: onBad(r[0])
