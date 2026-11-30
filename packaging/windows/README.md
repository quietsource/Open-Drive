# Windows

`odmount` is Linux-complete today. On Windows:

* **Drive letter, supported now:** map the WebDAV endpoint — `net use O: https://<host>.local:7778/dav/ /user:you@example.com <app-password>`
  (create an app password in *Settings → Network drive*). Install the host CA first: `certutil -addstore -f Root opendrive-ca.pem`
  (the page at `http://<host>:7777/pair` walks through it and shows the fingerprint to verify).
* **Native client (`odmount.exe`, WinFsp on-demand drive, ReadDirectoryChangesW watcher):** *not implemented.*
  The mirror engine and HTTP client are portable Nim, but the filesystem layer (WinFsp bindings) and the Windows
  watcher backend have not been written, so no Windows binary is produced.
