import std/[tables, json, os, strutils, times, asyncdispatch]
import ../odcore/[config, sqlite, pki, chunker, util, tree, identity]
import ws

type
  Sub = object
    userId: int64
    ws: WebSocket
  App* = ref object
    cfg*: Config
    db*: Db
    pp*: PkiPaths
    hasFts*: bool
    caFp*, hostFp*, adminFp*: string
    params*: ChunkParams
    subs: seq[Sub]
    rl: Table[string, (int, int64)]
    version*: string

var app*: App

proc audit*(event, user, ip: string, detail = "") =
  ## append-only JSON-lines audit log
  try:
    var f = open(app.cfg.auditPath, fmAppend)
    f.writeLine("{\"ts\":" & $nowSec() & ",\"event\":" & jsonEsc(event) & ",\"user\":" & jsonEsc(user) &
                ",\"ip\":" & jsonEsc(ip) & ",\"detail\":" & jsonEsc(detail) & "}")
    f.close()
  except CatchableError: discard

proc rateLimited*(key: string, maxHits: int, windowSec: int): bool =
  ## fixed-window counter; returns true when the caller must be rejected
  let n = nowSec()
  var (c, start) = app.rl.getOrDefault(key, (0, n))
  if n - start >= windowSec: c = 0; start = n
  inc c
  app.rl[key] = (c, start)
  if app.rl.len > 20000:
    var dead: seq[string]
    for k, v in app.rl:
      if n - v[1] > 3600: dead.add k
    for k in dead: app.rl.del k
  c > maxHits

proc rateReset*(key: string) = app.rl.del key

# ---- live-update hub ---------------------------------------------------------------------
proc subscribe*(userId: int64, w: WebSocket) = app.subs.add Sub(userId: userId, ws: w)

proc pruneSubs*() =
  var keep: seq[Sub]
  for s in app.subs:
    if s.ws.open: keep.add s
  app.subs = keep

proc publish*(owner: int64, payload: string) =
  ## deliver to the owner and to everyone the tree is shared with
  var targets = @[owner]
  for r in app.db.query("SELECT DISTINCT grantee FROM shares WHERE owner=?", pi owner):
    targets.add parseBiggestInt(r[0])
  for s in app.subs:
    if s.userId in targets: s.ws.sendText(payload)

proc installTreeHook*() =
  tree.onChange = proc(owner: int64, sq: int64, path, op, aux: string) =
    publish(owner, "{\"t\":\"change\",\"owner\":" & $owner & ",\"seq\":" & $sq & ",\"path\":" & jsonEsc(path) &
                   ",\"op\":" & jsonEsc(op) & ",\"aux\":" & jsonEsc(aux) & "}")

proc adminBrowseOn*(): bool =
  ## owner-controlled switch: may administrators browse (read-only, audited) every person's files?
  app.db.one("SELECT v FROM meta WHERE k='admin_browse'").join("") == "1"
