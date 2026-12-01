#!/usr/bin/env python3
"""Concurrency: a folder-sized burst of uploads must not starve other devices, and rejected uploads must report why."""
import http.client, os, socket, ssl, sys, threading, time, json, shutil, statistics
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, check, PORT, TMP, CA

def main():
    srv, invite = e2e.boot(chunk_kib=0)          # real chunk sizes
    try:
        a = Client(); a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        hdr = {"Cookie": "; ".join(f"{k}={v}" for k, v in a.cookies.items()), "X-OD-CSRF": a.cookies["od_csrf"]}
        ctx = ssl.create_default_context(cafile=CA); ctx.check_hostname = False
        big = os.urandom(8 << 20) * 8                    # 64 MiB of (repeating) data
        small = os.urandom(20_000)
        jobs = [(f"/folder/sub{i % 20}/file{i}.dat", small) for i in range(400)] + [(f"/folder/big{i}.bin", big) for i in range(3)]
        failures = []; done = [0]; lock = threading.Lock()
        def worker(my):
            c = None
            for path, body in my:
                for attempt in range(1):
                    try:
                        if c is None: c = http.client.HTTPSConnection("localhost", PORT, context=ctx, timeout=120)
                        c.request("PUT", "/api/v1/file" + path, body=body, headers=hdr); r = c.getresponse(); r.read()
                        if r.status >= 300: failures.append((path, r.status))
                    except Exception as e:
                        failures.append((path, repr(e)[:60])); c = None
                with lock: done[0] += 1
        lat = []; probe_fail = []; stop = threading.Event()
        def probe():
            while not stop.is_set():
                t = time.time()
                try:
                    s = ctx.wrap_socket(socket.create_connection(("127.0.0.1", PORT), timeout=10), server_hostname="localhost")
                    s.sendall(b"GET /api/v1/auth/session HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
                    d = b""
                    while True:
                        x = s.recv(4096)
                        if not x: break
                        d += x
                    if not d.startswith(b"HTTP/1.1 200"): probe_fail.append("bad reply")
                    lat.append(time.time() - t)
                except Exception as e: probe_fail.append(repr(e)[:60])
                time.sleep(0.2)
        print("== 6 parallel uploaders (400 small files + 3 x 64 MiB) while another device keeps connecting")
        pt = threading.Thread(target=probe); pt.start()
        t0 = time.time(); ths = [threading.Thread(target=worker, args=(jobs[i::6],)) for i in range(6)]
        [t.start() for t in ths]; [t.join() for t in ths]; dur = time.time() - t0; stop.set(); pt.join()
        lat.sort()
        print(f"   {len(jobs)} uploads in {dur:.1f}s; {len(lat)} probe connections; p50 {lat[len(lat)//2]*1000:.0f} ms, p95 {lat[int(len(lat)*.95)]*1000:.0f} ms, max {lat[-1]*1000:.0f} ms")
        check("every upload succeeded", not failures, str(failures[:5]))
        check("another device could connect the whole time (no dropped/failed connections)", not probe_fail, str(probe_fail[:3]))
        check("connecting stays responsive during the upload burst (p95 < 1 s)", lat[int(len(lat)*.95)] < 1.0, f"p95={lat[int(len(lat)*.95)]:.2f}s")
        check("worst-case connect time under 3 s", lat[-1] < 3.0, f"max={lat[-1]:.2f}s")

        print("== a rejected upload still tells the client why (no connection reset)")
        a.j("PUT", "/api/v1/file/Case/Big.bin", body=b"x")
        c = http.client.HTTPSConnection("localhost", PORT, context=ctx, timeout=60); bigbody = os.urandom(30 << 20)
        try:
            c.request("PUT", "/api/v1/file/case/big.BIN", body=bigbody, headers=hdr); r = c.getresponse(); msg = r.read()
            check("30 MB upload rejected early -> client receives the 409 and its reason", r.status == 409 and b"collides" in msg, f"{r.status} {msg[:80]}")
        except Exception as e: check("30 MB upload rejected early -> client receives the 409 and its reason", False, repr(e)[:100])
        c = http.client.HTTPSConnection("localhost", PORT, context=ctx, timeout=60)
        try:
            c.request("PUT", "/api/v1/file/.opendrive/x", body=bigbody, headers=hdr); r = c.getresponse(); msg = r.read()
            check("30 MB upload to a reserved name -> 403 delivered", r.status == 403, f"{r.status}")
        except Exception as e: check("30 MB upload to a reserved name -> 403 delivered", False, repr(e)[:100])
        s, d = a.j("GET", "/api/v1/auth/session"); check("server healthy afterwards", s == 200)
    finally:
        srv.terminate(); srv.wait(5); shutil.rmtree(TMP, ignore_errors=True)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed"); sys.exit(1 if e2e.failed else 0)
main()
