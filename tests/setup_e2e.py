#!/usr/bin/env python3
"""Zero-config first run: no config file, no `odctl init`. Start the binary, set up from a browser-like client."""
import os, re, shutil, subprocess, sys, tempfile, time, http.client, ssl, json
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
passed = failed = 0
def check(n, c, x=""):
    global passed, failed
    if c: passed += 1; print(f"  ok   {n}")
    else: failed += 1; print(f"  FAIL {n} {x}")

def run(label, admin_first):
    tmp = tempfile.mkdtemp(prefix="od-setup-")
    env = dict(os.environ, OPENDRIVE_ROOT=tmp + "/data", OPENDRIVE_PORT_TLS="19778", OPENDRIVE_PORT_ADMIN="19779", OPENDRIVE_PORT_HTTP="19777", HOME=tmp)
    log = open(tmp + "/log", "w")
    p = subprocess.Popen([ROOT + "/bin/opend"], env=env, stderr=log, stdout=log)
    try:
        for _ in range(100):
            if os.path.exists(tmp + "/data/certs/host.pem") and "FIRST-TIME SETUP" in open(tmp + "/log").read(): break
            time.sleep(0.1)
        text = open(tmp + "/log").read()
        print(f"== {label}")
        check("starts with no config and no init (auto-creates CA + certs)", os.path.exists(tmp + "/data/certs/ca.pem"), text[-300:])
        check("banner shows the address to open and a setup code", "From any device" in text and re.search(r"Setup code.*: ([A-Z0-9]{4}(-[A-Z0-9]{4}){2})", text) is not None, text)
        code = re.search(r"Setup code.*: ([A-Z0-9]{4}(?:-[A-Z0-9]{4}){2})", text).group(1)
        ctx = ssl.create_default_context(cafile=tmp + "/data/certs/ca.pem"); ctx.check_hostname = False
        def req(port, m, path, body=None):
            c = http.client.HTTPSConnection("localhost", port, context=ctx); h = {"Content-Type": "application/json"}
            c.request(m, path, body=json.dumps(body) if body is not None else None, headers=h); r = c.getresponse(); d = r.read()
            return r.status, (json.loads(d) if d else {}), r
        port = 19779 if admin_first else 19778
        s, d, _ = req(port, "GET", "/api/v1/setup"); check("setup is offered", s == 200 and d["needed"] is True and d["codeRequired"] == (not admin_first), str(d))
        s, d, _ = req(19778, "GET", "/api/v1/auth/session"); check("session says setupNeeded", d.get("setupNeeded") is True)
        if not admin_first:
            s, d, _ = req(port, "POST", "/api/v1/setup", {"email": "me@example.com", "password": "correct horse battery", "code": "AAAA-AAAA-AAAA"}); check("wrong setup code refused from the LAN", s == 403, str(d))
            s, d, _ = req(port, "POST", "/api/v1/setup", {"email": "me@example.com", "password": "correct horse battery"}); check("missing code refused from the LAN", s == 403)
        s, d, _ = req(port, "POST", "/api/v1/setup", {"email": "me@example.com", "password": "short", "code": code}); check("weak password rejected", s == 400, str(d))
        s, d, r = req(port, "POST", "/api/v1/setup", {"email": "me@example.com", "password": "correct horse battery", "code": code})
        check("owner created and signed in", s == 200 and d["user"]["role"] == "owner" and "od_session" in (r.getheader("Set-Cookie") or ""), str(d))
        s, d, _ = req(port, "POST", "/api/v1/setup", {"email": "evil@example.com", "password": "correct horse battery", "code": code}); check("setup closes after the first owner", s == 409, str(d))
        s, d, _ = req(19778, "POST", "/api/v1/auth/login", {"email": "me@example.com", "password": "correct horse battery"}); check("owner can log in normally", s == 200)
        s, d, _ = req(19778, "GET", "/api/v1/auth/session"); check("no setupNeeded afterwards", d.get("setupNeeded") in (None, False))
        check("setup code is not stored in clear", code.replace("-", "") not in subprocess.run(["strings", tmp + "/data/index.sqlite"], capture_output=True, text=True).stdout if shutil.which("strings") else True)
    finally:
        p.terminate(); p.wait(5); shutil.rmtree(tmp, ignore_errors=True)

run("first-run setup from another device (LAN, needs the printed code)", False)
def lan_admin():
    tmp = tempfile.mkdtemp(prefix="od-lanadm-")
    env = dict(os.environ, OPENDRIVE_ROOT=tmp + "/data", OPENDRIVE_PORT_TLS="19778", OPENDRIVE_PORT_ADMIN="19779", OPENDRIVE_PORT_HTTP="19777", HOME=tmp, OPENDRIVE_ADMIN_FROM_LAN="1")
    log = open(tmp + "/log", "w"); p = subprocess.Popen([ROOT + "/bin/opend"], env=env, stderr=log, stdout=log)
    try:
        for _ in range(100):
            if "FIRST-TIME SETUP" in open(tmp + "/log").read(): break
            time.sleep(0.1)
        code = re.search(r"Setup code.*: ([A-Z0-9]{4}(?:-[A-Z0-9]{4}){2})", open(tmp + "/log").read()).group(1)
        ctx = ssl.create_default_context(cafile=tmp + "/data/certs/ca.pem"); ctx.check_hostname = False
        ck = {}
        def req(m, path, body=None):
            c = http.client.HTTPSConnection("localhost", 19778, context=ctx); h = {"Content-Type": "application/json"}
            if ck: h["Cookie"] = "; ".join(f"{k}={v}" for k, v in ck.items()); h["X-OD-CSRF"] = ck.get("od_csrf", "")
            c.request(m, path, body=json.dumps(body) if body is not None else None, headers=h); r = c.getresponse(); d = r.read()
            for sc in r.msg.get_all("Set-Cookie") or []: k, _, v = sc.split(";")[0].partition("="); ck[k] = v
            return r.status, (json.loads(d) if d else {})
        print("== opt-in: administer from any device (headless host / container / VM)")
        req("POST", "/api/v1/setup", {"email": "me@example.com", "password": "correct horse battery", "code": code})
        s, d = req("GET", "/api/v1/auth/session"); check("session offers the admin panel on the LAN listener", d.get("admin") is True, str(d))
        s, d = req("POST", "/api/v1/admin/users", {"email": "friend@example.com", "role": "member"}); check("owner adds an email from a remote browser", s == 201 and d["invite_code"], str(d))
    finally:
        p.terminate(); p.wait(5); shutil.rmtree(tmp, ignore_errors=True)

run("first-run setup on the host itself (loopback, no code)", True)
lan_admin()
print(f"\n{passed} passed, {failed} failed"); sys.exit(1 if failed else 0)
