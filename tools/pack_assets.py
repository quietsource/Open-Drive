#!/usr/bin/env python3
"""Pack web/dist into web/dist.bin for staticRead() in src/opend/assets.nim."""
import gzip, mimetypes, os, sys
root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "web", "dist")
out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(__file__), "..", "web", "dist.bin")
MIME = {".js": "text/javascript; charset=utf-8", ".mjs": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
        ".html": "text/html; charset=utf-8", ".json": "application/json", ".webmanifest": "application/manifest+json",
        ".svg": "image/svg+xml", ".woff2": "font/woff2", ".png": "image/png", ".ico": "image/x-icon", ".txt": "text/plain; charset=utf-8"}
n = 0
with open(out, "wb") as f:
    for dp, _, files in os.walk(root):
        for name in sorted(files):
            p = os.path.join(dp, name)
            rel = "/" + os.path.relpath(p, root).replace(os.sep, "/")
            data = open(p, "rb").read()
            ext = os.path.splitext(name)[1].lower()
            mime = MIME.get(ext) or mimetypes.guess_type(name)[0] or "application/octet-stream"
            gz = gzip.compress(data, 9) if ext not in (".woff2", ".png") and len(data) > 256 else b""
            f.write(f"{rel}\n{mime}\n{len(data)}\n{len(gz)}\n".encode()); f.write(data); f.write(gz); n += 1
print(f"packed {n} assets -> {out}")
