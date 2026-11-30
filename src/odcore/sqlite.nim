## Minimal SQLite3 binding (system libsqlite3). Synchronous; WAL mode.
{.passL: "-lsqlite3".}
import std/strutils

type
  Db* = ref object
    h: pointer
  PKind = enum pkText, pkInt, pkNull, pkBlob
  P* = object
    case k: PKind
    of pkText, pkBlob: s: string
    of pkInt: i: int64
    of pkNull: discard
  Row* = seq[string]
  DbError* = object of CatchableError

proc sqlite3_open_v2(f: cstring, db: ptr pointer, flags: cint, vfs: cstring): cint {.importc, cdecl.}
proc sqlite3_close_v2(db: pointer): cint {.importc, cdecl.}
proc sqlite3_prepare_v2(db: pointer, sql: cstring, n: cint, st: ptr pointer, tail: ptr cstring): cint {.importc, cdecl.}
proc sqlite3_step(st: pointer): cint {.importc, cdecl.}
proc sqlite3_finalize(st: pointer): cint {.importc, cdecl.}
proc sqlite3_reset(st: pointer): cint {.importc, cdecl.}
proc sqlite3_bind_text(st: pointer, i: cint, v: cstring, n: cint, d: pointer): cint {.importc, cdecl.}
proc sqlite3_bind_blob(st: pointer, i: cint, v: pointer, n: cint, d: pointer): cint {.importc, cdecl.}
proc sqlite3_bind_int64(st: pointer, i: cint, v: int64): cint {.importc, cdecl.}
proc sqlite3_bind_null(st: pointer, i: cint): cint {.importc, cdecl.}
proc sqlite3_column_count(st: pointer): cint {.importc, cdecl.}
proc sqlite3_column_text(st: pointer, i: cint): cstring {.importc, cdecl.}
proc sqlite3_column_bytes(st: pointer, i: cint): cint {.importc, cdecl.}
proc sqlite3_errmsg(db: pointer): cstring {.importc, cdecl.}
proc sqlite3_changes(db: pointer): cint {.importc, cdecl.}
proc sqlite3_last_insert_rowid(db: pointer): int64 {.importc, cdecl.}
proc sqlite3_busy_timeout(db: pointer, ms: cint): cint {.importc, cdecl.}

const TRANSIENT = cast[pointer](-1)

proc ps*(s: string): P = P(k: pkText, s: s)
proc pi*(i: int64): P = P(k: pkInt, i: i)
proc pi*(i: int): P = P(k: pkInt, i: int64(i))
proc pnull*(): P = P(k: pkNull)
proc pb*(s: string): P = P(k: pkBlob, s: s)

proc check(db: Db, rc: cint, what: string) =
  if rc != 0 and rc != 100 and rc != 101:
    raise newException(DbError, what & ": " & $sqlite3_errmsg(db.h) & " (" & $rc & ")")

proc openDb*(path: string): Db =
  result = Db()
  if sqlite3_open_v2(path, addr result.h, 0x6 or 0x10000 #[RW|CREATE|FULLMUTEX]#, nil) != 0:
    raise newException(DbError, "cannot open " & path)
  discard sqlite3_busy_timeout(result.h, 10000)

proc close*(db: Db) =
  if db.h != nil: discard sqlite3_close_v2(db.h); db.h = nil

proc run(db: Db, sql: string, params: openArray[P], collect: bool): seq[Row] =
  var st: pointer
  db.check(sqlite3_prepare_v2(db.h, sql, -1, addr st, nil), "prepare [" & sql.splitLines()[0] & "]")
  defer: discard sqlite3_finalize(st)
  for idx, p in params:
    let i = cint(idx + 1)
    case p.k
    of pkText: db.check(sqlite3_bind_text(st, i, cstring(p.s), cint(p.s.len), TRANSIENT), "bind")
    of pkBlob:
      db.check(sqlite3_bind_blob(st, i, (if p.s.len > 0: unsafeAddr p.s[0] else: nil), cint(p.s.len), TRANSIENT), "bind")
    of pkInt: db.check(sqlite3_bind_int64(st, i, p.i), "bind")
    of pkNull: db.check(sqlite3_bind_null(st, i), "bind")
  while true:
    let rc = sqlite3_step(st)
    if rc == 100:
      if collect:
        let n = sqlite3_column_count(st)
        var row = newSeq[string](n)
        for c in 0 ..< n:
          let t = sqlite3_column_text(st, c)
          let l = sqlite3_column_bytes(st, c)
          if t != nil and l > 0:
            row[c] = newString(l)
            copyMem(addr row[c][0], t, l)
        result.add row
    elif rc == 101: break
    else:
      db.check(rc, "step [" & sql.splitLines()[0] & "]")
      break

proc exec*(db: Db, sql: string, params: varargs[P]) = discard db.run(sql, params, false)
proc query*(db: Db, sql: string, params: varargs[P]): seq[Row] = db.run(sql, params, true)
proc one*(db: Db, sql: string, params: varargs[P]): Row =
  let r = db.run(sql, params, true)
  if r.len > 0: r[0] else: @[]
proc scalarInt*(db: Db, sql: string, params: varargs[P]): int64 =
  let r = db.one(sql, params)
  if r.len > 0 and r[0].len > 0: parseBiggestInt(r[0]) else: 0
proc changes*(db: Db): int = int(sqlite3_changes(db.h))
proc lastId*(db: Db): int64 = sqlite3_last_insert_rowid(db.h)
proc execScript*(db: Db, script: string) =
  ## run several statements separated by ';\n' (no params)
  for stmt in script.split(";\n"):
    if stmt.strip().len > 0: db.exec(stmt)

template transaction*(db: Db, body: untyped) =
  db.exec("BEGIN IMMEDIATE")
  try:
    body
    db.exec("COMMIT")
  except CatchableError:
    try: db.exec("ROLLBACK") except CatchableError: discard
    raise
