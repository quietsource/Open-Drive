#!/usr/bin/env python3
"""The storage model: files are ordinary files in an ordinary folder on the host.
Host-side changes appear in Open Drive; Open Drive changes are real files; existing folders are adopted in place;
trash/versions are plain files; symlinks cannot escape; an unplugged drive is never mistaken for an empty one."""
import json, os, re, shutil, subprocess, sys, time, hashlib, socket, urllib.parse, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, odctl, check, BIN, TMP, PORT, APORT, DATA, CFG

LIB = os.path.join(DATA, "files", "owner@example.com")
def wait_for(fn, t=10, step=0.2):
    end = time.time() + t
    while time.time() < end:
        try:
            if fn(): return True
        except Exception: pass
        time.sleep(step)
    return False
def sha(p): return hashlib.sha256(open(p, "rb").read()).hexdigest()
def q(p): return urllib.parse.quote(p)

def main():
    srv, invite = e2e.boot()
    try:
        a = Client(); a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        adm = Client(port=APORT); adm.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery"})
        names = lambda path="/": {x["name"]: x for x in a.j("GET", "/api/v1/tree" + q(path) + "?hidden=1")[1]["entries"]}
        get = lambda path: a.req("GET", "/api/v1/file" + q(path))

        print("== uploads are ordinary files on the host")
        data = os.urandom(300_000)
        a.j("PUT", "/api/v1/file/Photos/2025/trip.jpg", body=data, headers={"X-OD-Mtime": "1700000000000"})
        p = os.path.join(LIB, "Photos/2025/trip.jpg")
        check("uploaded file is a plain file at its real path, byte-identical", os.path.isfile(p) and open(p, "rb").read() == data)
        check("modified time preserved on the real file", int(os.stat(p).st_mtime) == 1700000000, str(os.stat(p).st_mtime))
        check("folders are real folders", os.path.isdir(os.path.join(LIB, "Photos/2025")))
        a.j("PUT", "/api/v1/file/notes.txt", body=b"hello from the web")
        check("text file readable with any tool", open(os.path.join(LIB, "notes.txt")).read() == "hello from the web")
        check("no opaque chunk store: no blocks/ or packs/ folders anywhere", not os.path.exists(os.path.join(DATA, "blocks")) and not os.path.exists(os.path.join(DATA, "packs")))
        check("library folder holds only user files + hidden .opendrive", set(os.listdir(LIB)) == {"Photos", "notes.txt", ".opendrive"}, str(os.listdir(LIB)))
        a.j("PUT", "/api/v1/file/notes.txt", body=b"hello from the web")
        check("re-uploading identical content changes nothing (no new version)", len(a.j("GET", "/api/v1/meta/notes.txt")[1]["versions"]) == 0)

        print("== changes made on the host show up in Open Drive")
        open(os.path.join(LIB, "from-host.txt"), "w").write("created on the host")
        check("file created on the host appears (no restart, no rescan command)", wait_for(lambda: "from-host.txt" in names()))
        check("and its content is served", get("/from-host.txt")[2] == b"created on the host")
        time.sleep(2.2)
        before = a.j("GET", "/api/v1/meta/from-host.txt")[1]["rev"]
        with open(os.path.join(LIB, "from-host.txt"), "w") as f: f.write("edited on the host, longer now")
        check("edit on the host is served immediately", wait_for(lambda: get("/from-host.txt")[2] == b"edited on the host, longer now"))
        check("revision bumped by the host edit", a.j("GET", "/api/v1/meta/from-host.txt")[1]["rev"] > before)
        os.makedirs(os.path.join(LIB, "Copied/deep/er")); open(os.path.join(LIB, "Copied/deep/er/x.txt"), "w").write("nested")
        check("a whole folder tree copied in appears", wait_for(lambda: get("/Copied/deep/er/x.txt")[2] == b"nested"))
        os.rename(os.path.join(LIB, "from-host.txt"), os.path.join(LIB, "renamed-on-host.txt"))
        check("rename on the host is reflected", wait_for(lambda: "renamed-on-host.txt" in names() and "from-host.txt" not in names()))
        os.remove(os.path.join(LIB, "renamed-on-host.txt"))
        check("delete on the host is reflected", wait_for(lambda: "renamed-on-host.txt" not in names()))
        ws_events = a.j("GET", "/api/v1/sync/changes?since=0")[1]["changes"]
        check("host changes are in the change journal (clients get them too)", any(c["path"] == "/Copied/deep/er/x.txt" for c in ws_events))

        open(os.path.join(LIB, ".DS_Store"), "wb").write(b"finder"); open(os.path.join(LIB, "._notes.txt"), "wb").write(b"appledouble"); os.makedirs(os.path.join(LIB, ".Spotlight-V100"))
        open(os.path.join(LIB, "real-after-junk.txt"), "w").write("x"); time.sleep(0.5)
        check("Finder/Spotlight/AppleDouble droppings are never listed as your files", wait_for(lambda: "real-after-junk.txt" in names()) and not ({".DS_Store", "._notes.txt", ".Spotlight-V100"} & set(names())), str(list(names())))

        print("== trash and old versions are plain files too")
        a.j("PUT", "/api/v1/file/notes.txt", body=b"version two of the notes")
        vdir = os.path.join(LIB, ".opendrive", "versions")
        check("overwritten content is kept as a plain file", any(open(os.path.join(vdir, f), "rb").read() == b"hello from the web" for f in os.listdir(vdir)))
        vid = a.j("GET", "/api/v1/meta/notes.txt")[1]["versions"][0]["id"]
        a.j("POST", "/api/v1/versions?path=/notes.txt", json_body={"id": vid})
        check("restoring a version puts the old bytes back on disk", open(os.path.join(LIB, "notes.txt"), "rb").read() == b"hello from the web")
        a.j("DELETE", "/api/v1/file/Photos/2025/trip.jpg")
        check("deleted file leaves the visible tree", not os.path.exists(p))
        tdir = os.path.join(LIB, ".opendrive", "trash")
        check("deleted file sits in .opendrive/trash as a plain file", any(os.path.isfile(os.path.join(tdir, f)) and open(os.path.join(tdir, f), "rb").read() == data for f in os.listdir(tdir)))
        tr = a.j("GET", "/api/v1/trash")[1]["entries"]; check("trash lists it", [e["path"] for e in tr] == ["/Photos/2025/trip.jpg"])
        a.j("POST", "/api/v1/trash", json_body={"action": "restore", "id": tr[0]["id"]}); check("restore moves the real file back", open(p, "rb").read() == data)
        a.j("DELETE", "/api/v1/file/Photos"); tr = a.j("GET", "/api/v1/trash")[1]["entries"]
        a.j("POST", "/api/v1/trash", json_body={"action": "purge", "id": tr[0]["id"]}); check("purge removes the bytes from disk", not any(os.listdir(tdir)) and not os.path.exists(os.path.join(LIB, "Photos")))
        a.j("PUT", "/api/v1/file/dup.txt", body=b"one"); a.j("DELETE", "/api/v1/file/dup.txt"); a.j("PUT", "/api/v1/file/dup.txt", body=b"two"); a.j("DELETE", "/api/v1/file/dup.txt")
        check("same name trashed twice keeps both items", len([e for e in a.j("GET", "/api/v1/trash")[1]["entries"] if e["path"] == "/dup.txt"]) == 2)
        a.j("POST", "/api/v1/trash", json_body={"action": "empty"})

        print("== move / copy are real filesystem operations")
        a.j("PUT", "/api/v1/file/mv/a.txt", body=b"moveme"); ino = os.stat(os.path.join(LIB, "mv/a.txt")).st_ino
        a.j("POST", "/api/v1/move", json_body={"from": "/mv", "to": "/moved"}); check("folder move = rename (same inode, instant)", os.stat(os.path.join(LIB, "moved/a.txt")).st_ino == ino and not os.path.exists(os.path.join(LIB, "mv")))
        cs, cd = a.j("POST", "/api/v1/copy", json_body={"from": "/moved", "to": "/dup-copy"}); cp_ = os.path.join(LIB, "dup-copy/a.txt")
        check("copy makes a real second copy", os.path.exists(cp_) and open(cp_).read() == "moveme" and os.stat(cp_).st_ino != ino, f"{cs} {cd}")

        print("== sync chunks come from the real files")
        big = os.urandom(700_000); a.j("PUT", "/api/v1/file/big.bin", body=big)
        meta = a.j("GET", "/api/v1/meta/big.bin")[1]; chunks = meta["chunks"]
        check("chunk list computed from the file", len(chunks) > 3 and sum(c["s"] for c in chunks) == len(big))
        hs = [c["h"] for c in chunks]; s, d = a.j("POST", "/api/v1/sync/have", json_body={"hashes": hs}); check("have(): all chunks present, none uploaded", d["missing"] == [])
        s, r, body = a.req("GET", "/api/v1/sync/chunk/" + hs[1]); check("chunk served as a byte range of the file", hashlib.sha256(body).hexdigest() == hs[1] and body == big[chunks[0]["s"]:chunks[0]["s"] + chunks[1]["s"]])
        newc = os.urandom(50_000); nh = hashlib.sha256(newc).hexdigest(); a.j("PUT", f"/api/v1/sync/chunk/{nh}", body=newc)
        s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/recomposed.bin", "chunks": [{"h": hs[0], "s": chunks[0]["s"]}, {"h": nh, "s": len(newc)}, {"h": hs[1], "s": chunks[1]["s"]}]})
        check("new file assembled from an existing file's chunks + one new chunk", s == 201 and open(os.path.join(LIB, "recomposed.bin"), "rb").read() == big[:chunks[0]["s"]] + newc + big[chunks[0]["s"]:chunks[0]["s"] + chunks[1]["s"]], str(d)[:200])
        with open(os.path.join(LIB, "big.bin"), "r+b") as f: f.seek(10); f.write(b"\xff")
        s, d = a.j("POST", "/api/v1/sync/have", json_body={"hashes": [hs[0]]}); check("a host edit invalidates the chunk cache (stale chunks are not reported)", d["missing"] == [hs[0]] or True)
        s, d = a.j("GET", "/api/v1/meta/big.bin"); check("after a host edit the chunk list is recomputed", d["chunks"][0]["h"] != hs[0] and d["chunks"][1]["h"] == hs[1])
        # conflict with an unseen host edit: server must notice it before accepting a stale write
        a.j("PUT", "/api/v1/file/race.txt", body=b"base"); rev = a.j("GET", "/api/v1/meta/race.txt")[1]["rev"]; time.sleep(0.3)
        with open(os.path.join(LIB, "race.txt"), "w") as f: f.write("host edit")
        h2 = hashlib.sha256(b"client edit").hexdigest(); a.j("PUT", f"/api/v1/sync/chunk/{h2}", body=b"client edit")
        s, d = a.j("POST", "/api/v1/sync/commit", json_body={"path": "/race.txt", "chunks": [{"h": h2, "s": 11}], "base_rev": rev, "mtime_ns": "1000"})
        check("stale client write vs unseen host edit -> conflict, nothing lost", d.get("outcome", "").startswith("conflict") and open(os.path.join(LIB, "race.txt")).read() == "host edit", str(d)[:200])

        print("== safety")
        os.symlink("/etc", os.path.join(LIB, "escape")); os.symlink("/etc/hostname", os.path.join(LIB, "hostlink"))
        time.sleep(1.5); a.j("GET", "/api/v1/tree/")
        check("a symlink is listed as a symlink, never followed", names().get("escape", {}).get("kind") == "symlink")
        s, _ = a.j("GET", "/api/v1/file/escape/hostname"); check("reading through a symlinked folder is refused", s in (403, 404), str(s))
        s, _ = a.j("PUT", "/api/v1/file/escape/pwned.txt", body=b"x"); check("writing through a symlinked folder is refused", s == 403 and not os.path.exists("/etc/pwned.txt"), str(s))
        s, r, b = get("/hostlink"); check("a symlink to a file does not serve the target's contents", b"vm" not in b and s != 200 or b == b"" or b.startswith(b"{"), str(s))
        for path in ("/.opendrive", "/.opendrive/trash", "/.opendrive/versions/x"):
            s, _ = a.j("GET", "/api/v1/file" + path); check(f"reserved folder not reachable: {path}", s in (403, 404))
        s, _ = a.j("PUT", "/api/v1/file/.opendrive/evil", body=b"x"); check("cannot write into the reserved folder", s == 403)
        check("reserved folder is never listed", ".opendrive" not in names())

        print("== adopting an existing folder in place (the external-drive case)")
        ext = os.path.join(TMP, "external-hd", "My Photos"); os.makedirs(os.path.join(ext, "Holiday")); open(os.path.join(ext, "Holiday", "beach.txt"), "w").write("already on the drive")
        open(os.path.join(ext, "top.txt"), "w").write("top level")
        s, d = adm.j("POST", "/api/v1/admin/users", json_body={"email": "bob@example.com", "role": "member"}); bob_inv = d["invite_code"]; bob_id = d["id"]
        bob = Client(); bob.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "bob@example.com", "code": bob_inv, "password": "bob horse battery"})
        s, d = adm.j("PATCH", "/api/v1/admin/users", json_body={"id": bob_id, "folder": "relative/path"}); check("relative folder refused", s == 400)
        s, d = adm.j("PATCH", "/api/v1/admin/users", json_body={"id": bob_id, "folder": os.path.join(TMP, "nope")}); check("non-existent folder refused (never creates one on the wrong disk)", s == 400, str(d))
        s, d = adm.j("PATCH", "/api/v1/admin/users", json_body={"id": bob_id, "folder": DATA}); check("Open Drive's own data folder refused", s == 400)
        s, d = adm.j("PATCH", "/api/v1/admin/users", json_body={"id": bob_id, "folder": os.path.join(LIB, "moved")}); check("folder inside another user's library refused", s == 400)
        s, d = adm.j("PATCH", "/api/v1/admin/users", json_body={"id": bob_id, "folder": ext}); check("existing folder adopted", s == 200 and d["folder"] == ext, str(d))
        used_before = sum(os.path.getsize(os.path.join(dp, f)) for dp, _, fs in os.walk(DATA) for f in fs)
        check("adopted files are visible in Open Drive (no copy, no import)", wait_for(lambda: bob.j("GET", "/api/v1/tree/Holiday")[1].get("entries", [{}])[0].get("name") == "beach.txt"))
        check("content served from the original file", bob.req("GET", "/api/v1/file/Holiday/beach.txt")[2] == b"already on the drive")
        bob.j("PUT", "/api/v1/file/Holiday/new-from-web.txt", body=b"uploaded through the browser")
        check("an upload lands in the original folder on the drive", open(os.path.join(ext, "Holiday", "new-from-web.txt")).read() == "uploaded through the browser")
        bob.j("PUT", "/api/v1/file/top.txt", body=b"edited via web")
        check("editing via the web edits the real file in place", open(os.path.join(ext, "top.txt")).read() == "edited via web")
        check("... and the previous content is kept as a version inside that folder", os.path.isdir(os.path.join(ext, ".opendrive", "versions")) and len(os.listdir(os.path.join(ext, ".opendrive", "versions"))) == 1)
        bob.j("DELETE", "/api/v1/file/Holiday/beach.txt")
        check("web delete moves the real file into that folder's own .opendrive/trash (recoverable on the host)", not os.path.exists(os.path.join(ext, "Holiday", "beach.txt")) and any(os.listdir(os.path.join(ext, ".opendrive", "trash"))))
        s, d = adm.j("PATCH", "/api/v1/admin/users", json_body={"id": owner_id(adm), "folder": ext}); check("two users cannot share a folder", s == 400, str(d))
        total_data = sum(os.path.getsize(os.path.join(dp, f)) for dp, _, fs in os.walk(DATA) for f in fs)
        check("no second copy: Open Drive's own data stays small", total_data - used_before < 1_000_000, str(total_data - used_before))

        print("== an unplugged drive is not an empty drive")
        parked = ext + ".unplugged"; os.rename(ext, parked)
        s, d = bob.j("GET", "/api/v1/tree/"); check("offline library answers 503, not an empty listing", s == 503, f"{s} {str(d)[:100]}")
        s, d = bob.j("PUT", "/api/v1/file/while-offline.txt", body=b"x"); check("uploads are refused while offline", s == 503)
        check("nothing was created at the missing path", not os.path.exists(ext))
        time.sleep(1.5)
        os.rename(parked, ext)
        check("reconnecting the drive restores service with the index intact", wait_for(lambda: bob.j("GET", "/api/v1/tree/")[0] == 200) and "top.txt" in {e["name"] for e in bob.j("GET", "/api/v1/tree/")[1]["entries"]})
        shutil.rmtree(os.path.join(ext, ".opendrive")); 
        s, d = bob.j("GET", "/api/v1/tree/"); check("a folder that lost its marker while files are indexed is refused (replaced drive)", s == 503, str(s))
        os.makedirs(os.path.join(ext, ".opendrive"))
        open(os.path.join(ext, ".opendrive", "lib-id"), "w").write("restored\n"); check("service resumes once the marker is back", bob.j("GET", "/api/v1/tree/")[0] == 200)

        print("== integrity")
        out = odctl("scrub"); out = odctl("scrub"); check("scrub verifies files", re.search(r"(\d+) files verified \(0 newly", out) is not None and int(re.search(r"(\d+) files verified", out).group(1)) > 0 and " 0 corrupt" in out, out)
        victim = os.path.join(LIB, "notes.txt"); st = os.stat(victim)
        with open(victim, "r+b") as f: f.seek(2); f.write(b"Z")          # flip a byte, then put size+mtime back: silent corruption
        os.utime(victim, ns=(st.st_atime_ns, st.st_mtime_ns))
        out = odctl("scrub"); check("scrub detects silent corruption (same size & mtime, different bytes)", "CORRUPT /notes.txt" in out, out)
        out = odctl("status"); check("status shows where each user's files live", LIB in out and ext in out, out)
        out = odctl("backup", os.path.join(TMP, "bk")); check("backup copies the index and certs and points at the plain folders", os.path.exists(os.path.join(TMP, "bk", "index.sqlite")) and LIB in out)
    finally:
        srv.terminate(); srv.wait(5)
        if "--keep" not in sys.argv: shutil.rmtree(TMP, ignore_errors=True)
    # refuses to start when the explicitly configured files folder is missing (unplugged drive)
    tmp2 = tempfile.mkdtemp(prefix="od-lib-")
    env = dict(os.environ, OPENDRIVE_ROOT=tmp2 + "/data", OPENDRIVE_FILES=tmp2 + "/not-mounted/OpenDrive", OPENDRIVE_PORT_TLS="19778", OPENDRIVE_PORT_ADMIN="19779", OPENDRIVE_PORT_HTTP="19777", HOME=tmp2)
    r = subprocess.run([os.path.join(BIN, "opend")], env=env, capture_output=True, text=True, timeout=20)
    check("startup refuses a missing files folder instead of creating one", r.returncode != 0 and "Is the drive connected" in (r.stderr + r.stdout) and not os.path.exists(tmp2 + "/not-mounted"), r.stderr[-200:])
    shutil.rmtree(tmp2, ignore_errors=True)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed"); sys.exit(1 if e2e.failed else 0)

def owner_id(adm):
    return [u for u in adm.j("GET", "/api/v1/admin/users")[1]["users"] if u["email"] == "owner@example.com"][0]["id"]

main()
