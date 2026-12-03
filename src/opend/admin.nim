## Admin API. Only reachable through the loopback-only listener (r.admin); roles owner/admin.
import std/[asyncdispatch, json, strutils, os, nativesockets, tables]
import ../odcore/[sqlite, identity, util, gc, netif, tlsutil, config, tree]
import http, state, auth, mail

proc hostLabel*(): string =
  var h = getHostname().toLowerAscii.replace(".local", "")
  for c in h.mitems:
    if c notin {'a'..'z', '0'..'9', '-'}: c = '-'
  if h.len == 0: "opendrive" else: h

proc inviteLink(email, code: string): string =
  let host = if app.cfg.publicHost.len > 0: app.cfg.publicHost else: hostLabel() & ".local"
  "https://" & host & ":" & $app.cfg.portTls & "/invite?email=" & urlEncodePath(email) & "&code=" & urlEncodePath(code)

proc userRow(u: User): JsonNode =
  %*{"id": u.id, "email": u.email, "role": u.role, "state": u.state, "totp": u.totpEnabled,
     "folder": (try: libRoot(app.db, u.id) except CatchableError: ""), "folder_custom": app.db.scalarInt("SELECT root!='' FROM users WHERE id=?", pi u.id) == 1,
     "folder_online": libOnline(app.db, u.id)}

proc ownerCount(): int64 = app.db.scalarInt("SELECT COUNT(*) FROM users WHERE role='owner' AND state!='disabled'")

proc handleAdmin*(r: Request, sub: string) {.async.} =
  requireAdmin(r)
  let me = r.session.user
  let ip = clientIp(r)
  case sub
  of "status":
    let counts = app.db.one("SELECT (SELECT COUNT(*) FROM users),(SELECT COUNT(*) FROM devices WHERE revoked=0),(SELECT COUNT(*) FROM nodes WHERE kind='file' AND deleted=0),(SELECT COALESCE(SUM(size),0) FROM nodes WHERE kind='file' AND deleted=0)")
    await r.respondJson(200, $(%*{"instance": app.cfg.instanceName, "version": app.version, "ca_fingerprint": app.caFp,
      "host_fingerprint": app.hostFp, "addresses": localIPv4s(), "ports": {"http": app.cfg.portHttp, "tls": app.cfg.portTls, "admin": app.cfg.portAdmin},
      "tls": {"min": "TLS1.3", "pq_hybrid": pqEnabled}, "users": parseInt(counts[0]), "devices": parseInt(counts[1]),
      "files": parseInt(counts[2]), "stored_bytes": parseBiggestInt(counts[3]), "app_data": app.cfg.root, "files_dir": app.cfg.filesDir, "smtp": app.cfg.smtpHost.len > 0,
      "hostname": hostLabel() & ".local"}))
  of "users":
    case r.meth
    of "GET":
      var a = newJArray()
      for u in app.db.listUsers(): a.add userRow(u)
      await r.respondJson(200, $(%*{"users": a}))
    of "POST":
      let b = await parseJsonBody(r)
      let email = b.getOrDefault("email").getStr()
      let role = b.getOrDefault("role").getStr("member")
      if role == "owner" and me.role != "owner": raise httpErr(403, "only an owner can create owners")
      var res: (int64, string)
      try: res = app.db.addUser(email, role, app.cfg.inviteTtlMin)
      except AuthError as e: raise httpErr(400, e.msg)
      let link = inviteLink(email, res[1])
      let mailed = sendInviteMail(app.cfg, email, link, res[1], me.email)
      audit("admin.user.add", me.email, ip, email & " " & role)
      await r.respondJson(201, $(%*{"id": res[0], "email": email, "role": role, "invite_code": res[1], "invite_link": link,
                                     "expires_in": app.cfg.inviteTtlMin * 60, "emailed": mailed}))
    of "DELETE":
      let id = r.query.getOrDefault("id", "")
      let (ok, u) = app.db.userById(try: parseBiggestInt(id) except ValueError: 0'i64)
      if not ok: raise httpErr(404, "no such user")
      if u.role == "owner" and ownerCount() <= 1: raise httpErr(409, "cannot remove the last owner")
      if u.id == me.id: raise httpErr(409, "cannot remove yourself")
      app.db.exec("DELETE FROM users WHERE id=?", pi u.id)
      audit("admin.user.delete", me.email, ip, u.email)
      await r.respondJson(200, "{\"ok\":true}")
    of "PATCH":
      let b = await parseJsonBody(r)
      let (ok, u) = app.db.userById(b.getOrDefault("id").getBiggestInt())
      if not ok: raise httpErr(404, "no such user")
      if b.hasKey("role"):
        let role = b["role"].getStr()
        if role notin Roles: raise httpErr(400, "bad role")
        if (role == "owner" or u.role == "owner") and me.role != "owner": raise httpErr(403, "owner role changes require an owner")
        if u.role == "owner" and role != "owner" and ownerCount() <= 1: raise httpErr(409, "cannot demote the last owner")
        app.db.exec("UPDATE users SET role=? WHERE id=?", ps role, pi u.id)
      if b.hasKey("folder"):
        # adopt an existing folder as this user's files, in place (no copy). Only administrators on the host's admin panel.
        try: app.db.setLibraryRoot(u.id, b["folder"].getStr())
        except TreeError as e: raise httpErr(e.code, e.msg)
      if b.hasKey("state"):
        let st = b["state"].getStr()
        if st notin ["active", "disabled"]: raise httpErr(400, "bad state")
        if u.id == me.id: raise httpErr(409, "cannot disable yourself")
        app.db.exec("UPDATE users SET state=? WHERE id=?", ps st, pi u.id)
        if st == "disabled": app.db.exec("DELETE FROM sessions WHERE user_id=?", pi u.id)
      audit("admin.user.update", me.email, ip, u.email & " " & $b)
      await r.respondJson(200, $userRow(app.db.userById(u.id)[1]))
    else: raise httpErr(405, "method not allowed")
  of "settings":
    if r.meth == "POST":
      let b = await parseJsonBody(r)
      if b.hasKey("admin_browse"):
        if me.role != "owner": raise httpErr(403, "only an owner can change who may browse everyone's files")
        let on = b["admin_browse"].getBool()
        app.db.exec("INSERT OR REPLACE INTO meta(k,v) VALUES('admin_browse', ?)", ps(if on: "1" else: "0"))
        audit("admin.settings", me.email, ip, "admin_browse=" & $on)
    await r.respondJson(200, $(%*{"admin_browse": adminBrowseOn(), "can_change": me.role == "owner"}))
  of "users/reinvite":
    let b = await parseJsonBody(r)
    let (ok, u) = app.db.userById(b.getOrDefault("id").getBiggestInt())
    if not ok: raise httpErr(404, "no such user")
    if u.state != "invited": raise httpErr(409, "user already redeemed their invite")
    let code = app.db.createInvite(u.id, app.cfg.inviteTtlMin)
    let link = inviteLink(u.email, code)
    audit("admin.user.reinvite", me.email, ip, u.email)
    await r.respondJson(200, $(%*{"invite_code": code, "invite_link": link, "emailed": sendInviteMail(app.cfg, u.email, link, code, me.email)}))
  of "devices":
    if r.meth == "DELETE":
      let id = try: parseBiggestInt(r.query.getOrDefault("id", "")) except ValueError: 0'i64
      app.db.revokeDevice(id)
      audit("admin.device.revoke", me.email, ip, $id)
      await r.respondJson(200, "{\"ok\":true}")
    else:
      var a = newJArray()
      for d in app.db.query("SELECT d.id,d.name,u.email,d.created,d.last_seen,d.revoked,d.cert_fp FROM devices d JOIN users u ON u.id=d.user_id ORDER BY d.id"):
        a.add %*{"id": parseInt(d[0]), "name": d[1], "email": d[2], "created": parseInt(d[3]), "last_seen": parseInt(d[4]), "revoked": d[5] == "1", "fingerprint": d[6]}
      await r.respondJson(200, $(%*{"devices": a}))
  of "pair":
    let b = await parseJsonBody(r)
    let (ok, u) = app.db.userById(b.getOrDefault("id").getBiggestInt())
    if not ok or u.state != "active": raise httpErr(404, "no such active user")
    let t = app.db.createPairToken(u.id)
    let host = block:
      let ips = localIPv4s()
      if ips.len > 0: ips[0] else: hostLabel() & ".local"
    audit("admin.pair.token", me.email, ip, u.email)
    await r.respondJson(200, $(%*{"code": formatCode(t), "uri": pairUri(host, t), "expires_in": 600, "ca_fingerprint": app.caFp, "host": host}))
  of "audit":
    let n = try: parseInt(r.query.getOrDefault("n", "200")) except ValueError: 200
    var lines: seq[string]
    if fileExists(app.cfg.auditPath):
      lines = readFile(app.cfg.auditPath).splitLines()
      lines = lines[max(0, lines.len - n - 1) .. ^1]
    var a = newJArray()
    for l in lines:
      if l.len > 0:
        try: a.add parseJson(l) except CatchableError: discard
    await r.respondJson(200, $(%*{"events": a}))
  of "gc":
    let res = collectGarbage(app.db)
    audit("admin.gc", me.email, ip, $res.stagedFiles & " staged, " & $res.tmpFiles & " temp, " & $res.orphanVersions & " orphan versions")
    await r.respondJson(200, $(%*{"removed_staged": res.stagedFiles, "removed_tmp": res.tmpFiles, "removed_versions": res.orphanVersions, "bytes": res.bytes}))
  else: raise httpErr(404, "not found")
