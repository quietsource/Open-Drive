#!/usr/bin/env python3
"""odmount end-to-end: pairing, mirror sync (delta, live watch, renames, conflicts), FUSE mount, revocation."""
import os, re, shutil, subprocess, sys, time, hashlib, json, signal, urllib.parse
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, odctl, check, BIN, TMP, PORT, APORT

CLIENT = os.path.join(TMP, "client")
MIR = os.path.join(TMP, "mirror")
MNT = os.path.join(TMP, "mnt")
ENV = dict(os.environ, OPENDRIVE_CONFIG=CLIENT)

def od(*a, timeout=60):
    r = subprocess.run([os.path.join(BIN, "odmount"), *a], capture_output=True, text=True, env=ENV, timeout=timeout)
    return r.returncode, r.stdout + r.stderr

def wait_for(fn, t=12, step=0.2):
    end = time.time() + t
    while time.time() < end:
        try:
            if fn(): return True
        except Exception: pass
        time.sleep(step)
    return False

def sha(p): return hashlib.sha256(open(p, "rb").read()).hexdigest()

def main():
    srv, invite = e2e.boot()
    live = None
    try:
        a = Client(); a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        def api_get(path): return a.req("GET", "/api/v1/file" + urllib.parse.quote(path))
        def tree(path="/"): return {x["name"]: x for x in a.j("GET", "/api/v1/tree" + urllib.parse.quote(path) + "?hidden=1")[1]["entries"]}

        print("== pairing")
        def code():
            out = odctl("pair", "owner@example.com"); return re.search(r"\n\s+([A-Z0-9]{4}(?:-[A-Z0-9]{4}){3})\n", out).group(1)
        rc, out = od("pair", "AAAA-AAAA-AAAA-AAAA", "--host", "localhost", "--port", str(PORT), "--name", "bad"); check("wrong code: nothing trusted, nothing stored", rc == 1 and "did not prove" in out and not os.path.exists(CLIENT), out)
        c1 = code(); rc, out = od("pair", c1, "--host", "localhost", "--port", str(PORT), "--name", "laptop")
        check("pair with typed code", rc == 0 and "CA pinned" in out, out)
        fp = re.search(r"CA pinned: ([0-9a-f]{64})", out).group(1)
        check("pinned CA equals the host's CA fingerprint", fp in odctl("status"), fp)
        rc, out = od("pair", c1, "--host", "localhost", "--port", str(PORT), "--name", "again"); check("code cannot be reused", rc == 1)
        uri = re.search(r"URI.*: (opendrive://\S+)", odctl("pair", "owner@example.com")).group(1)
        rc, out = od("pair", uri.replace("fp=", "fp=" + "0" * 4), "--config-dir", os.path.join(TMP, "c2"), "--host", "localhost", "--port", str(PORT)); check("QR with wrong CA fingerprint refused", rc == 1 and "fingerprint" in out, out)
        rc, out = od("status"); check("odmount status over mutual TLS", rc == 0 and "owner@example.com" in out, out)

        print("== mirror: initial push")
        os.makedirs(os.path.join(MIR, "docs/sub")); big = os.urandom(900_000)
        open(os.path.join(MIR, "docs/big.bin"), "wb").write(big)
        open(os.path.join(MIR, "hello.txt"), "w").write("hello\n"); open(os.path.join(MIR, "docs/sub/deep.txt"), "w").write("deep")
        open(os.path.join(MIR, "run.sh"), "w").write("#!/bin/sh\n"); os.chmod(os.path.join(MIR, "run.sh"), 0o755); os.symlink("hello.txt", os.path.join(MIR, "link"))
        os.link(os.path.join(MIR, "hello.txt"), os.path.join(MIR, "hardlink.txt"))
        try: os.setxattr(os.path.join(MIR, "hello.txt"), "user.tag", b"blue"); have_xattr = True
        except OSError: have_xattr = False
        rc, out = od("mirror", MIR, "--once"); check("mirror --once succeeds", rc == 0, out)
        t = tree(); check("files, dirs, symlink on the server", {"docs", "hello.txt", "run.sh", "link"} <= set(t) and t["link"]["kind"] == "symlink" and t["link"]["link"] == "hello.txt", str(list(t)))
        check("exec bit preserved", t["run.sh"]["mode"] & 0o111 == 0o111)
        check("hardlink recorded", t["hardlink.txt"].get("hardlink") and t["hardlink.txt"].get("hardlink") == t["hello.txt"].get("hardlink"), str(t.get("hardlink.txt")))
        check("big file content identical on server", api_get("/docs/big.bin")[2] == big)
        # idempotence + delta
        rc, out = od("mirror", MIR, "--once"); check("second run is a no-op (no uploads/downloads)", "up 0 B" in out and "down 0 B" in out, out)
        with open(os.path.join(MIR, "docs/big.bin"), "r+b") as f: f.seek(450_000); f.write(bytes([big[450_000] ^ 0xFF]))
        rc, out = od("mirror", MIR, "--once"); m = re.search(r"up (\d+) B \((\d+) chunks\)", out)
        nchunks = len(a.j("GET", "/api/v1/meta/docs/big.bin")[1]["chunks"])
        check(f"1-byte edit uploads {m.group(2)} of {nchunks} chunks ({m.group(1)} B of 900000)", int(m.group(2)) == 1 and int(m.group(1)) < 300_000, out)

        print("== mirror: second device pulls")
        MIR2 = os.path.join(TMP, "mirror2"); C2 = os.path.join(TMP, "client2")
        rc, out = od("pair", code(), "--host", "localhost", "--port", str(PORT), "--name", "desktop", "--config-dir", C2); check("second device pairs", rc == 0, out)
        env2 = dict(os.environ, OPENDRIVE_CONFIG=C2)
        r = subprocess.run([os.path.join(BIN, "odmount"), "mirror", MIR2, "--once"], capture_output=True, text=True, env=env2); check("second device initial pull", r.returncode == 0 and sha(os.path.join(MIR2, "docs/big.bin")) == sha(os.path.join(MIR, "docs/big.bin")), r.stdout + r.stderr)
        check("symlink + mode + hardlink pulled", os.readlink(os.path.join(MIR2, "link")) == "hello.txt" and os.stat(os.path.join(MIR2, "run.sh")).st_mode & 0o111 and os.stat(os.path.join(MIR2, "hello.txt")).st_ino == os.stat(os.path.join(MIR2, "hardlink.txt")).st_ino)
        if have_xattr: check("xattrs round-trip", os.getxattr(os.path.join(MIR2, "hello.txt"), "user.tag") == b"blue")

        print("== mirror: live watch (inotify) + journal long-poll")
        live = subprocess.Popen([os.path.join(BIN, "odmount"), "mirror", MIR, "--verbose"], env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        time.sleep(1.5)
        open(os.path.join(MIR, "live.txt"), "w").write("created while watching")
        check("local create reaches server in seconds", wait_for(lambda: api_get("/live.txt")[2] == b"created while watching"))
        a.j("PUT", "/api/v1/file/from-server.txt", body=b"pushed by server")
        check("server create reaches local mirror in seconds", wait_for(lambda: os.path.exists(os.path.join(MIR, "from-server.txt")) and open(os.path.join(MIR, "from-server.txt")).read() == "pushed by server"))
        os.rename(os.path.join(MIR, "docs"), os.path.join(MIR, "documents"))
        check("local directory rename becomes a server-side move", wait_for(lambda: "documents" in tree() and "docs" not in tree()) and api_get("/documents/big.bin")[0] == 200)
        a.j("POST", "/api/v1/move", json_body={"from": "/hello.txt", "to": "/renamed.txt"})
        check("server-side move applied locally", wait_for(lambda: os.path.exists(os.path.join(MIR, "renamed.txt")) and not os.path.exists(os.path.join(MIR, "hello.txt"))))
        os.remove(os.path.join(MIR, "live.txt"))
        check("local delete -> server trash", wait_for(lambda: "live.txt" not in tree()) and any(e["path"] == "/live.txt" for e in a.j("GET", "/api/v1/trash")[1]["entries"]))
        a.j("DELETE", "/api/v1/file/from-server.txt")
        check("server delete removes local file", wait_for(lambda: not os.path.exists(os.path.join(MIR, "from-server.txt"))))
        live.send_signal(signal.SIGTERM); live.wait(5); live = None

        print("== mirror: conflict (both sides edit offline)")
        p = os.path.join(MIR, "renamed.txt"); open(p, "w").write("local edit"); os.utime(p, (time.time() - 100, time.time() - 100))
        a.j("PUT", "/api/v1/file/renamed.txt", body=b"server edit", headers={"X-OD-Mtime": str(int(time.time() * 1000))})
        rc, out = od("mirror", MIR, "--once"); rc2, out2 = od("mirror", MIR, "--once")
        srv_content = api_get("/renamed.txt")[2]
        copies = tree("/.conflicts") if ".conflicts" in tree() else {}
        check("newest edit wins deterministically", srv_content == b"server edit" and open(p).read() == "server edit", f"{srv_content} {open(p).read()}")
        check("losing edit preserved as exactly one conflict copy", len(copies) == 1 and api_get("/.conflicts/" + list(copies)[0])[2] == b"local edit", str(list(copies)))
        check("conflict copy synced down", any(open(os.path.join(MIR, ".conflicts", f)).read() == "local edit" for f in os.listdir(os.path.join(MIR, ".conflicts"))))

        print("== on-demand FUSE mount")
        os.makedirs(MNT, exist_ok=True)
        mnt = subprocess.Popen([os.path.join(BIN, "odmount"), "mount", MNT], env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            check("mount appears", wait_for(lambda: os.path.ismount(MNT), 8))
            check("listing shows server files", "documents" in os.listdir(MNT) and "renamed.txt" in os.listdir(MNT))
            check("on-demand read is byte-exact (hydrates chunks lazily)", sha(os.path.join(MNT, "documents/big.bin")) == sha(os.path.join(MIR, "documents/big.bin")))
            with open(os.path.join(MNT, "documents/big.bin"), "rb") as f: f.seek(700_000); got = f.read(1000)
            check("random-access read", got == open(os.path.join(MIR, "documents/big.bin"), "rb").read()[700_000:701_000])
            open(os.path.join(MNT, "mounted.txt"), "w").write("through the drive")
            check("write through mount lands on server", wait_for(lambda: api_get("/mounted.txt")[2] == b"through the drive"))
            os.makedirs(os.path.join(MNT, "mdir")); shutil.copy(os.path.join(MIR, "documents/big.bin"), os.path.join(MNT, "mdir/copy.bin"))
            check("mkdir + 900 kB copy through mount", wait_for(lambda: api_get("/mdir/copy.bin")[2] == big[:450_000] + bytes([big[450_000] ^ 0xFF]) + big[450_001:]))
            os.rename(os.path.join(MNT, "mdir/copy.bin"), os.path.join(MNT, "mdir/moved.bin")); check("rename via mount", wait_for(lambda: "moved.bin" in tree("/mdir")))
            with open(os.path.join(MNT, "mounted.txt"), "a") as f: f.write(" + appended")
            check("append in place", wait_for(lambda: api_get("/mounted.txt")[2] == b"through the drive + appended"))
            os.truncate(os.path.join(MNT, "mounted.txt"), 7); check("truncate", wait_for(lambda: api_get("/mounted.txt")[2] == b"through"))
            os.remove(os.path.join(MNT, "mdir/moved.bin")); os.rmdir(os.path.join(MNT, "mdir")); check("unlink + rmdir", wait_for(lambda: "mdir" not in tree()))
            check("symlink visible as symlink", os.path.islink(os.path.join(MNT, "link")) and os.readlink(os.path.join(MNT, "link")) == "hello.txt")
        finally:
            subprocess.run(["fusermount3", "-u", MNT], capture_output=True); mnt.terminate()
            try: mnt.wait(5)
            except Exception: mnt.kill()

        print("== revocation")
        devs = a.j("GET", "/api/v1/me")  # owner session is a browser; revoke via odctl
        out = odctl("device", "list"); did = [l.split()[0] for l in out.splitlines() if "laptop" in l][0]
        odctl("device", "revoke", did)
        rc, out = od("status"); check("revoked device is refused by the host", rc == 1 or "not authorised" in out, out)
    finally:
        if live: live.kill()
        srv.terminate(); srv.wait(5)
        subprocess.run(["fusermount3", "-u", MNT], capture_output=True)
        if "--keep" not in sys.argv: shutil.rmtree(TMP, ignore_errors=True)
        else: print("kept", TMP)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed")
    sys.exit(1 if e2e.failed else 0)

main()
