#!/usr/bin/env python3
"""Separate folders per person, and opt-in, read-only, audited administrator browsing."""
import os, re, shutil, sys, urllib.parse
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import Client, check, TMP, PORT, APORT, DATA

def main():
    srv, invite = e2e.boot()
    try:
        owner = Client(); owner.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": "owner@example.com", "code": invite, "password": "correct horse battery"})
        adm = Client(port=APORT); adm.j("POST", "/api/v1/auth/login", json_body={"email": "owner@example.com", "password": "correct horse battery"})
        def person(email, role, pw):
            s, d = adm.j("POST", "/api/v1/admin/users", json_body={"email": email, "role": role}); c = Client()
            c.j("POST", "/api/v1/auth/invite/redeem", json_body={"email": email, "code": d["invite_code"], "password": pw}); return c, d["id"]
        wife, wife_id = person("wife@example.com", "member", "wife horse battery")
        helper, helper_id = person("helper@example.com", "admin", "helper horse battery")
        guest, guest_id = person("friend@example.com", "member", "friend horse battery")
        adm_helper = Client(port=APORT); adm_helper.j("POST", "/api/v1/auth/login", json_body={"email": "helper@example.com", "password": "helper horse battery"})
        adm_friend = Client(port=APORT); adm_friend.j("POST", "/api/v1/auth/login", json_body={"email": "friend@example.com", "password": "friend horse battery"})

        print("== two people, two separate folders on the host")
        owner.j("PUT", "/api/v1/file/Taxes/2025.pdf", body=b"owner private")
        wife.j("PUT", "/api/v1/file/Recipes/pasta.txt", body=b"wife private")
        L = lambda email: os.path.join(DATA, "files", email)
        check("each person has their own folder on the host", os.path.isdir(L("owner@example.com")) and os.path.isdir(L("wife@example.com")))
        check("owner's file is in owner's folder only", os.path.exists(L("owner@example.com") + "/Taxes/2025.pdf") and not os.path.exists(L("wife@example.com") + "/Taxes"))
        check("wife's file is in her folder only", os.path.exists(L("wife@example.com") + "/Recipes/pasta.txt") and not os.path.exists(L("owner@example.com") + "/Recipes"))
        check("wife sees only her own files", [e["name"] for e in wife.j("GET", "/api/v1/tree/")[1]["entries"]] == ["Recipes"])
        check("owner sees only the owner's files by default", [e["name"] for e in owner.j("GET", "/api/v1/tree/")[1]["entries"]] == ["Taxes"])
        s, _ = wife.j("GET", f"/api/v1/tree/?as=1"); check("wife cannot address the owner's tree", s == 403)
        s, _ = wife.j("GET", "/api/v1/file/Taxes/2025.pdf"); check("wife cannot read the owner's file by path", s == 404)
        s, d = wife.j("GET", "/api/v1/search?q=2025"); check("wife's search never returns the owner's files", d["results"] == [])

        print("== administrator browsing is OFF by default")
        s, d = adm.j("GET", "/api/v1/admin/settings"); check("setting exists and is off", s == 200 and d["admin_browse"] is False, str(d))
        s, _ = adm.j("GET", f"/api/v1/tree/?as={wife_id}"); check("owner cannot browse the wife's files while it is off", s == 403, str(s))
        s, d = adm.j("GET", "/api/v1/auth/session"); check("UI is told browsing is unavailable", d.get("adminBrowse") is False)
        s, d = wife.j("GET", "/api/v1/me"); check("wife can see the switch is off", d["adminCanBrowse"] is False)

        print("== owner switches it on (only an owner can)")
        s, d = adm_helper.j("POST", "/api/v1/admin/settings", json_body={"admin_browse": True}); check("an admin who is not the owner cannot switch it on", s == 403, str(d))
        s, d = adm.j("POST", "/api/v1/admin/settings", json_body={"admin_browse": True}); check("owner switches it on", s == 200 and d["admin_browse"] is True, str(d))
        s, d = adm.j("GET", "/api/v1/auth/session"); check("UI is told browsing is available", d.get("adminBrowse") is True)
        s, d = wife.j("GET", "/api/v1/me"); check("wife can see it is on (transparency)", d["adminCanBrowse"] is True)
        s, d = wife.j("GET", "/api/v1/auth/session"); check("but wife herself gets no browsing UI", d.get("adminBrowse") is False)

        print("== what an administrator can and cannot do")
        s, d = adm.j("GET", f"/api/v1/tree/?as={wife_id}"); check("owner can list the wife's folder", s == 200 and [e["name"] for e in d["entries"]] == ["Recipes"], str(d))
        s, d = adm.j("GET", f"/api/v1/tree/Recipes?as={wife_id}"); check("owner can open sub-folders", s == 200 and d["entries"][0]["name"] == "pasta.txt")
        s, r, body = adm.req("GET", f"/api/v1/file/Recipes/pasta.txt?as={wife_id}"); check("owner can download the wife's file", s == 200 and body == b"wife private")
        s, _ = adm.j("PUT", f"/api/v1/file/Recipes/evil.txt?as={wife_id}", body=b"x"); check("browsing is read-only: no uploads into her folder", s == 403 and not os.path.exists(L("wife@example.com") + "/Recipes/evil.txt"))
        s, _ = adm.j("DELETE", f"/api/v1/file/Recipes/pasta.txt?as={wife_id}"); check("browsing is read-only: no deletes", s == 403 and os.path.exists(L("wife@example.com") + "/Recipes/pasta.txt"))
        s, _ = adm.j("POST", f"/api/v1/move?as={wife_id}", json_body={"from": "/Recipes", "to": "/x"}); check("browsing is read-only: no moves", s == 403)
        s, _ = adm_helper.j("GET", f"/api/v1/tree/?as={wife_id}"); check("an administrator (non-owner) can browse once the owner allowed it", s == 200)
        s, _ = adm_friend.j("GET", f"/api/v1/tree/?as={wife_id}"); check("an ordinary member can never browse other people's files", s == 403)
        s, _ = owner.j("GET", f"/api/v1/tree/?as={wife_id}"); check("not from the LAN listener unless administration from other devices is enabled", s == 403, str(s))
        s, _ = wife.j("GET", f"/api/v1/tree/?as=1"); check("the wife still cannot see the owner's files", s == 403)
        s, d = adm.j("GET", "/api/v1/tree/"); check("the owner's own view is unchanged", [e["name"] for e in d["entries"]] == ["Taxes"])

        print("== every administrator access is audited")
        s, d = adm.j("GET", "/api/v1/admin/audit?n=500"); ev = d["events"]
        browse = [e for e in ev if e["event"] == "admin.browse"]
        check("browse events recorded with who, whose files, what", any("wife@example.com" in e["detail"] and "/Recipes/pasta.txt" in e["detail"] and e["user"] == "owner@example.com" for e in browse), str(browse[:2]))
        check("the helper's access is recorded under the helper's name", any(e["user"] == "helper@example.com" for e in browse))
        check("switching the setting is recorded", any(e["event"] == "admin.settings" and "admin_browse=true" in e["detail"] for e in ev))

        print("== owner switches it off again")
        adm.j("POST", "/api/v1/admin/settings", json_body={"admin_browse": False})
        s, _ = adm.j("GET", f"/api/v1/tree/?as={wife_id}"); check("browsing stops immediately", s == 403)
        s, d = wife.j("GET", "/api/v1/me"); check("and the wife sees it is off", d["adminCanBrowse"] is False)
        # shares still work independently of the admin switch
        wife.j("POST", "/api/v1/share", json_body={"path": "/Recipes", "email": "owner@example.com", "perm": "read"})
        s, d = owner.j("GET", f"/api/v1/tree/Recipes?as={wife_id}"); check("the wife can still deliberately share a folder with the owner", s == 200 and d["entries"][0]["name"] == "pasta.txt", str(s))
    finally:
        srv.terminate(); srv.wait(5)
        if "--keep" not in sys.argv: shutil.rmtree(TMP, ignore_errors=True)
    print(f"\n{e2e.passed} passed, {e2e.failed} failed"); sys.exit(1 if e2e.failed else 0)
main()
