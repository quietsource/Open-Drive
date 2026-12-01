#!/usr/bin/env python3
"""The Android Notes app syncs over WebDAV with an app password. This drives the exact requests it makes
(android/app/src/main/java/com/opendrive/notes/Dav.java) against a real host: first-run folder creation, listing with
revisions, PUT with base revision, concurrent-edit conflicts, delete -- and that web and phone see the same files."""
import base64, json, os, re, shutil, sys, urllib.parse
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, check, TMP

def main():
    srv, invite = e2e.boot()
    try:
        a = Client(); a.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        s, ap = a.j("POST", "/api/v1/auth/app-password", json_body={"name": "phone"}); pw = ap["password"]
        auth = {"Authorization": "Basic " + base64.b64encode(f"owner@example.com:{pw}".encode()).decode()}
        phone = Client()
        def dav(m, p, body=None, **h): return phone.req(m, "/dav" + p, body=body, headers={**auth, **h})
        def listing():
            s, r, b = dav("PROPFIND", "/Notes/", Depth="1"); return s, b
        def revs(b):
            out = {}
            for resp in b.split(b"<D:response>")[1:]:          # one entry at a time, like the app
                m = re.search(rb"<D:href>([^<]+)</D:href>", resp); e = re.search(rb"<D:getetag>\"?([^<\"]+)\"?</D:getetag>", resp)
                if not m or not e: continue
                n = urllib.parse.unquote(m.group(1).decode()).rsplit("/", 1)[-1]
                if n.endswith(".odnote"): out[n[:-7]] = int(e.group(1).decode().split("-")[0])
            return out
        print("== phone: first sync on a brand-new host")
        s, b = listing(); check("Notes folder does not exist yet (404)", s == 404, str(s))
        s, _, _ = dav("MKCOL", "/Notes/"); check("MKCOL creates it", s == 201, str(s))
        s, b = listing(); check("empty listing is 207", s == 207 and revs(b) == {})
        note = lambda i, t, h: json.dumps({"v": 1, "id": i, "title": t, "html": h, "text": h, "created": 1, "updated": 2, "pinned": False})
        s, r, b = dav("PUT", "/Notes/aaaa1111.odnote", note("aaaa1111", "From phone", "<p>hi</p>"), **{"X-OD-Mtime": "1700000000000", "Content-Type": "application/json"})
        j = json.loads(b); check("PUT returns outcome + revision", s == 201 and j["outcome"] == "created" and j["node"]["rev"] >= 1, b[:120].decode())
        s, b = listing(); check("listing shows the note with its revision", revs(b).get("aaaa1111") == j["node"]["rev"], str(revs(b)))
        print("== web sees the phone's note (same files, same engine)")
        s, r, got = a.req("GET", "/api/v1/file/Notes/aaaa1111.odnote"); check("web reads the phone's file", s == 200 and json.loads(got)["title"] == "From phone")
        s, r, b = dav("GET", "/Notes/aaaa1111.odnote"); check("phone reads it back", s == 200 and json.loads(b)["html"] == "<p>hi</p>")
        print("== both edit the same note: nothing is lost")
        rev0 = j["node"]["rev"]
        s, r, b = a.req("PUT", "/api/v1/file/Notes/aaaa1111.odnote", body=note("aaaa1111", "From phone", "<p>web edit</p>").encode(), headers={"X-OD-Base-Rev": str(rev0), "X-OD-Mtime": "1700000100000"})
        wj = json.loads(b); check("web edit with current base is a plain update", s == 200 and wj["outcome"] == "updated" and "conflict_path" not in wj, b[:100].decode())
        s, r, b = dav("PUT", "/Notes/aaaa1111.odnote", note("aaaa1111", "From phone", "<p>phone edit</p>"), **{"X-OD-Base-Rev": str(rev0), "X-OD-Mtime": "1700000200000"})
        pj = json.loads(b); check("phone edit with a stale base is detected as a conflict", pj["outcome"] in ("conflict-won", "conflict-lost") and pj.get("conflict_path"), b[:160].decode())
        cp = pj["conflict_path"]; s, r, b = dav("GET", urllib.parse.quote(cp)); loser = json.loads(b)["html"]
        s, r, b = dav("GET", "/Notes/aaaa1111.odnote"); winner = json.loads(b)["html"]
        check("the host kept both versions (one live, one conflict copy)", {loser, winner} == {"<p>web edit</p>", "<p>phone edit</p>"}, f"{loser} / {winner}")
        s, b = listing(); check("conflict copy is not listed as a note", list(revs(b)) == ["aaaa1111"], str(revs(b)))
        print("== drive size (what Explorer / Finder show)")
        s, r, b = dav("PROPFIND", "/", Depth="0")
        av = re.search(rb"<D:quota-available-bytes>(\d+)</D:quota-available-bytes>", b); us = re.search(rb"<D:quota-used-bytes>(\d+)</D:quota-used-bytes>", b)
        st = os.statvfs(TMP); real = st.f_bavail * st.f_frsize
        check("root reports the library disk's free space (RFC 4331)", bool(av and us) and abs(int(av.group(1)) - real) < 2 << 30, str(b[:300]))
        print("== delete")
        s, r, _ = dav("DELETE", "/Notes/aaaa1111.odnote"); check("phone delete", s in (200, 204))
        s, b = listing(); check("gone from the listing", revs(b) == {})
        s, _, _ = a.req("GET", "/api/v1/file/Notes/aaaa1111.odnote"); check("gone for the web too", s == 404)
        s, _, _ = Client().req("PROPFIND", "/dav/Notes/", headers={"Depth": "1"}); check("no credentials, no access", s == 401)
        s, _, _ = Client().req("PROPFIND", "/dav/Notes/", headers={"Depth": "1", "Authorization": "Basic " + base64.b64encode(b"owner@example.com:nope").decode()}); check("wrong app password refused", s == 401)
    finally:
        srv.terminate(); srv.wait(5); shutil.rmtree(TMP, ignore_errors=True)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed"); sys.exit(1 if e2e.failed else 0)
main()
