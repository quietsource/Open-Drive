## Authentication, sessions, pairing, rate limits, CSRF.
import std/[asyncdispatch, json, strutils, tables, base64, os]
import ../odcore/[sqlite, identity, util, ffi, pki, tree, config, schema, setup]
import http, state

var dummyHash = ""
proc clientIp*(r: Request): string = r.conn.peerIp

proc jstr(n: JsonNode, k: string): string =
  if n.kind == JObject and n.hasKey(k) and n[k].kind == JString: n[k].getStr() else: ""

proc parseJsonBody*(r: Request): Future[JsonNode] {.async.} =
  let body = await r.readBody(1_000_000)
  if body.len == 0: return newJObject()
  try: result = parseJson(body)
  except JsonParsingError: raise httpErr(400, "invalid JSON")
  if result.kind != JObject: raise httpErr(400, "JSON object expected")

proc userJson*(u: User): JsonNode =
  %*{"id": u.id, "email": u.email, "role": u.role, "totp": u.totpEnabled,
     "caseSensitive": u.caseSensitive, "prefs": (try: parseJson(u.prefs) except CatchableError: newJObject())}

proc setWebSession(r: Request, uid: int64) =
  let s = app.db.createSession(uid, "web", 0, clientIp(r))
  r.setCookies.add cookieHeader("od_session", s.token, 12 * 3600)
  r.setCookies.add cookieHeader("od_csrf", s.csrf, 12 * 3600, httpOnly = false)

proc isMutating(m: string): bool = m notin ["GET", "HEAD", "OPTIONS"]

proc authenticate*(r: Request, allowBasic = false) =
  ## populates r.session / r.authed, enforcing device binding, revocation and CSRF
  if r.authed: return
  # 1. device certificate (mTLS). A cert that does not chain to our CA never gets here
  #    (handshake fails); a revoked/unknown one is refused before any request is served.
  if r.conn.certFp.len > 0:
    let (did, uid, revoked) = app.db.deviceByFp(r.conn.certFp)
    if did == 0 or revoked: raise httpErr(403, "device revoked")
    r.deviceId = did; r.userIdFromCert = uid
    app.db.exec("UPDATE devices SET last_seen=? WHERE id=?", pi nowSec(), pi did)
  let authz = r.header("authorization")
  if authz.toLowerAscii.startsWith("bearer "):
    let (ok, s) = app.db.lookupSession(authz[7 .. ^1].strip())
    if not ok: raise httpErr(401, "invalid or expired token")
    if s.deviceId != 0 and s.deviceId != r.deviceId: raise httpErr(401, "token is bound to another device")
    r.session = s; r.authed = true; r.sessionVia = "bearer"; return
  if r.cookies.hasKey("od_session"):
    let (ok, s) = app.db.lookupSession(r.cookies["od_session"])
    if ok and s.kind == "web":
      if isMutating(r.meth):
        let hdr = r.header("x-od-csrf")
        if hdr.len == 0 or not ctEq(hdr, s.csrf) or not ctEq(hdr, r.cookies.getOrDefault("od_csrf", "")):
          raise httpErr(403, "CSRF check failed")
        let origin = r.header("origin")
        if origin.len > 0 and origin.split("://")[^1] != r.header("host"):
          raise httpErr(403, "cross-origin request refused")
      if app.cfg.requireTotp and not s.user.totpEnabled and not r.path.startsWith("/api/v1/auth/") and r.path != "/api/v1/me":
        raise httpErr(403, "two-factor authentication must be set up before using Open Drive (Settings → Security)")
      r.session = s; r.authed = true; r.sessionVia = "cookie"; return
  if allowBasic and authz.toLowerAscii.startsWith("basic "):
    var dec = ""
    try: dec = base64.decode(authz[6 .. ^1].strip()) except CatchableError: discard
    let i = dec.find(':')
    if i > 0:
      let email = dec[0 ..< i]; let pw = dec[i+1 .. ^1]
      if rateLimited("basic-ip:" & clientIp(r), 60, 300) or rateLimited("basic-id:" & email.toLowerAscii, 20, 300):
        raise httpErr(429, "too many attempts")
      let (ok, u) = app.db.userByEmail(email)
      if ok and u.state == "active" and u.role != "":
        if app.db.checkAppPassword(u.id, pw) or (not u.totpEnabled and not app.cfg.requireTotp and verifyPassword(u.pwhash, pw)):
          r.session = Session(userId: u.id, user: u, kind: "basic"); r.authed = true; r.sessionVia = "basic"
          rateReset("basic-id:" & email.toLowerAscii)
          return
      audit("auth.basic.fail", email, clientIp(r))
  raise httpErr(401, "authentication required")

proc requireAdmin*(r: Request) =
  if not r.admin and not app.cfg.adminFromLan: raise httpErr(404, "not found")   # by default the admin API only exists on the loopback listener
  authenticate(r)
  if r.session.user.role notin ["owner", "admin"]: raise httpErr(403, "admin role required")

proc loginInner(r: Request, email, password, totp: string): (bool, User) =
  let ip = clientIp(r)
  if rateLimited("login-ip:" & ip, 40, 300) or rateLimited("login-id:" & email.toLowerAscii, 10, 300):
    raise httpErr(429, "too many attempts, try again in a few minutes")
  let (ok, u) = app.db.userByEmail(email)
  # always spend an argon2 verification so timing does not reveal whether an email exists
  if dummyHash.len == 0: dummyHash = hashPassword(randomHex(16))
  let pwOk = verifyPassword(if ok and u.pwhash.len > 0: u.pwhash else: dummyHash, password)
  if not (ok and pwOk and u.state == "active"):
    audit("auth.login.fail", email, ip)
    return (false, User())
  if u.totpEnabled:
    if totp.len == 0: raise httpErr(401, "totp required")
    if not totpVerify(u.totpSecret, totp):
      audit("auth.totp.fail", email, ip)
      return (false, User())
  elif app.cfg.requireTotp and r.path != "/api/v1/auth/login":
    discard
  rateReset("login-id:" & email.toLowerAscii)
  audit("auth.login", email, ip)
  return (true, u)

proc handleAuth*(r: Request, sub: string) {.async.} =
  case sub
  of "invite/redeem":
    if r.meth != "POST": raise httpErr(405, "POST only")
    let b = await parseJsonBody(r)
    let ip = clientIp(r)
    if rateLimited("redeem-ip:" & ip, 20, 600) or rateLimited("redeem-id:" & jstr(b, "email").toLowerAscii, 8, 600):
      raise httpErr(429, "too many attempts")
    var u: User
    try: u = app.db.redeemInvite(jstr(b, "email"), jstr(b, "code"), jstr(b, "password"))
    except AuthError as e:
      audit("auth.invite.fail", jstr(b, "email"), ip)
      raise httpErr(400, e.msg)
    audit("auth.invite.redeem", u.email, ip)
    setWebSession(r, u.id)
    await r.respondJson(200, $(%*{"user": userJson(u)}))
  of "login":
    if r.meth != "POST": raise httpErr(405, "POST only")
    let b = await parseJsonBody(r)
    let (ok, u) = loginInner(r, jstr(b, "email"), jstr(b, "password"), jstr(b, "totp"))
    if not ok: raise httpErr(401, "invalid email, password or code")
    if b.hasKey("client") and b["client"].getBool():
      # native clients: bearer tokens bound to the presenting device certificate
      if r.conn.certFp.len == 0: raise httpErr(400, "client login requires a paired device certificate")
      let (did, duid, revoked) = app.db.deviceByFp(r.conn.certFp)
      if did == 0 or revoked or duid != u.id: raise httpErr(403, "this device is not paired to that account")
      let s = app.db.createSession(u.id, "client", did, clientIp(r))
      await r.respondJson(200, $(%*{"access_token": s.token, "refresh_token": s.refresh, "expires_in": 3600, "user": userJson(u)}))
    else:
      setWebSession(r, u.id)
      let csrf = r.setCookies[^1].split(';')[0].split('=')[1]
      await r.respondJson(200, $(%*{"user": userJson(u), "csrf": csrf, "admin": r.admin}))
  of "refresh":
    if r.meth != "POST": raise httpErr(405, "POST only")
    let b = await parseJsonBody(r)
    if rateLimited("refresh-ip:" & clientIp(r), 60, 300): raise httpErr(429, "too many attempts")
    let (ok, toks, _) = app.db.rotateRefresh(jstr(b, "refresh_token"))
    if not ok: raise httpErr(401, "invalid refresh token")
    await r.respondJson(200, $(%*{"access_token": toks.token, "refresh_token": toks.refresh, "expires_in": 3600}))
  of "session":
    if r.meth == "DELETE":
      authenticate(r)
      app.db.deleteSession(r.session.id)
      r.setCookies.add cookieHeader("od_session", "", 0)
      r.setCookies.add cookieHeader("od_csrf", "", 0, false)
      audit("auth.logout", r.session.user.email, clientIp(r))
      await r.respondJson(200, "{\"ok\":true}")
    else:
      var ok = false
      try: authenticate(r); ok = true
      except HttpError as e:
        if e.status == 403: raise
      if ok:
        await r.respondJson(200, $(%*{"authenticated": true, "user": userJson(r.session.user), "csrf": r.session.csrf,
                                       "admin": (r.admin or app.cfg.adminFromLan) and r.session.user.role in ["owner", "admin"], "instance": app.cfg.instanceName,
                                       "adminBrowse": adminBrowseOn() and (r.admin or app.cfg.adminFromLan) and r.session.user.role in ["owner", "admin"],
                                       "requireTotp": app.cfg.requireTotp, "needs2fa": app.cfg.requireTotp and not r.session.user.totpEnabled}))
      else:
        await r.respondJson(200, $(%*{"authenticated": false, "instance": app.cfg.instanceName, "admin": r.admin, "setupNeeded": userCount(app.db) == 0}))
  of "password":
    authenticate(r)
    let b = await parseJsonBody(r)
    let u = r.session.user
    if rateLimited("pw-id:" & $u.id, 10, 600): raise httpErr(429, "too many attempts")
    if not verifyPassword(u.pwhash, jstr(b, "old")): raise httpErr(403, "current password is wrong")
    try: validatePassword(jstr(b, "new")) except AuthError as e: raise httpErr(400, e.msg)
    app.db.exec("UPDATE users SET pwhash=? WHERE id=?", ps hashPassword(jstr(b, "new")), pi u.id)
    app.db.exec("DELETE FROM sessions WHERE user_id=? AND id!=?", pi u.id, pi r.session.id)
    audit("auth.password", u.email, clientIp(r))
    await r.respondJson(200, "{\"ok\":true}")
  of "totp/setup":
    authenticate(r)
    let secret = newTotpSecret()
    app.db.exec("UPDATE users SET totp_secret=?, totp_enabled=0 WHERE id=?", ps secret, pi r.session.user.id)
    await r.respondJson(200, $(%*{"secret": secret, "uri": "otpauth://totp/" & urlEncodePath(app.cfg.instanceName) & ":" &
                                  urlEncodePath(r.session.user.email) & "?secret=" & secret & "&issuer=" & urlEncodePath(app.cfg.instanceName)}))
  of "totp/enable":
    authenticate(r)
    let b = await parseJsonBody(r)
    let (_, u) = app.db.userById(r.session.user.id)
    if u.totpSecret.len == 0 or not totpVerify(u.totpSecret, jstr(b, "code")): raise httpErr(400, "code does not match")
    app.db.exec("UPDATE users SET totp_enabled=1 WHERE id=?", pi u.id)
    audit("auth.totp.enable", u.email, clientIp(r))
    await r.respondJson(200, "{\"ok\":true}")
  of "totp/disable":
    authenticate(r)
    let b = await parseJsonBody(r)
    if app.cfg.requireTotp: raise httpErr(403, "2FA is required by the administrator")
    if not verifyPassword(r.session.user.pwhash, jstr(b, "password")): raise httpErr(403, "password is wrong")
    app.db.exec("UPDATE users SET totp_enabled=0, totp_secret=NULL WHERE id=?", pi r.session.user.id)
    await r.respondJson(200, "{\"ok\":true}")
  of "app-password":
    authenticate(r)
    if r.meth == "POST":
      let b = await parseJsonBody(r)
      let name = jstr(b, "name")
      let pw = app.db.createAppPassword(r.session.user.id, if name.len > 0: name else: "app")
      await r.respondJson(200, $(%*{"password": pw, "note": "shown once"}))
    elif r.meth == "DELETE":
      app.db.exec("DELETE FROM app_passwords WHERE user_id=? AND id=?", pi r.session.user.id, ps r.query.getOrDefault("id"))
      await r.respondJson(200, "{\"ok\":true}")
    else:
      var arr = newJArray()
      for row in app.db.query("SELECT id,name,created FROM app_passwords WHERE user_id=?", pi r.session.user.id):
        arr.add %*{"id": parseInt(row[0]), "name": row[1], "created": parseInt(row[2])}
      await r.respondJson(200, $arr)
  else: raise httpErr(404, "not found")

# ---- device pairing (TLS only; no prior trust assumed) -------------------------------------
proc leafFp(r: Request): string =
  if r.admin: app.adminFp else: app.hostFp

proc proof(secret, tag, nonce, fp: string): string = toHex(hmacSha256(secret, tag & "|" & nonce & "|" & fp))

proc pairUri*(host: string, token: string): string =
  "opendrive://pair?host=" & host & "&port=" & $app.cfg.portTls & "&fp=" & app.caFp & "&tok=" & token

proc handlePair*(r: Request, sub: string) {.async.} =
  if r.plain: raise httpErr(404, "not found")
  case sub
  of "hello":
    ## server proves it knows the pairing secret *bound to the certificate on this very
    ## connection*; a man-in-the-middle with a different leaf cannot produce this.
    if rateLimited("pair-ip:" & clientIp(r), 30, 300): raise httpErr(429, "slow down")
    let b = await parseJsonBody(r)
    let nonce = jstr(b, "nonce")
    if nonce.len < 16 or nonce.len > 128: raise httpErr(400, "nonce too short")
    var proofs = newJArray()
    for (id, uid, secret) in activePairTokens(app.db):
      proofs.add %proof(secret, "od-pair-srv", nonce, leafFp(r))
    await r.respondJson(200, $(%*{"proofs": proofs, "instance": app.cfg.instanceName}))
  of "ca":
    # only meaningful after the client has verified the hello proof
    await r.respond(200, readFile(app.pp.caPem), "application/x-pem-file")
  of "complete":
    if rateLimited("pair-complete-ip:" & clientIp(r), 10, 300): raise httpErr(429, "slow down")
    let b = await parseJsonBody(r)
    let nonce = jstr(b, "nonce"); let given = jstr(b, "proof")
    var matched: (int64, int64, string)
    var found = false
    for t in activePairTokens(app.db):
      if ctEq(proof(t[2], "od-pair-cli", nonce, leafFp(r)), given): matched = t; found = true; break
    if not found:
      app.db.exec("UPDATE pair_tokens SET attempts=attempts+1 WHERE used=0")   # 5 strikes kills every live code
      audit("pair.fail", "", clientIp(r))
      raise httpErr(403, "pairing code not accepted")
    app.db.exec("UPDATE pair_tokens SET used=1 WHERE id=?", pi matched[0])
    let (_, u) = app.db.userById(matched[1])
    var name = jstr(b, "name")
    if name.len == 0 or name.len > 80: name = "device"
    let dev = issueDeviceCert(app.pp, name)
    let did = app.db.registerDevice(u.id, name, dev.fp)
    let s = app.db.createSession(u.id, "client", did, clientIp(r))
    audit("pair.ok", u.email, clientIp(r), name)
    await r.respondJson(200, $(%*{"device_id": did, "cert_pem": dev.certPem, "key_pem": dev.keyPem,
        "ca_pem": readFile(app.pp.caPem), "access_token": s.token, "refresh_token": s.refresh, "user": userJson(u)}))
  of "token":
    # an authenticated user mints a pairing code for their own account
    authenticate(r)
    if r.meth != "POST": raise httpErr(405, "POST only")
    let t = app.db.createPairToken(r.session.user.id)
    let host = r.header("host").split(':')[0]
    await r.respondJson(200, $(%*{"code": formatCode(t), "uri": pairUri(host, t), "expires_in": 600, "ca_fingerprint": app.caFp}))
  else: raise httpErr(404, "not found")

# ---- first-run setup: create the owner from the browser ----------------------------------------
proc handleSetup*(r: Request) {.async.} =
  ## Available only while the instance has no users. From the loopback admin listener no code is
  ## needed; from the LAN the one-time code printed on the host's console/log is required.
  let needed = userCount(app.db) == 0
  if r.meth == "GET":
    await r.respondJson(200, $(%*{"needed": needed, "codeRequired": not r.admin, "defaultFolder": app.cfg.filesDir & "/<your email>"})); return
  if r.meth != "POST": raise httpErr(405, "GET or POST")
  if not needed: raise httpErr(409, "already set up")
  let ip = clientIp(r)
  if rateLimited("setup-ip:" & ip, 10, 600): raise httpErr(429, "too many attempts")
  let b = await parseJsonBody(r)
  if not r.admin and not setupCodeOk(app.db, jstr(b, "code")):
    audit("setup.fail", jstr(b, "email"), ip)
    raise httpErr(403, "setup code not accepted — it is printed in the host's console / log")
  var u: User
  let folder = jstr(b, "folder").strip()
  if folder.len > 0:
    let err = validateLibraryRoot(app.db, 0, folder)
    if err.len > 0: raise httpErr(400, err)
  try: u = createOwner(app.db, jstr(b, "email"), jstr(b, "password"))
  except AuthError as e: raise httpErr(if e.msg == "already set up": 409 else: 400, e.msg)
  if folder.len > 0: (try: app.db.setLibraryRoot(u.id, folder) except TreeError as e: raise httpErr(e.code, e.msg))
  audit("setup.owner", u.email, ip)
  setWebSession(r, u.id)
  await r.respondJson(200, $(%*{"user": userJson(u)}))
