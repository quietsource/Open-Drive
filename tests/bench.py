#!/usr/bin/env python3
"""Measured on whatever machine you run it on; prints numbers, asserts nothing. Real chunk sizes (4 MiB avg)."""
import os, sys, time, json, statistics, subprocess, hashlib, shutil, http.client, ssl, urllib.parse
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, TMP, PORT

def rss(pid): return int(open(f"/proc/{pid}/status").read().split("VmRSS:")[1].split()[0]) / 1024
def main():
    srv, invite = e2e.boot(chunk_kib=0)
    try:
        a = Client(); a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        pid = srv.pid; print(f"idle RSS: {rss(pid):.0f} MiB")
        N = 512 * 1024 * 1024; blob = os.urandom(8 * 1024 * 1024)
        class Gen:
            def __init__(s): s.left = N
            def read(s, n=1 << 20):
                n = min(n, s.left); s.left -= n
                return (blob * (n // len(blob) + 1))[:n] if n else b""
        # distinct content each 8 MiB so chunks do not dedup
        def body():
            sent = 0
            while sent < N:
                yield os.urandom(8 * 1024 * 1024); sent += 8 * 1024 * 1024
        c = http.client.HTTPSConnection("localhost", PORT, context=a.ctx, timeout=600)
        t = time.time(); c.request("PUT", "/api/v1/file/bench/512mb.bin", body=body(), headers={"Cookie": "; ".join(f"{k}={v}" for k, v in a.cookies.items()), "X-OD-CSRF": a.cookies["od_csrf"], "Transfer-Encoding": "chunked"}, encode_chunked=True)
        r = c.getresponse(); d = json.loads(r.read()); dt = time.time() - t
        print(f"upload 512 MiB (chunk+sha256+store, 1 stream): {N/dt/1e6:.0f} MB/s, {len(d['node']['chunks'])} chunks; RSS now {rss(pid):.0f} MiB")
        t = time.time(); c = http.client.HTTPSConnection("localhost", PORT, context=a.ctx, timeout=600); c.request("GET", "/api/v1/file/bench/512mb.bin", headers={"Cookie": "; ".join(f"{k}={v}" for k, v in a.cookies.items())})
        r = c.getresponse(); n = 0
        while True:
            b = r.read(1 << 20)
            if not b: break
            n += len(b)
        dt = time.time() - t; print(f"download 512 MiB (1 stream, TLS): {n/dt/1e6:.0f} MB/s; RSS {rss(pid):.0f} MiB")
        # delta: change one byte, count bytes that would move
        meta = a.j("GET", "/api/v1/meta/bench/512mb.bin")[1]; print(f"chunks: {len(meta['chunks'])}, sizes MiB min/avg/max = {min(c['s'] for c in meta['chunks'])/2**20:.1f}/{statistics.mean(c['s'] for c in meta['chunks'])/2**20:.1f}/{max(c['s'] for c in meta['chunks'])/2**20:.1f}")
        # small-file latency
        lat = []
        for i in range(300):
            t = time.perf_counter(); a.j("PUT", f"/api/v1/file/small/f{i}.txt", body=b"x" * 200); lat.append((time.perf_counter() - t) * 1000)
        lat.sort(); print(f"small-file PUT latency (new connection each, includes TLS handshake): p50 {lat[150]:.1f} ms, p95 {lat[285]:.1f} ms, max {lat[-1]:.1f} ms")
        # many files: index + listing
        t = time.time()
        import sqlite3
        db = sqlite3.connect(os.path.join(e2e.DATA, "index.sqlite")); uid = db.execute("select id from users limit 1").fetchone()[0]
        rows = [(uid, f"/many/d{i % 100}/file{i}.dat", f"/many/d{i % 100}/file{i}.dat", f"/many/d{i % 100}", f"file{i}.dat", "file", 1000, 1, 1, 420, "", "", "", "text/plain", 1) for i in range(200_000)]
        dirs = [(uid, p, p, "/" if p == "/many" else "/many", p.rsplit("/", 1)[1], "dir", 0, 1, 1, 493, "", "", "", "", 1) for p in ["/many"] + [f"/many/d{i}" for i in range(100)]]
        db.executemany("insert into nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,xattrs,link,manifest,mime,rev) values(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", dirs)
        db.executemany("insert into nodes(owner,path,path_ci,parent,name,kind,size,mtime,birthtime,mode,xattrs,link,manifest,mime,rev) values(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", rows); db.commit()
        t = time.time(); s, d = a.j("GET", "/api/v1/tree/many/d7"); print(f"listing a 2,000-entry directory out of 200,000 files: {(time.time()-t)*1000:.0f} ms ({len(d['entries'])} entries)")
        t = time.time(); s, d = a.j("GET", "/api/v1/search?q=file1999"); print(f"filename search over 200,000 files: {(time.time()-t)*1000:.0f} ms ({len(d['results'])} hits)")
        print(f"RSS with 200k-file index: {rss(pid):.0f} MiB; index.sqlite {os.path.getsize(os.path.join(e2e.DATA,'index.sqlite'))/2**20:.0f} MiB")
        print("cpu:", os.cpu_count(), "cores;", subprocess.run("openssl speed -evp aes-256-gcm -seconds 1 2>/dev/null | tail -1", shell=True, capture_output=True, text=True).stdout.split()[-1], "KB/s AES-256-GCM (16KiB blocks, 1 core)")
    finally:
        srv.terminate(); srv.wait(5); shutil.rmtree(TMP, ignore_errors=True)
main()
