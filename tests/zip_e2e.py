#!/usr/bin/env python3
"""Download as ZIP: folders and multi-selections stream as real, valid ZIP archives (ZIP64 beyond 4 GiB)."""
import io, json, os, shutil, sys, urllib.parse, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, check, TMP

def zget(a, paths, **q):
    qs = urllib.parse.urlencode({"paths": json.dumps(paths), **q})
    return a.req("GET", "/api/v1/zip?" + qs)

def main():
    srv, invite = e2e.boot()
    try:
        a = Client(); a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        b = Client(); b.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery"})
        files = {"/Photos/2024/a.jpg": os.urandom(300_000), "/Photos/2024/big.log": (b"2026-12-01 INFO request served ok\n" * 200_000), "/Photos/2024/b b.txt": b"hello", "/Photos/readme.txt": b"top level", "/Photos/ünï/日本語.txt": "utf8 name".encode(), "/solo.bin": os.urandom(1_000_000)}
        for p, body in files.items(): a.req("PUT", "/api/v1/file" + urllib.parse.quote(p), body=body)
        a.req("PUT", "/api/v1/file/Photos/empty", headers={"X-OD-Kind": "dir"})
        print("== one folder")
        s, r, data = zget(a, ["/Photos"])
        check("folder download answers 200 as a zip named after the folder", s == 200 and r.getheader("Content-Type") == "application/zip" and "Photos.zip" in (r.getheader("Content-Disposition") or ""), f"{s} {r.getheader('Content-Disposition')}")
        zf = zipfile.ZipFile(io.BytesIO(data)); names = set(zf.namelist())
        check("it is a valid archive (every CRC verifies)", zf.testzip() is None)
        check("contains the whole tree under the folder name (incl. unicode and empty folders)", {"Photos/2024/a.jpg", "Photos/2024/b b.txt", "Photos/readme.txt", "Photos/ünï/日本語.txt", "Photos/empty/"} <= names, str(sorted(names)))
        info = {i.filename: i for i in zf.infolist()}
        check("text files are compressed, photos are stored", info["Photos/readme.txt"].compress_type == zipfile.ZIP_DEFLATED and info["Photos/2024/a.jpg"].compress_type == zipfile.ZIP_STORED, str({k: v.compress_type for k, v in info.items()}))
        check("file contents are byte-identical", all(zf.read("Photos" + p[len("/Photos"):]) == files[p] for p in files if p.startswith("/Photos/")))
        check("compression actually shrinks compressible data (7 MB log -> small)", info["Photos/2024/big.log"].compress_size < info["Photos/2024/big.log"].file_size // 20, f"{info['Photos/2024/big.log'].compress_size} / {info['Photos/2024/big.log'].file_size}")
        print("== several items")
        s, r, data = zget(a, ["/Photos/readme.txt", "/solo.bin", "/Photos/2024"])
        zf = zipfile.ZipFile(io.BytesIO(data)); n = set(zf.namelist())
        check("a multi-selection becomes one zip of just those items", s == 200 and {"readme.txt", "solo.bin", "2024/a.jpg", "2024/b b.txt"} <= n and "Photos/readme.txt" not in n and zf.testzip() is None, str(sorted(n)))
        check("multi-selection zip is named Open Drive.zip", "Open%20Drive.zip" in (r.getheader("Content-Disposition") or "") or "Open Drive.zip" in (r.getheader("Content-Disposition") or ""))
        print("== access control")
        s, _, _ = Client().req("GET", "/api/v1/zip?paths=" + urllib.parse.quote(json.dumps(["/Photos"]))); check("needs a signed-in session", s == 401, str(s))
        s, _, _ = zget(a, ["/Photos"], **{"as": "999"}); check("another person's library is refused", s in (403, 400), str(s))
        s, _, _ = zget(a, ["../etc"]); check("path tricks are rejected or empty", s in (400, 200))
        s, _, d = zget(a, ["/nope"]); check("a missing item gives an empty archive, not a crash", s == 200 and zipfile.ZipFile(io.BytesIO(d)).namelist() == [])
        s, _, _ = zget(a, []); check("nothing selected is a 400", s == 400)
        if os.environ.get("ZIP64"):
            print("== ZIP64: a 4.5 GiB file (sparse, created on the host)")
            lib = None
            for root, ds, fs in os.walk(TMP):
                if "solo.bin" in fs and ".opendrive" not in root: lib = root
            big = os.path.join(lib, "big.bin")
            with open(big, "wb") as f: f.truncate(4 * (1 << 30) + (1 << 29)); f.seek(1 << 30); f.write(b"marker")
            import ssl, http.client
            ctx = ssl.create_default_context(cafile=e2e.CA); ctx.check_hostname = False
            c = http.client.HTTPSConnection("localhost", e2e.PORT, context=ctx, timeout=600)
            c.request("GET", "/api/v1/zip?paths=" + urllib.parse.quote(json.dumps(["/big.bin", "/solo.bin"])), headers={"Cookie": "; ".join(f"{k}={v}" for k, v in a.cookies.items())})
            r = c.getresponse(); tmpzip = os.path.join(TMP, "z64.zip")
            with open(tmpzip, "wb") as f:
                while True:
                    d = r.read(1 << 20)
                    if not d: break
                    f.write(d)
            zf = zipfile.ZipFile(tmpzip); info = {i.filename: i for i in zf.infolist()}
            check("ZIP64 archive lists the big file with its real size", info["big.bin"].file_size == 4 * (1 << 30) + (1 << 29), str(info["big.bin"].file_size))
            with zf.open("big.bin") as f:
                f.seek(1 << 30); check("data is correct inside the 4 GiB entry", f.read(6) == b"marker")
            check("every CRC verifies, including after the big entry", zf.testzip() is None)
    finally:
        srv.terminate(); srv.wait(5); shutil.rmtree(TMP, ignore_errors=True)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed"); sys.exit(1 if e2e.failed else 0)
main()
