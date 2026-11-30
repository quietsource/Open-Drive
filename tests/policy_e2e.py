#!/usr/bin/env python3
"""Policy features that need non-default config: SMTP invite delivery (against a fake server) and require_totp."""
import os, re, shutil, socket, subprocess, sys, threading, time, hmac, hashlib, struct, base64
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, check, PORT, APORT, TMP

mails = []
def fake_smtp(port):
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(("127.0.0.1", port)); srv.listen(5)
    def serve():
        while True:
            c, _ = srv.accept(); f = c.makefile("rwb", buffering=0)
            def w(s): f.write((s + "\r\n").encode())
            w("220 fake ESMTP")
            data = False; body = []
            for raw in f:
                line = raw.decode().rstrip("\r\n")
                if data:
                    if line == ".": mails.append("\n".join(body)); data = False; w("250 queued")
                    else: body.append(line)
                    continue
                cmd = line.split(" ")[0].upper()
                if cmd == "EHLO": w("250 fake")
                elif cmd in ("MAIL", "RCPT"): w("250 ok")
                elif cmd == "DATA": data = True; w("354 go")
                elif cmd == "QUIT": w("221 bye"); break
                else: w("250 ok")
            c.close()
    threading.Thread(target=serve, daemon=True).start()

def totp(secret_b32):
    key = base64.b32decode(secret_b32 + "=" * (-len(secret_b32) % 8)); c = int(time.time() // 30)
    h = hmac.new(key, struct.pack(">Q", c), hashlib.sha1).digest(); o = h[19] & 15
    return f"{(struct.unpack('>I', h[o:o+4])[0] & 0x7fffffff) % 1000000:06d}"

def main():
    fake_smtp(25)
    srv, invite = e2e.boot(extra="smtp_host=\"127.0.0.1\"\nsmtp_port=25\nsmtp_from=\"drive@example.local\"\n[security]\nrequire_totp=true\n")
    try:
        adm = Client(port=APORT)
        # the owner has no TOTP yet: web session must be limited to setting it up
        s, _ = adm.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        check("owner redeems invite", s == 200)
        s, d = adm.j("GET", "/api/v1/tree/"); check("require_totp: API refused until 2FA is set up", s == 403 and "two-factor" in d["error"], str(d))
        s, d = adm.j("GET", "/api/v1/auth/session"); check("session reports needs2fa", d.get("needs2fa") is True)
        s, d = adm.j("POST", "/api/v1/auth/totp/setup"); secret = d["secret"]
        s, _ = adm.j("POST", "/api/v1/auth/totp/enable", json_body={"code": "000000"}); check("wrong TOTP code rejected", s == 400)
        s, _ = adm.j("POST", "/api/v1/auth/totp/enable", json_body={"code": totp(secret)}); check("TOTP enabled with a valid code", s == 200)
        s, d = adm.j("GET", "/api/v1/tree/"); check("API works once 2FA is on", s == 200, str(d))
        s, _ = adm.j("POST", "/api/v1/auth/totp/disable", json_body={"password": "correct horse battery"}); check("2FA cannot be disabled when required", s == 403)
        b = Client(port=APORT); s, d = b.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery"}); check("login without code asks for TOTP", s == 401 and "totp" in d["error"].lower())
        s, d = b.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery", "totp": "123456"}); check("login with wrong TOTP refused", s == 401)
        s, d = b.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery", "totp": totp(secret)}); check("login with valid TOTP", s == 200)
        # SMTP invite
        s, d = b.j("POST", "/api/v1/admin/users", json_body={"email": "carol@example.com", "role": "member"})
        check("invite e-mail delivered via SMTP", s == 201 and d["emailed"] is True and len(mails) == 1, str(d))
        body = mails[0] if mails else ""
        check("e-mail carries a magic link and the one-time code", "carol@example.com" in body and "/invite?email=carol%40example.com&code=" in body.replace("=\n", "") or ("/invite?email=carol" in body), body[:300])
        check("e-mail contains the invite code", d["invite_code"] in body)
    finally:
        srv.terminate(); srv.wait(5); shutil.rmtree(TMP, ignore_errors=True)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed"); sys.exit(1 if e2e.failed else 0)
main()
