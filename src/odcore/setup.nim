## First-run initialisation shared by `opend` (automatic) and `odctl init`.
import std/[os, strutils]
import sqlite, schema, pki, util, ffi, config, identity, tree, chunker

proc ensureCA*(cfg: Config, db: Db): bool =
  ## creates the instance id and the host CA if missing; true when a CA was created
  db.exec("INSERT OR IGNORE INTO meta(k,v) VALUES('instance_id', ?)", ps randomHex(4))
  let pp = pkiPaths(cfg.certDir)
  if fileExists(pp.caPem): return false
  createCA(pp)
  true

proc userCount*(db: Db): int64 = db.scalarInt("SELECT COUNT(*) FROM users")

proc newSetupCode*(db: Db): string =
  ## One-time code printed on the host's console/log. Whoever can read the host's log may create the
  ## owner account from any device on the network; nobody else can. Only stored hashed.
  let raw = b32encode(randomBytes(8))[0 ..< 12].replace('0', 'O').replace('1', 'I')
  db.exec("INSERT OR REPLACE INTO meta(k,v) VALUES('setup_code', ?)", ps sha256Hex(raw))
  formatCode(raw)

proc setupCodeOk*(db: Db, code: string): bool =
  let stored = db.one("SELECT v FROM meta WHERE k='setup_code'").join("")
  stored.len > 0 and ctEq(stored, sha256Hex(normCode(code)))

proc createOwner*(db: Db, email, password: string): User =
  ## the very first account: active immediately, role owner. Fails once any user exists.
  if not validEmail(email): raise newException(AuthError, "invalid email address")
  validatePassword(password)
  let pwh = hashPassword(password)
  db.transaction:
    if userCount(db) > 0: raise newException(AuthError, "already set up")
    db.exec("INSERT INTO users(email,role,state,pwhash,created) VALUES(?,'owner','active',?,?)", ps email.strip(), ps pwh, pi nowSec())
    db.exec("DELETE FROM meta WHERE k='setup_code'")
  db.userByEmail(email)[1]

proc chunkParamsOf*(cfg: Config): ChunkParams =
  if cfg.chunkAvgKiBOverride > 0:
    ChunkParams(minSize: cfg.chunkAvgKiBOverride * KiB div 8, avgSize: cfg.chunkAvgKiBOverride * KiB, maxSize: cfg.chunkAvgKiBOverride * KiB * 2)
  else: ChunkParams(minSize: cfg.chunkMinKiB * KiB, avgSize: cfg.chunkAvgMiB * MiB, maxSize: cfg.chunkMaxMiB * MiB)

proc initStorage*(cfg: Config, fts: bool): string =
  ## wires the tree module to this instance; returns an error message when the files folder is unusable
  tree.storageRoot = cfg.root
  tree.filesBase = cfg.filesDir
  tree.filesBaseExplicit = cfg.filesExplicit
  tree.chunkParams = chunkParamsOf(cfg)
  tree.ftsOn = fts
  createDir(cfg.root / "staging")
  if cfg.filesExplicit:
    # an explicitly chosen folder (typically on an external drive) is never auto-created: a missing
    # one means the drive is not connected, and silently starting an empty library elsewhere would be worse
    if not dirExists(cfg.filesDir):
      return "The files folder '" & cfg.filesDir & "' does not exist. Is the drive connected? (set by storage.files / OPENDRIVE_FILES)"
  else: createDir(cfg.filesDir)
  ""
