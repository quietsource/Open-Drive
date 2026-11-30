## Users, invites, sessions, devices, pairing, TOTP. Shared by opend and odctl.
import std/[strutils, times]
import ffi, sqlite, util

type
  User* = object
    id*: int64
    email*, role*, state*, pwhash*, totpSecret*, prefs*: string
    totpEnabled*, caseSensitive*: bool
  AuthError* = object of CatchableError

const Roles* = ["owner", "admin", "member", "guest"]

proc rowToUser(r: Row): User =
  User(id: parseBiggestInt(r[0]), email: r[1], role: r[2], state: r[3], pwhash: r[4],
       totpSecret: r[5], totpEnabled: r[6] == "1", caseSensitive: r[7] == "1", prefs: r[8])

const UserCols = "id,email,role,state,COALESCE(pwhash,''),COALESCE(totp_secret,''),totp_enabled,case_sensitive,prefs"

proc validEmail*(e: string): bool =
  let at = e.find('@')
  at > 0 and at == e.rfind('@') and e.len <= 254 and '.' in e[at+1 .. ^1] and
    not e.contains({' ', '\0', '\n', '\r', '/', '\\'}) and e[^1] != '.'

proc userByEmail*(db: Db, email: string): (bool, User) =
  let r = db.one("SELECT " & UserCols & " FROM users WHERE email=?", ps email.strip())
  if r.len == 0: (false, User()) else: (true, rowToUser(r))

proc userById*(db: Db, id: int64): (bool, User) =
  let r = db.one("SELECT " & UserCols & " FROM users WHERE id=?", ps $id)
  if r.len == 0: (false, User()) else: (true, rowToUser(r))

proc listUsers*(db: Db): seq[User] =
  for r in db.query("SELECT " & UserCols & " FROM users ORDER BY id"): result.add rowToUser(r)

proc formatCode*(raw: string): string =
  for i, c in raw:
    if i > 0 and i mod 4 == 0: result.add '-'
    result.add c

proc normCode*(c: string): string =
  for ch in c:
    if ch notin {'-', ' '}: result.add ch.toUpperAscii
  result = result.replace('0', 'O').replace('1', 'I')   # forgiving about look-alikes

proc newCode(): string =
  # 20 base32 chars (100 bits) without 0/1 look-alikes
  b32encode(randomBytes(13))[0 ..< 20].replace('0', 'O').replace('1', 'I')

proc createInvite*(db: Db, userId: int64, ttlMin: int): string =
  ## returns the human-readable one-time code; only its hash is stored
  let raw = newCode()
  db.exec("UPDATE invites SET used=1 WHERE user_id=? AND used=0", pi userId)
  db.exec("INSERT INTO invites(user_id,code_hash,expires) VALUES(?,?,?)",
          pi userId, ps sha256Hex(raw), pi(nowSec() + ttlMin * 60))
  formatCode(raw)

proc addUser*(db: Db, email, role: string, ttlMin: int): (int64, string) =
  let e = email.strip()
  if not validEmail(e): raise newException(AuthError, "invalid email address")
  if role notin Roles: raise newException(AuthError, "role must be one of owner|admin|member|guest")
  if db.scalarInt("SELECT COUNT(*) FROM users WHERE email=?", ps e) > 0:
    raise newException(AuthError, "user already exists")
  db.exec("INSERT INTO users(email,role,state,created) VALUES(?,?,'invited',?)", ps e, ps role, pi nowSec())
  let id = db.lastId()
  (id, createInvite(db, id, ttlMin))

proc validatePassword*(pw: string) =
  if pw.len < 10: raise newException(AuthError, "password must be at least 10 characters")
  if pw.len > 512: raise newException(AuthError, "password too long")

proc redeemInvite*(db: Db, email, code, password: string): User =
  validatePassword(password)
  let (ok, u) = db.userByEmail(email)
  let h = sha256Hex(normCode(code))
  # identical error for every failure mode: no user enumeration
  let bad = newException(AuthError, "invalid or expired invite")
  if not ok or u.state != "invited": raise bad
  let r = db.one("SELECT id,expires FROM invites WHERE user_id=? AND code_hash=? AND used=0", pi u.id, ps h)
  if r.len == 0 or parseBiggestInt(r[1]) < nowSec(): raise bad
  let pwh = hashPassword(password)
  db.transaction:
    db.exec("UPDATE invites SET used=1 WHERE id=?", ps r[0])
    db.exec("UPDATE users SET pwhash=?, state='active' WHERE id=?", ps pwh, pi u.id)
  db.userById(u.id)[1]

# ---- TOTP (RFC 6238, SHA-1, 6 digits, 30 s) --------------------------------------
proc totpAt(secret: string, counter: int64): string =
  var msg = newString(8)
  for i in 0 .. 7: msg[7 - i] = chr(int((counter shr (8 * i)) and 255))
  let h = hmacSha1(secret, msg)
  let o = int(h[19] and 0xf)
  let bin = (uint32(h[o] and 0x7f) shl 24) or (uint32(h[o+1]) shl 16) or (uint32(h[o+2]) shl 8) or uint32(h[o+3])
  align($(bin mod 1_000_000'u32), 6, '0')

proc totpVerify*(secretB32, code: string): bool =
  let s = b32decode(secretB32)
  let c = nowSec() div 30
  for d in -1 .. 1:
    if ctEq(totpAt(s, c + d), code.strip()): return true
  false

proc totpNow*(secretB32: string): string = totpAt(b32decode(secretB32), nowSec() div 30)
proc newTotpSecret*(): string = b32encode(randomBytes(20))

# ---- sessions ----------------------------------------------------------------------
type Session* = object
  id*, userId*, deviceId*: int64
  kind*, csrf*: string
  user*: User

const WebTtl = 12 * 3600
const AccessTtl = 3600
const RefreshTtl = 30 * 24 * 3600

proc createSession*(db: Db, userId: int64, kind: string, deviceId = 0'i64, ip = ""):
    tuple[token, refresh, csrf: string] =
  result.token = randomHex(32)
  result.csrf = randomHex(16)
  var refreshHash = pnull()
  var refExp = 0'i64
  if kind == "client":
    result.refresh = randomHex(32)
    refreshHash = ps sha256Hex(result.refresh)
    refExp = nowSec() + RefreshTtl
  db.exec("INSERT INTO sessions(user_id,kind,token_hash,refresh_hash,device_id,csrf,created,expires,refresh_expires,ip) VALUES(?,?,?,?,?,?,?,?,?,?)",
          pi userId, ps kind, ps sha256Hex(result.token), refreshHash, pi deviceId, ps result.csrf,
          pi nowSec(), pi(nowSec() + (if kind == "web": WebTtl else: AccessTtl)), pi refExp, ps ip)
  db.exec("UPDATE users SET last_login=? WHERE id=?", pi nowSec(), pi userId)

proc lookupSession*(db: Db, token: string): (bool, Session) =
  if token.len < 32 or token.len > 200: return (false, Session())
  let r = db.one("SELECT id,user_id,kind,COALESCE(device_id,0),csrf,expires FROM sessions WHERE token_hash=?", ps sha256Hex(token))
  if r.len == 0 or parseBiggestInt(r[5]) < nowSec(): return (false, Session())
  let (ok, u) = db.userById(parseBiggestInt(r[1]))
  if not ok or u.state != "active": return (false, Session())
  if parseBiggestInt(r[3]) != 0:
    # device-bound: a revoked device kills its sessions immediately
    if db.scalarInt("SELECT revoked FROM devices WHERE id=?", ps r[3]) != 0: return (false, Session())
  (true, Session(id: parseBiggestInt(r[0]), userId: u.id, kind: r[2], deviceId: parseBiggestInt(r[3]), csrf: r[4], user: u))

proc deleteSession*(db: Db, id: int64) = db.exec("DELETE FROM sessions WHERE id=?", pi id)

proc rotateRefresh*(db: Db, refresh: string): (bool, tuple[token, refresh: string], int64) =
  ## refresh-token rotation: the presented token is single use
  let h = sha256Hex(refresh)
  let r = db.one("SELECT id,user_id,COALESCE(device_id,0),refresh_expires FROM sessions WHERE refresh_hash=?", ps h)
  if r.len == 0 or parseBiggestInt(r[3]) < nowSec(): return (false, ("", ""), 0)
  let uid = parseBiggestInt(r[1]); let did = parseBiggestInt(r[2])
  if did != 0 and db.scalarInt("SELECT revoked FROM devices WHERE id=?", pi did) != 0: return (false, ("", ""), 0)
  db.exec("DELETE FROM sessions WHERE id=?", ps r[0])
  let s = db.createSession(uid, "client", did)
  (true, (s.token, s.refresh), uid)

proc purgeExpired*(db: Db) =
  let n = nowSec()
  db.exec("DELETE FROM sessions WHERE expires<? AND refresh_expires<?", pi n, pi n)
  db.exec("DELETE FROM pair_tokens WHERE expires<?", pi n)
  db.exec("DELETE FROM invites WHERE expires<? AND used=1", pi n)

# ---- app passwords for WebDAV / basic-auth-only clients ---------------------------------
proc createAppPassword*(db: Db, userId: int64, name: string): string =
  let pw = "od-" & randomHex(16)
  db.exec("INSERT INTO app_passwords(user_id,name,hash,created) VALUES(?,?,?,?)",
          pi userId, ps name, ps sha256Hex(pw), pi nowSec())
  pw

proc checkAppPassword*(db: Db, userId: int64, pw: string): bool =
  pw.startsWith("od-") and db.scalarInt("SELECT COUNT(*) FROM app_passwords WHERE user_id=? AND hash=?", pi userId, ps sha256Hex(pw)) > 0

# ---- devices & pairing ---------------------------------------------------------------------
proc createPairToken*(db: Db, userId: int64, ttlSec = 600): string =
  ## 16 base32 chars = 80 bits. The secret is never sent over the wire: the client
  ## proves knowledge via an HMAC bound to the TLS certificate it sees (see pairing in opend).
  let t = b32encode(randomBytes(10))
  db.exec("UPDATE pair_tokens SET used=1 WHERE user_id=? AND used=0", pi userId)
  db.exec("INSERT INTO pair_tokens(user_id,secret,expires) VALUES(?,?,?)", pi userId, ps t, pi(nowSec() + ttlSec))
  t

proc activePairTokens*(db: Db): seq[(int64, int64, string)] =
  for r in db.query("SELECT id,user_id,secret FROM pair_tokens WHERE used=0 AND expires>? AND attempts<5", pi nowSec()):
    result.add (parseBiggestInt(r[0]), parseBiggestInt(r[1]), r[2])

proc registerDevice*(db: Db, userId: int64, name, fp: string): int64 =
  db.exec("INSERT INTO devices(user_id,name,cert_fp,created) VALUES(?,?,?,?)", pi userId, ps name, ps fp, pi nowSec())
  db.lastId()

proc deviceByFp*(db: Db, fp: string): (int64, int64, bool) =
  ## (deviceId, userId, revoked); id 0 when unknown
  let r = db.one("SELECT id,user_id,revoked FROM devices WHERE cert_fp=?", ps fp)
  if r.len == 0: (0'i64, 0'i64, true) else: (parseBiggestInt(r[0]), parseBiggestInt(r[1]), r[2] == "1")

proc revokeDevice*(db: Db, id: int64) =
  db.exec("UPDATE devices SET revoked=1 WHERE id=?", pi id)
  db.exec("DELETE FROM sessions WHERE device_id=?", pi id)
