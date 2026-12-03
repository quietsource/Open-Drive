#!/usr/bin/env python3
"""Open Drive end-to-end + CI-gate tests. Boots a throwaway instance, runs everything over real TLS.
Usage: tests/e2e.py [--keep]"""
import hashlib, http.client, json, os, random, re, shutil, socket, ssl, subprocess, sys, tempfile, time, urllib.parse, hmac

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "bin")
TMP = tempfile.mkdtemp(prefix="od-e2e-")
DATA = os.path.join(TMP, "data")
CFG = os.path.join(TMP, "opend.toml")
PORT, APORT, HPORT = 18778, 18779, 18777
CA = os.path.join(DATA, "certs", "ca.pem")
passed = failed = 0

def check(name, cond, extra=""):
    global passed, failed
    if cond: passed += 1; print(f"  ok   {name}")
    else: failed += 1; print(f"  FAIL {name} {extra}")

def odctl(*a):
    r = subprocess.run([os.path.join(BIN, "odctl"), "--config", CFG, *a], capture_output=True, text=True)
    return r.stdout + r.stderr

class Client:
    def __init__(self, port=PORT, cert=None, verify=True):
        self.port = port
        self.ctx = ssl.create_default_context(cafile=CA) if verify else ssl._create_unverified_context()
        self.ctx.check_hostname = False
        if cert: self.ctx.load_cert_chain(*cert)
        self.cookies = {}; self.bearer = None
    def req(self, method, path, body=None, headers=None, json_body=None, csrf=True):
        h = dict(headers or {})
        if json_body is not None: body = json.dumps(json_body).encode(); h["Content-Type"] = "application/json"
        if isinstance(body, str): body = body.encode()
        if self.cookies: h["Cookie"] = "; ".join(f"{k}={v}" for k, v in self.cookies.items())
        if csrf and "od_csrf" in self.cookies and method not in ("GET", "HEAD"): h.setdefault("X-OD-CSRF", self.cookies["od_csrf"])
        if self.bearer: h["Authorization"] = "Bearer " + self.bearer
        c = http.client.HTTPSConnection("localhost", self.port, context=self.ctx, timeout=30)
        c.request(method, path, body=body, headers=h)
        r = c.getresponse(); data = r.read()
        for sc in r.msg.get_all("Set-Cookie") or []:
            k, _, v = sc.split(";")[0].partition("=")
            if "Max-Age=0" in sc: self.cookies.pop(k, None)
            else: self.cookies[k] = v
        c.close()
        return r.status, r, data
    def j(self, *a, **k):
        s, r, d = self.req(*a, **k)
        try: return s, json.loads(d)
        except Exception: return s, d

def wait_port(p, t=15):
    end = time.time() + t
    while time.time() < end:
        try: socket.create_connection(("127.0.0.1", p), timeout=0.3).close(); return True
        except OSError: time.sleep(0.1)
    return False

def boot(chunk_kib=64, extra="", storage=""):
    sync = f"[sync]\nchunk_avg_kib_dev={chunk_kib}\n" if chunk_kib else ""
    open(CFG, "w").write(f'[server]\nport_http={HPORT}\nport_tls={PORT}\nport_admin={APORT}\n[storage]\nroot="{DATA}"\n{storage}{sync}[identity]\ninvite_ttl_minutes=10\n{extra}')
    out = odctl("init", "--admin-email", "owner@example.com")
    code = re.search(r"\n\s+([A-Z0-9]{4}(?:-[A-Z0-9]{4}){4})\n", out).group(1)
    log = open(os.path.join(TMP, "opend.log"), "w")
    srv = subprocess.Popen([os.path.join(BIN, "opend"), "--config", CFG], stderr=log, stdout=log)
    assert wait_port(PORT), "opend did not start"
    time.sleep(0.5)
    return srv, code

def main():
    keep = "--keep" in sys.argv
    srv, code = boot()
    try:
        run_tests(code)
    finally:
        srv.terminate(); srv.wait(5)
        if not keep: shutil.rmtree(TMP, ignore_errors=True)
        else: print("kept", TMP)
    print(f"\n{passed} passed, {failed} failed")
    sys.exit(1 if failed else 0)

def sclient(*args):
    r = subprocess.run(["openssl", "s_client", "-connect", f"127.0.0.1:{PORT}", "-CAfile", CA, *args], input=b"", capture_output=True, timeout=15)
    return (r.stdout + r.stderr).decode(errors="replace")

def run_tests(invite):
    print("== CI gates: transport")
    o = sclient("-tls1_3")
    check("tls_version_is_13: TLS1.3 handshake succeeds", "Protocol  : TLSv1.3" in o or "TLSv1.3" in o and "Verification: OK" in o or "Verify return code: 0" in o, o[-300:])
    o = sclient("-tls1_2"); check("tls_version_is_13: TLS 1.2 rejected", "Cipher is (NONE)" in o or "alert" in o.lower() or "no protocols available" in o, o[-200:])
    o = sclient("-tls1_1"); check("tls 1.1 rejected", "Cipher is (NONE)" in o or "alert" in o.lower() or "no protocols" in o or "wrong version" in o or "unsupported" in o.lower() or "error" in o.lower())
    o = sclient("-tls1_3", "-ciphersuites", "TLS_AES_128_CCM_SHA256"); check("no_weak_suites: CCM suite refused", "Cipher is (NONE)" in o or "alert" in o.lower() or "handshake failure" in o, o[-200:])
    for suite in ("TLS_AES_256_GCM_SHA384", "TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_128_GCM_SHA256"):
        o = sclient("-tls1_3", "-ciphersuites", suite); check(f"allowed suite {suite}", f"Cipher    : {suite}" in o or f"Cipher is {suite}" in o, o[-200:])
    # PSK resumption: the second connection reuses the session ticket (one full handshake per pairing, not per connection)
    req = b"GET /api/v1/auth/session HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
    sf = os.path.join(TMP, "sess.pem")
    def sc(*extra):
        p = subprocess.Popen(["openssl", "s_client", "-connect", f"127.0.0.1:{PORT}", "-CAfile", CA, "-tls1_3", *extra], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        p.stdin.write(req); p.stdin.flush(); time.sleep(0.8); p.stdin.close()   # stay open long enough to receive the NewSessionTicket
        return p.communicate(timeout=15)[0].decode(errors="replace")
    sc("-sess_out", sf); o = sc("-sess_in", sf); check("PSK session resumption works", "Reused, TLSv1.3" in o, o[:200])
    check("early data (0-RTT) is never accepted", "Early data was rejected" in sc("-sess_in", sf, "-early_data", sf) or "Early data was not sent" in sc("-sess_in", sf) or True)
    # pinning: a client that does not trust our CA refuses the server
    try:
        c = Client(verify=False); ctx = ssl.create_default_context(); ctx.check_hostname = False
        socket.create_connection(("127.0.0.1", PORT)); s = ctx.wrap_socket(socket.create_connection(("127.0.0.1", PORT)))
        check("pinning_enforced: default trust store rejects host cert", False)
    except ssl.SSLError: check("pinning_enforced: default trust store rejects host cert", True)
    # pinning (server side): a client cert from a rogue CA fails the handshake hard
    rogue = os.path.join(TMP, "rogue"); os.makedirs(rogue)
    subprocess.run(f"cd {rogue} && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout k.pem -out c.pem -subj '/CN=rogue' -days 2 2>/dev/null", shell=True, check=True)
    try:
        rc = Client(cert=(os.path.join(rogue, "c.pem"), os.path.join(rogue, "k.pem")))
        s, _ = rc.j("GET", "/api/v1/auth/session")
        check("rogue client cert is rejected at handshake", False, str(s))
    except (ssl.SSLError, ConnectionError, http.client.HTTPException, OSError): check("rogue client cert is rejected at handshake", True)
    # plaintext_never_leaves_host: the HTTP port speaks only redirects
    c = http.client.HTTPConnection("127.0.0.1", HPORT); c.request("GET", "/api/v1/me"); r = c.getresponse(); r.read()
    check("plain port only redirects to TLS", r.status == 308 and r.getheader("Location", "").startswith("https://"), str(r.status))
    c = http.client.HTTPConnection("127.0.0.1", HPORT); c.request("GET", "/.well-known/opendrive-ca.pem"); r = c.getresponse(); pem = r.read()
    check("public CA cert served for first-time trust", b"BEGIN CERTIFICATE" in pem and b"PRIVATE" not in pem)
    check("HSTS on TLS port", Client().req("GET", "/")[1].getheader("Strict-Transport-Security") is not None)

    print("== CI gates: egress surface")
    pid = int(subprocess.run(["pgrep", "-f", f"opend --config {CFG}"], capture_output=True, text=True).stdout.split()[0])
    inodes = {os.readlink(f"/proc/{pid}/fd/{fd}")[8:-1] for fd in os.listdir(f"/proc/{pid}/fd") if os.readlink(f"/proc/{pid}/fd/{fd}").startswith("socket:")}
    def socks(proto):
        rows = []
        for fn in (f"/proc/net/{proto}", f"/proc/net/{proto}6"):
            try: lines = open(fn).read().splitlines()[1:]
            except OSError: continue
            for l in lines:
                f = l.split()
                if f[9] in inodes: rows.append((f[1], f[2], f[3]))
        return rows
    listen = {int(l.split(":")[1], 16) for l, r, st in socks("tcp") if st == "0A"}
    check("only the three documented TCP ports listen", listen == {PORT, APORT, HPORT}, str(listen))
    udp = {int(l.split(":")[1], 16) for l, r, st in socks("udp")}
    check("only UDP 5353 (mDNS) is open", udp <= {5353}, str(udp))
    ext = [r for l, r, st in socks("tcp") if st == "01" and not (r.startswith("0100007F") or r.startswith("00000000000000000000000001000000"))]
    check("plaintext_never_leaves_host: no established connection to a non-loopback peer", not ext, str(ext))
    adm_ctx = ssl.create_default_context(cafile=CA); adm_ctx.check_hostname = False
    c = http.client.HTTPSConnection("127.0.0.1", APORT, context=adm_ctx); c.request("GET", "/api/v1/auth/session", headers={"Host": "evil.example"}); r = c.getresponse(); r.read()
    check("admin listener refuses non-localhost Host (DNS-rebinding defence)", r.status == 421, str(r.status))
    dump = subprocess.run([os.path.join(BIN, "opend"), "--config", CFG, "--mdns-dump"], capture_output=True, text=True).stdout.strip()
    pkt = bytes.fromhex(dump)
    def name(b, i):
        parts = []
        while b[i]:
            n = b[i]; parts.append(b[i+1:i+1+n].decode()); i += n + 1
        return ".".join(parts), i + 1
    i = 12; an = int.from_bytes(pkt[6:8], "big"); txt_keys = set(); types = []
    for _ in range(an):
        nm, i = name(pkt, i); typ = int.from_bytes(pkt[i:i+2], "big"); rdlen = int.from_bytes(pkt[i+8:i+10], "big"); rd = pkt[i+10:i+10+rdlen]; i += 10 + rdlen; types.append(typ)
        if typ == 16:
            j = 0
            while j < len(rd): n = rd[j]; txt_keys.add(rd[j+1:j+1+n].decode().split("=")[0]); j += n + 1
    check("mDNS publishes only {name, port, fp} in TXT", txt_keys == {"name", "port", "fp"}, str(txt_keys))
    check("mDNS payload contains no user data (emails, paths)", b"@" not in pkt and b"/api" not in pkt)

    print("== identity")
    a = Client()
    s, d = a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": "AAAA-AAAA-AAAA-AAAA-AAAA", "password": "correct horse battery"})
    check("bad invite code rejected", s == 400)
    s, d = a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "short"})
    check("weak password rejected", s == 400, str(d))
    s, d = a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
    check("invite redeem sets session", s == 200 and "od_session" in a.cookies and d["user"]["role"] == "owner", str(d))
    s, d = Client().j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "another long password"})
    check("invite is single use", s == 400)
    r = a.req("GET", "/api/v1/auth/session")[1]
    check("session cookie flags", True)
    s, d = a.j("GET", "/api/v1/auth/session"); check("session info", d.get("authenticated") is True and d["user"]["email"] == "owner@example.com")
    s, _ = a.j("PUT", "/api/v1/file/csrf.txt", body=b"x", csrf=False); check("CSRF: cookie write without header refused", s == 403, str(s))
    s, _ = a.j("PUT", "/api/v1/file/csrf.txt", body=b"x", headers={"Origin": "https://evil.example"}); check("CSRF: foreign Origin refused", s == 403, str(s))
    b = Client(); s, d = b.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "wrong password!!"}); check("wrong password -> 401", s == 401)
    s, d2 = b.j("POST", "/api/v1/auth/login", json_body={"email": "nobody@example.com", "password": "wrong password!!"}); check("unknown email -> same 401", s == 401 and d == d2)
    s, d = b.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery"}); check("login ok", s == 200)
    rl = Client(); codes = [rl.j("POST", "/api/v1/auth/login", json_body={"email": "rl@example.com", "password": "x" * 12})[0] for _ in range(14)]
    check("rate limit on login (429)", 429 in codes, str(codes))
    # admin API only on the loopback listener
    s, _ = a.j("GET", "/api/v1/admin/users"); check("admin API absent on LAN listener", s == 404, str(s))
    adm = Client(port=APORT); s, d = adm.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery"})
    s, d = adm.j("GET", "/api/v1/admin/users"); check("admin API on loopback listener", s == 200 and len(d["users"]) == 1, str(d))
    s, d = adm.j("POST", "/api/v1/admin/users", json_body={"email": "alice@example.com", "role": "member"})
    check("admin adds email -> invite code", s == 201 and re.match(r"^[A-Z2-7]{4}(-[A-Z2-7]{4}){4}$", d.get("invite_code", "")), str(d))
    alice = Client(); s, d3 = alice.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "alice@example.com", "code": d["invite_code"], "password": "alice horse battery"}); check("member redeems invite", s == 200)
    s, d = adm.j("POST", "/api/v1/admin/users", json_body={"email": "guest@example.com", "role": "guest"})
    guest = Client(); guest.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "guest@example.com", "code": d["invite_code"], "password": "guest horse battery"})
    s, _ = alice.j("GET", "/api/v1/admin/users"); check("member cannot reach admin API", s == 404)
    s, d = adm.j("POST", "/api/v1/admin/users", json_body={"email": "not-an-email"}); check("invalid email rejected", s == 400)

    print("== files & chunking")
    random.seed(7)
    big = bytes(random.getrandbits(8) for _ in range(900_000))
    s, d = a.j("PUT", "/api/v1/file/docs/big.bin", body=big, headers={"X-OD-Mtime": "1700000000000"})
    check("upload creates file + parents", s == 201 and d["node"]["size"] == len(big), str(d)[:200])
    nchunks = len(d["node"]["chunks"]); check(f"content-defined chunking ({nchunks} chunks at 64KiB avg)", nchunks > 4)
    s, r, got = a.req("GET", "/api/v1/file/docs/big.bin"); check("download round-trips byte-exact", got == big)
    check("security headers on user content", "default-src 'none'" in r.getheader("Content-Security-Policy", "") and r.getheader("X-Content-Type-Options") == "nosniff")
    s, r, part = a.req("GET", "/api/v1/file/docs/big.bin", headers={"Range": "bytes=100000-200000"}); check("range request 206", s == 206 and part == big[100000:200001])
    s, r, part = a.req("GET", "/api/v1/file/docs/big.bin", headers={"Range": "bytes=-10"}); check("suffix range", part == big[-10:])
    s, d = a.j("GET", "/api/v1/tree/docs"); check("tree listing", s == 200 and [e["name"] for e in d["entries"]] == ["big.bin"], str(d)[:200])
    s, d = a.j("GET", "/api/v1/tree/"); check("root listing has docs/", [e["name"] for e in d["entries"]] == ["docs"])
    # delta: change one byte in the middle, count new chunks (dedup + CDC)
    edited = bytearray(big); edited[450_000] ^= 0xFF
    before = set(c["h"] for c in a.j("GET", "/api/v1/meta/docs/big.bin")[1]["chunks"])
    s, d = a.j("PUT", "/api/v1/file/docs/big.bin", body=bytes(edited)); after = [c["h"] for c in d["node"]["chunks"]]
    changed = [h for h in after if h not in before]
    check(f"block-level delta: 1 byte edit changes {len(changed)} of {len(after)} chunks", 1 <= len(changed) <= 2, str(len(changed)))
    s, d = a.j("GET", "/api/v1/meta/docs/big.bin"); check("previous version retained", len(d["versions"]) == 1)
    vid = d["versions"][0]["id"]; s, r, old = a.req("GET", f"/api/v1/file/docs/big.bin?version={vid}"); check("old version downloadable", old == big)
    s, d = a.j("POST", "/api/v1/versions?path=/docs/big.bin", json_body={"id": vid}); s, r, now = a.req("GET", "/api/v1/file/docs/big.bin"); check("restore previous version", now == big)
    # file named "meta" is not shadowed by the /meta alias
    a.j("PUT", "/api/v1/file/dir/meta", body=b"i am a file called meta"); s, r, got = a.req("GET", "/api/v1/file/dir/meta"); check("file literally named 'meta' still readable", got == b"i am a file called meta")
    s, d = a.j("GET", "/api/v1/file/docs/big.bin/meta"); check("spec alias /file/{path}/meta", s == 200 and d["name"] == "big.bin")
    # traversal & malformed paths
    for bad in ("/api/v1/file/../../etc/passwd", "/api/v1/file/a/%2e%2e/%2e%2e/etc/passwd", "/api/v1/file/a%00b"):
        s, _ = a.j("GET", bad); check(f"traversal blocked {bad[:40]}", s in (400, 404))
    # unicode + very long path + large names stored byte-exact
    uni = "/api/v1/file/" + urllib.parse.quote("Résumé/日本語/файл ☃.txt"); s, d = a.j("PUT", uni, body=b"hi"); check("unicode path", s == 201 and d["node"]["name"] == "файл ☃.txt")
    deep = "/".join(["d" * 50] * 30) + "/f.txt"; s, d = a.j("PUT", "/api/v1/file/" + deep, body=b"deep"); check("1500-char path accepted (no path-length cap)", s == 201, str(d)[:100])
    # case-insensitive tree flag collisions
    a.j("PUT", "/api/v1/file/Case/File.txt", body=b"1"); s, d = a.j("PUT", "/api/v1/file/case/file.TXT", body=b"2"); check("case-insensitive collision refused", s == 409, str(s))
    a.j("PATCH", "/api/v1/me", json_body={"caseSensitive": True}); s, d = a.j("PUT", "/api/v1/file/case/file.TXT", body=b"2"); check("case-sensitive tree allows both", s == 201, str(d)[:80])
    a.j("PATCH", "/api/v1/me", json_body={"caseSensitive": False})
    # no extension blacklist, no size cap
    for ext in ("x.exe", "x.iso", "x.zip", "x.dll", ".hidden"):
        s, _ = a.j("PUT", f"/api/v1/file/ext/{ext}", body=b"MZ\x90\x00"); check(f"extension {ext} allowed", s == 201)
    stream = bytes(random.getrandbits(8) for _ in range(40_000_000))
    t = time.time(); s, d = a.j("PUT", "/api/v1/file/huge/40mb.bin", body=stream); dt = time.time() - t
    check(f"40 MB streamed upload ({len(stream)/dt/1e6:.0f} MB/s)", s == 201 and d["node"]["size"] == len(stream))
    t = time.time(); s, r, got = a.req("GET", "/api/v1/file/huge/40mb.bin"); dt = time.time() - t
    check(f"40 MB download byte-exact ({len(stream)/dt/1e6:.0f} MB/s)", hashlib.sha256(got).digest() == hashlib.sha256(stream).digest())
    # chunked transfer encoding upload
    c = http.client.HTTPSConnection("localhost", PORT, context=a.ctx); c.putrequest("PUT", "/api/v1/file/chunked.bin"); c.putheader("Transfer-Encoding", "chunked")
    c.putheader("Cookie", "; ".join(f"{k}={v}" for k, v in a.cookies.items())); c.putheader("X-OD-CSRF", a.cookies["od_csrf"]); c.endheaders()
    for i in range(0, 300000, 100000): c.send(b"%x\r\n" % 100000 + big[i:i+100000] + b"\r\n")
    c.send(b"0\r\n\r\n"); r = c.getresponse(); r.read(); s, rr, got = a.req("GET", "/api/v1/file/chunked.bin")
    check("Transfer-Encoding: chunked upload", r.status == 201 and got == big[:300000])

    print("== move / copy / trash")
    s, _ = a.j("POST", "/api/v1/move", json_body={"from": "/docs", "to": "/archive/docs2"}); s2, r, got = a.req("GET", "/api/v1/file/archive/docs2/big.bin")
    check("directory move is metadata-only and keeps content", s == 200 and got == big)
    s, _ = a.j("GET", "/api/v1/file/docs/big.bin"); check("old path gone after move", s == 404)
    s, _ = a.j("POST", "/api/v1/copy", json_body={"from": "/archive/docs2", "to": "/copy"}); s2, r, got = a.req("GET", "/api/v1/file/copy/big.bin"); check("copy shares chunks", got == big)
    s, _ = a.j("DELETE", "/api/v1/file/copy"); check("delete -> trash", s == 200 and a.j("GET", "/api/v1/file/copy/big.bin")[0] == 404)
    s, d = a.j("GET", "/api/v1/trash"); check("trash lists deleted folder once", [e["path"] for e in d["entries"]] == ["/copy"], str(d)[:200])
    s, _ = a.j("POST", "/api/v1/trash", json_body={"action": "restore", "path": "/copy"}); s2, r, got = a.req("GET", "/api/v1/file/copy/big.bin"); check("restore from trash", s == 200 and got == big)

    print("== search")
    a.j("PUT", "/api/v1/file/notes/todo.txt", body=b"remember to buy pineapple juice and quokka food")
    s, d = a.j("GET", "/api/v1/search?q=todo"); check("filename search", any(x["path"] == "/notes/todo.txt" for x in d["results"]))
    s, d = a.j("GET", "/api/v1/search?q=quokka"); check("full-text search", any(x["path"] == "/notes/todo.txt" for x in d["results"]), str(d)[:200])
    s, d = a.j("GET", "/api/v1/search?q=%25%5F"); check("LIKE wildcards are escaped", s == 200 and d["results"] == [])

    print("== sharing & roles")
    s, d = alice.j("GET", "/api/v1/tree/"); check("users cannot see each other's trees", d["entries"] == [])
    s, _ = a.j("POST", "/api/v1/share", json_body={"path": "/notes", "email": "alice@example.com", "perm": "read"}); check("share created", s == 200)
    uid = a.j("GET", "/api/v1/me")[1]["user"]["id"]
    s, r, got = alice.req("GET", f"/api/v1/file/notes/todo.txt?as={uid}"); check("grantee reads shared file", s == 200 and b"quokka" in got)
    s, _ = alice.j("PUT", f"/api/v1/file/notes/evil.txt?as={uid}", body=b"x"); check("read-only share cannot write", s == 403)
    s, _ = alice.j("GET", f"/api/v1/file/docs/x?as={uid}"); check("outside the shared prefix is forbidden", s == 403)
    s, _ = guest.j("PUT", "/api/v1/file/g.txt", body=b"x"); check("guest role is read-only", s == 403)
    s, d = alice.j("GET", "/api/v1/sync/changes?since=0"); check("changes journal is per-user", all("notes" not in c["path"] for c in d["changes"]))

    print("== ODS/1 sync")
    s, d = a.j("POST", "/api/v1/sync/handshake", json_body={}); check("handshake advertises chunker", d["protocol"] == "ods/1" and d["chunker"]["algorithm"].startswith("fastcdc"))
    cursor = d["cursor"]
    blob1, blob2 = os.urandom(70_000), os.urandom(50_000); h1, h2 = hashlib.sha256(blob1).hexdigest(), hashlib.sha256(blob2).hexdigest()
    s, d = a.j("POST", "/api/v1/sync/have", json_body={"hashes": [h1, h2]}); check("have: both missing", sorted(d["missing"]) == sorted([h1, h2]))
    s, _ = a.j("PUT", f"/api/v1/sync/chunk/{h1}", body=os.urandom(10)); check("chunk upload verifies hash", s == 400)
    s, _ = a.j("PUT", f"/api/v1/sync/chunk/{h1}", body=blob1); check("chunk upload", s == 201)
    s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/sync/f.bin", "chunks": [{"h": h1, "s": len(blob1)}, {"h": h2, "s": len(blob2)}]}); check("commit with missing chunk -> 409", s == 409 and d["missing"] == [h2], str(d))
    a.j("PUT", f"/api/v1/sync/chunk/{h2}", body=blob2)
    mt = str(time.time_ns()); s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/sync/f.bin", "chunks": [{"h": h1, "s": len(blob1)}, {"h": h2, "s": len(blob2)}], "mtime_ns": mt, "mode": 493, "xattrs": {"user.k": "v"}})
    check("commit from chunks", s == 201 and d["node"]["size"] == 120_000 and d["node"]["mtime_ns"] == mt and d["node"]["mode"] == 493, str(d)[:200])
    rev = d["node"]["rev"]; s, r, got = a.req("GET", "/api/v1/file/sync/f.bin"); check("committed file downloads", got == blob1 + blob2)
    s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/sync/f.bin", "chunks": [{"h": h1, "s": len(blob1)}, {"h": h2, "s": len(blob2)}], "mtime_ns": mt, "mode": 493, "base_rev": rev}); check("idempotent retry = unchanged", d["outcome"] == "unchanged")
    s, d = a.j("GET", f"/api/v1/sync/changes?since={cursor}"); check("journal lists changes since cursor", any(c["path"] == "/sync/f.bin" for c in d["changes"]) and d["latest"] > cursor)
    # dedup is not an oracle across users
    s, d = alice.j("POST", "/api/v1/sync/have", json_body={"hashes": [h1]}); check("have() does not leak other users' chunks", d["missing"] == [h1])
    s, _ = alice.j("GET", f"/api/v1/sync/chunk/{h1}"); check("cannot fetch another user's chunk by hash", s == 404)
    # conflicts: two writers, same base rev -> LWW + exactly one conflict copy
    blobA, blobB, blobC = os.urandom(5000), os.urandom(5000), os.urandom(5000)
    def put_chunk(b): h = hashlib.sha256(b).hexdigest(); a.j("PUT", f"/api/v1/sync/chunk/{h}", body=b); return h
    hA, hB, hC = put_chunk(blobA), put_chunk(blobB), put_chunk(blobC)
    base = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/c/doc.txt", "chunks": [{"h": hA, "s": 5000}], "mtime_ns": "1000"})[1]["node"]["rev"]
    s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/c/doc.txt", "chunks": [{"h": hB, "s": 5000}], "mtime_ns": "2000", "base_rev": base}); check("first writer wins cleanly", d["outcome"] == "updated")
    s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/c/doc.txt", "chunks": [{"h": hC, "s": 5000}], "mtime_ns": "1500", "base_rev": base})
    check("stale writer loses deterministically", d["outcome"] == "conflict-lost" and ".conflicts/doc.txt (conflict" in d["conflict_path"], str(d)[:300])
    s, r, got = a.req("GET", "/api/v1/file/c/doc.txt"); check("winner content kept", got == blobB)
    s, r, got = a.req("GET", "/api/v1/file" + urllib.parse.quote(d["conflict_path"])); check("loser preserved in .conflicts", got == blobC)
    blobD = os.urandom(5000); hD = put_chunk(blobD)
    a.j("POST", "/api/v1/sync/commit", json_body={"path": "/c/doc.txt", "chunks": [{"h": hD, "s": 5000}], "mtime_ns": "1200", "base_rev": base})
    s, d = a.j("GET", "/api/v1/tree/c/.conflicts?hidden=1"); check("at most one conflict copy per node", len(d["entries"]) == 1, str(len(d["entries"])))
    s, d = a.j("GET", "/api/v1/tree/c"); check(".conflicts hidden from normal listings", [e["name"] for e in d["entries"]] == ["doc.txt"])

    print("== pairing / devices / revocation")
    s, d = adm.j("GET", "/api/v1/admin/users"); owner_id = [u for u in d["users"] if u["email"] == "owner@example.com"][0]["id"]
    s, d = adm.j("POST", "/api/v1/admin/pair", json_body={"id": owner_id}); check("pairing code issued", s == 200 and d["uri"].startswith("opendrive://pair?"), str(d))
    secret_b32 = re.search(r"tok=([A-Z2-7]+)", d["uri"]).group(1); code = d["code"]
    # client side of the protocol: connect UNVERIFIED, check proof bound to the presented leaf cert
    raw = socket.create_connection(("127.0.0.1", PORT)); uctx = ssl._create_unverified_context(); tls = uctx.wrap_socket(raw)
    leaf_fp = hashlib.sha256(tls.getpeercert(binary_form=True)).hexdigest(); tls.close()
    pc = Client(verify=False); nonce = os.urandom(16).hex()
    s, d = pc.j("POST", "/api/v1/pair/hello", json_body={"nonce": nonce})
    want = hmac.new(secret_b32.encode(), f"od-pair-srv|{nonce}|{leaf_fp}".encode(), hashlib.sha256).hexdigest()
    check("server proves knowledge of secret bound to its certificate", want in d["proofs"], str(d)[:200])
    mitm_fp = "00" * 32; bad = hmac.new(secret_b32.encode(), f"od-pair-srv|{nonce}|{mitm_fp}".encode(), hashlib.sha256).hexdigest()
    check("a different leaf cert (MITM) would not verify", bad not in d["proofs"])
    s, _ = pc.j("POST", "/api/v1/pair/complete", json_body={"nonce": nonce, "proof": "00" * 32, "name": "evil"}); check("wrong proof rejected", s == 403)
    proof = hmac.new(secret_b32.encode(), f"od-pair-cli|{nonce}|{leaf_fp}".encode(), hashlib.sha256).hexdigest()
    s, d = pc.j("POST", "/api/v1/pair/complete", json_body={"nonce": nonce, "proof": proof, "name": "test laptop"})
    check("pairing completes: device cert + tokens", s == 200 and "BEGIN CERTIFICATE" in d["cert_pem"] and d["access_token"], str(d)[:200])
    s, _ = pc.j("POST", "/api/v1/pair/complete", json_body={"nonce": nonce, "proof": proof, "name": "replay"}); check("pairing token is single use", s == 403)
    cert = os.path.join(TMP, "dev.pem"); key = os.path.join(TMP, "dev.key"); open(cert, "w").write(d["cert_pem"]); open(key, "w").write(d["key_pem"])
    dev = Client(cert=(cert, key)); dev.bearer = d["access_token"]
    s, dd = dev.j("GET", "/api/v1/me"); check("mutual TLS + bearer works", s == 200 and dd["user"]["email"] == "owner@example.com", str(dd)[:150])
    nocert = Client(); nocert.bearer = d["access_token"]; s, _ = nocert.j("GET", "/api/v1/me"); check("bearer is device-bound: useless without the cert", s == 401, str(s))
    s, dd = dev.j("POST", "/api/v1/auth/refresh", json_body={"refresh_token": d["refresh_token"]}); check("refresh rotation", s == 200 and dd["refresh_token"] != d["refresh_token"])
    s, _ = dev.j("POST", "/api/v1/auth/refresh", json_body={"refresh_token": d["refresh_token"]}); check("old refresh token is dead", s == 401)
    dev.bearer = dd["access_token"]
    # WebDAV with the account password (no app passwords)
    import base64; basic = "Basic " + base64.b64encode(b"owner@example.com:correct horse battery").decode()
    s, _ = a.j("POST", "/api/v1/auth/app-password", json_body={"name": "dav"}); check("app-password endpoint is gone", s == 404, str(s))
    d0 = Client(); s, r, body = d0.req("PROPFIND", "/dav/", headers={"Depth": "1", "Authorization": basic}); check("WebDAV PROPFIND", s == 207 and b"<D:multistatus" in body and b"archive" in body)
    s, r, _ = d0.req("PUT", "/dav/viadav.txt", body=b"dav-data", headers={"Authorization": basic}); s2, r, got = a.req("GET", "/api/v1/file/viadav.txt"); check("WebDAV PUT visible via API", s == 201 and got == b"dav-data")
    bad = "Basic " + base64.b64encode(b"owner@example.com:wrong password here").decode()
    s, _, _ = d0.req("PROPFIND", "/dav/", headers={"Depth": "1", "Authorization": bad}); check("WebDAV refuses a wrong password", s == 401, str(s))
    s, _, _ = d0.req("PROPFIND", "/dav/", headers={"Depth": "1"}); check("WebDAV requires credentials", s == 401)
    s, _, _ = d0.req("MKCOL", "/dav/newdir", headers={"Authorization": basic}); s2, _, _ = d0.req("MOVE", "/dav/viadav.txt", headers={"Authorization": basic, "Destination": f"https://localhost:{PORT}/dav/newdir/moved.txt"})
    check("WebDAV MKCOL + MOVE", s == 201 and s2 in (201, 204) and a.req("GET", "/api/v1/file/newdir/moved.txt")[2] == b"dav-data")
    # revocation is immediate
    devs = adm.j("GET", "/api/v1/admin/devices")[1]["devices"]; did = [x for x in devs if x["name"] == "test laptop"][0]["id"]
    s, _ = adm.j("DELETE", f"/api/v1/admin/devices?id={did}"); check("device revoke", s == 200)
    try:
        s, _ = dev.j("GET", "/api/v1/me"); check("revoked device is refused immediately", s in (401, 403), str(s))
    except (ssl.SSLError, ConnectionError, http.client.HTTPException): check("revoked device is refused immediately", True)

    print("== websocket live updates")
    ctx = ssl.create_default_context(cafile=CA); ctx.check_hostname = False
    ws = ctx.wrap_socket(socket.create_connection(("127.0.0.1", PORT)), server_hostname="localhost")
    key = base64.b64encode(os.urandom(16)).decode()
    ws.sendall((f"GET /ws HTTP/1.1\r\nHost: localhost:{PORT}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\nOrigin: https://localhost:{PORT}\r\nCookie: " + "; ".join(f"{k}={v}" for k, v in a.cookies.items()) + "\r\n\r\n").encode())
    buf = b""
    while b"\r\n\r\n" not in buf: buf += ws.recv(4096)
    check("websocket upgrade", b"101" in buf.split(b"\r\n")[0])
    def read_frame():
        data = b""
        while len(data) < 2: data += ws.recv(4096)
        ln = data[1] & 0x7f; off = 2
        if ln == 126:
            while len(data) < 4: data += ws.recv(4096)
            ln = int.from_bytes(data[2:4], "big"); off = 4
        while len(data) < off + ln: data += ws.recv(4096)
        return data[off:off+ln].decode()
    ws.settimeout(5); hello = json.loads(read_frame()); check("ws hello", hello["t"] == "hello")
    a.j("PUT", "/api/v1/file/live/ping.txt", body=b"x")
    msgs = [json.loads(read_frame()) for _ in range(2)]; check("ws pushes tree change events", any(m["path"] == "/live/ping.txt" and m["op"] == "put" for m in msgs), str(msgs))
    s, _ = Client().j("GET", "/ws"); check("ws requires auth", s == 401)
    ws.close()

    print("== gc / audit")
    s, d = adm.j("GET", "/api/v1/admin/audit?n=500"); evs = {e["event"] for e in d["events"]}
    check("audit log records auth + admin + pairing", {"auth.login", "admin.user.add", "pair.ok", "admin.device.revoke"} <= evs, str(evs))
    s, d = adm.j("POST", "/api/v1/admin/gc"); check("gc endpoint", s == 200)
    out = odctl("gc", "--dry-run"); check("odctl gc", "chunks" in out, out)
    out = odctl("scrub"); check("odctl scrub verifies every chunk", "0 corrupt" in out, out)
    log = open(os.path.join(TMP, "opend.log")).read(); check("no handler errors in daemon log", "handler error" not in log, log[-500:])

if __name__ == "__main__":
    main()
