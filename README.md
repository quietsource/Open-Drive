# Open Drive

Self-hosted, LAN-first file sync & storage for an always-on Mac (or Linux box) — a Nextcloud alternative that is **one daemon**, speaks
**TLS 1.3 only**, keeps your files as **ordinary files and folders on the host**, syncs **at the block level with no size or extension caps**, and gives clients a **real mounted drive**.
Identity is **email-based and admin-provisioned**. Implemented in Nim (backend, CLI, client) with a Vue 3 Material You front end.

| Binary | Role |
|---|---|
| `opend` | the daemon: HTTPS API + WebSocket, embedded SPA, ODS/1 sync, WebDAV, mDNS, identity |
| `odctl` | admin CLI: users/invites, devices, pairing codes, use-an-existing-folder, reindex, gc, scrub, backup, audit |
| `odmount` | client: `pair`, `mirror` (full local copy, live) and `mount` (on-demand FUSE drive, Linux) |
| `od-agent` | macOS menu-bar status/pairing QR (Swift source; **unbuilt**, see `docs/STATUS.md`) |

![files](docs/screens/files-light.png)

> **Read [`docs/STATUS.md`](docs/STATUS.md) before relying on this.** It lists what is tested, the measured performance (the 10 GbE target is *not* met —
> ~80 MB/s ingest on a 4-vCPU VM), every deviation from the original spec, and what is not implemented (Windows client, macOS mount, FSEvents,
> `od-agent`/`.pkg` untested).

## Quick start

**Host (the always-on machine): run one program.**

```sh
opend            # no config file, no `init`, no flags. Creates its own CA, certificates and database on first run.
```
It prints where it is and a first-time setup code:
```
  Open Drive is running.
  On this computer : https://localhost:7779/   (admin panel, this computer only)
  From any device  : https://mac-mini.local:7778/   or   https://192.168.1.50:7778/
  FIRST-TIME SETUP: open either address above and create the owner account.
  Setup code (needed from other devices; not needed at localhost): K7QD-4XNM-PA2R
```

**Any other device (phone, tablet, laptop, anything with a browser): open that address. Nothing to install.**
1. Browsers show a certificate warning **once** (the host is its own certificate authority). Check the fingerprint against the host's console and continue.
   To remove the warning for good, follow *Trust this host on this device* on the login page — optional.
2. First visit: create the owner account (setup code from the host's console). After that the setup page is gone forever.
3. Add people by email at `https://localhost:7779/admin` on the host (or from any device if you set `OPENDRIVE_ADMIN_FROM_LAN=1`). They get a one-time code,
   open the same address, choose a password, and can upload, download, preview, search, share and restore — all in the browser.

**Optional native client** (only for a real mounted drive or a synced folder — never required for any Open Drive feature):
```sh
odmount pair XXXX-XXXX-XXXX-XXXX --host mac-mini.local      # code from Settings -> Add a device
odmount mirror ~/OpenDrive     # a folder kept in sync, live (Linux/macOS source; tested on Linux)
odmount mount  ~/Drive         # on-demand drive: files download when opened (Linux/FUSE)
```
Or skip the client and map `https://<host>.local:7778/dav/` as a network drive in any OS (Settings -> Network drive).

### Where the host can run

| Host | Status |
|---|---|
| **Linux** (bare metal or VM) | native, fully tested |
| **macOS** | same source, reviewed for macOS but **never run on a Mac**; step-by-step guide with an external drive: [`docs/MACOS.md`](docs/MACOS.md) (`packaging/macos/setup.sh` automates it) |
| **Linux VM on macOS/Windows** | works like Linux. Bridged networking is easiest; with NAT set `OPENDRIVE_EXTRA_IPS=<the Mac/PC LAN address>` |
| **Docker** (Docker Desktop on Windows/macOS, NAS, servers) | `docker compose up -d`; **Dockerfile untested** (no Docker available here) |
| **Windows, native `opend.exe`** | **not built.** Run it through Docker Desktop or WSL2 today. See `docs/STATUS.md` for what a native port needs |

Zero-config defaults: app data (index, certificates) in `/var/lib/opendrive` (root) or your user profile (`~/.local/share/opendrive`, `~/Library/Application Support/OpenDrive`, `%ProgramData%\OpenDrive`), and your files in `<that folder>/files/<email>/`;
ports 7778 (drive), 7777 (redirect + certificate help), 7779 (admin). Override with `/etc/opendrive/opend.toml` or the `OPENDRIVE_*` environment variables
(`ROOT`, `FILES`, `PORT_TLS`, `PORT_HTTP`, `PORT_ADMIN`, `ADMIN_BIND`, `ADMIN_FROM_LAN`, `PUBLIC_HOST`, `EXTRA_IPS`).

### Several people, separate folders, optional admin audit

Everyone gets their **own folder** on the host (`<files>/<email>/`) and sees only that folder, plus anything another person deliberately shares with them.
Nobody else (including other administrators) can reach it by guessing a path or searching.

**Administrator audit is off by default.** The owner can switch on *Administration → People → "Let administrators browse everyone's files"*. Then owners and
administrators get an **Everyone's files** page where they can open any person's folder: **read-only** (no uploads, edits, deletes or moves), every access is written to the
audit log (who, whose files, which path), and **each person sees in their own Settings whether it is switched on**. Only an owner can change the switch; it is available wherever the
admin panel is (the host's own `https://localhost:7779`, or any device if you enabled `OPENDRIVE_ADMIN_FROM_LAN=1`). Switch it off and it stops immediately.

### Where your files live (and what an external drive looks like)

**Your files are ordinary files.** A file uploaded from a phone is a normal file at its real path on the host, readable by Finder, Explorer, a terminal or a backup
tool; a folder you create is a real folder. Open Drive is a window onto those folders, not a replacement for them:

| You do this | What happens |
|---|---|
| Upload from any device | A real file appears in that user's folder on the host, same name, same modified time |
| Edit/replace through Open Drive | The real file is updated in place; the previous version is kept as a plain file in `.opendrive/versions/` |
| Delete through Open Drive | The real file moves (instantly) to `.opendrive/trash/`; restore moves it back; "delete forever" removes the bytes |
| Copy a file into the folder **on the host** | It shows up in Open Drive within about a second (Linux: instantly via inotify; elsewhere within a minute), and syncs to clients |
| Edit/rename/delete on the host | Open Drive sees it too, and clients receive the change |

**Choose where files live**
* **A different place for everyone's folders** (e.g. an external drive): `opend --files /Volumes/MyHD/OpenDrive` / `OPENDRIVE_FILES=...` / `[storage] files = "..."`.
  Each person gets `<that folder>/<email>/`. The folder must already exist; Open Drive will **refuse to start rather than quietly create a new empty library** when the drive is not connected.
* **Use a folder you already have, in place:** admin panel → People → *Change folder*, or `odctl user folder you@example.com "/Volumes/MyHD/My Photos"`.
  Nothing is copied, moved or deleted: the files that are already there simply appear. (You can also pick one during first-time setup.)
* If a library's folder disappears later (drive unplugged, renamed), that library answers "offline" and its index is kept; it is never treated as empty. Reconnect and it resumes.

`.opendrive/` (hidden, inside each library folder) holds only Open Drive's trash, old versions and temp files. Leave it alone, but you may browse it: it is all plain files.
Back your files up with any tool (`rsync`, Time Machine, ...); `odctl backup DEST` adds the index and certificates. There is no at-rest encryption inside Open Drive:
use the host's disk encryption (FileVault, BitLocker, LUKS), which protects every file, Open Drive's or not.

### Building

Nim >= 2.0, OpenSSL 3, SQLite3 (FTS5), libargon2, Node >= 18 + Python 3 (UI build), the `openssl` CLI at runtime; libfuse3 for `odmount mount`. No Nim packages.
`make` builds the UI, embeds it, and produces `bin/opend bin/odctl bin/odmount`.

## Testing

```sh
make test          # server (125) + client incl. FUSE (38) + policy (13) + zero-config setup (24) + plain-file storage model (65) + per-person folders and admin audit (34)
node tests/ui_audit.mjs     # owner + wife in real browsers: separate folders, opt-in read-only audit, transparency notice (14)
node tests/ui_journey.mjs   # a browser with nothing installed: set up, upload, download, invite a phone-sized second user (9)
node tests/ui.mjs <invite-code>      # broader browser checks against a running daemon (18)
make bench         # prints real throughput/latency/memory numbers; asserts nothing
```

## Layout

```
src/odcore/    crypto/SQLite/argon2 FFI, FastCDC chunker, PKI, TLS policy, identity, the file tree over real folders, host-change indexer, GC/scrub
src/opend/     HTTP/1.1 server, WebSocket, auth+pairing, files+sync API, WebDAV, admin API, mDNS, SMTP, embedded assets
src/odmount/   HTTPS client, pairing, mirror engine, inotify, FUSE shim (C) + Nim filesystem
web/           Vue 3 + Vite + Pinia; Material You theming; icons bundled offline; ICU messages; PWA shell
tests/         e2e (server), client_e2e, policy_e2e, ui.mjs, bench.py
docs/          SPEC.md (the corrected spec), STATUS.md (verification, performance, deviations)
packaging/     launchd plist, macOS .pkg script, od-agent (Swift), systemd unit, Windows notes
```

## Security model in one paragraph

Everything that leaves the host is inside TLS 1.3 (AES-256-GCM / ChaCha20 / AES-128-GCM; no renegotiation, no 0-RTT). The host runs a private
CA that is name-constrained to private network names; clients pin it. Device certificates give mutual TLS for native clients, and bearer tokens are
bound to the device certificate, so a stolen token alone is useless and revocation is immediate. Passwords are Argon2id; optional/enforceable TOTP;
CSRF double-submit + Origin checks; strict CSP; user content is never rendered same-origin; rate limits on every auth path; append-only audit log.
Symlinks inside a library are never followed (reads and writes cannot be redirected outside it). There is no at-rest encryption inside Open Drive (use the host's disk encryption) and TLS does not hide message sizes or timing.
