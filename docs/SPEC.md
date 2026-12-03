# Open Drive — Product & Technical Spec (v1.0, as built)

This is the original spec with its inconsistencies resolved and rewritten to match the implementation. Items that are *targets rather than
results* are marked **(target)**; `STATUS.md` has measured numbers and every deviation from the original text.

## 1. Summary
Open Drive is a single-daemon private cloud for an always-on Mac (Linux also works). It serves a Material You web UI, a block-level sync engine
with no arbitrary caps, WebDAV, and a native client that gives a mirrored folder or an on-demand mounted drive. Identity is an email address;
the admin provisions emails on the host and nothing else grants access. LAN-only by default.

**Goals:** drop-in LAN replacement for Nextcloud sync · zero cloud dependency (no outbound calls unless SMTP is configured) · no file-size caps,
extension blacklists, path-length caps, full-file re-uploads or conflict explosions · real drives on clients · email-only auth · first-party-quality UI.
**Non-goals:** public-internet exposure by default · mobile apps · multi-tenant SaaS · plugin marketplace.

## 2. Components
| Handle | Role | Runs on |
|---|---|---|
| `opend` | REST + WebSocket API, embedded SPA, ODS/1 sync, WebDAV, mDNS responder, identity | host (launchd/systemd), one binary + system OpenSSL/SQLite/libargon2 |
| `odctl` | admin CLI (works on the index directly; also while the daemon is stopped) | host |
| `odmount` | client: pairing, mirror mode, on-demand FUSE mode | client PCs (Linux complete; see STATUS) |
| `od-agent` | menu-bar status + pairing QR + sleep assertion | host (macOS; unbuilt) |
| Admin panel | the same SPA; admin routes exist **only on the loopback listener** `127.0.0.1:7779` | host |

Listeners: `:7778` TLS 1.3 (LAN) · `127.0.0.1:7779` TLS 1.3 (admin; non-localhost `Host` refused) · `:7777` plain HTTP = permanent `308` redirect to TLS
plus the *public* CA certificate and a `/pair` instructions page. Nothing else listens (verified by test). UDP 5353 for mDNS.

### 2.1 First run, platforms, clients
- `opend` with no arguments runs: it creates the CA, certificates and database itself (default data directory per OS/user, `OPENDRIVE_*` environment overrides) and, while no user exists, prints a one-time **setup code**. The first visitor creates the owner at `/setup`: no code is needed at the loopback admin address, the printed code is required from any other device. Setup then closes permanently.
- **Any device with a browser is a full client**; the native client is optional and only adds a mounted drive or synced folder.
- Host platforms: Linux (tested), macOS (same source, unverified), Linux VM, Docker; native Windows is not built (see STATUS.md).
- `[server] admin_bind` / `admin_from_lan` and `extra_ips` / `public_host` exist for headless hosts, containers and NAT'd VMs; the defaults keep administration on the host's loopback.

## 3. Storage layout
Two separate things, deliberately:

**Your files** are ordinary files and folders in each user's *library folder*: by default `<files>/<email>/`, where `<files>` is `[storage] files` (default `<root>/files`),
or any existing folder an administrator assigns to a user (used in place, nothing copied). Names, paths, modified times and permission bits are the real ones.
```
<library>/                  the user's files, exactly as browsed
<library>/.opendrive/       hidden, reserved name (not reachable through the API)
    lib-id                  marker proving this is the library Open Drive indexed (an unplugged/replaced drive is detected)
    tmp/                    uploads being assembled (renamed into place atomically)
    versions/               previous contents of overwritten files, plain files
    trash/                  deleted items (whole folders move as one rename), plain files
```
**Open Drive's own data** (`[storage] root`): `index.sqlite` (an *index* over the libraries: names, revisions, the change journal, shares, users, devices, FTS5 text index,
cached chunk lists), `certs/`, `staging/` (chunks of uploads not yet committed, swept after 24 h) and `audit.jsonl`. The index can be rebuilt from the libraries
(`odctl reindex`); what would be lost is only revision numbers, share rules and trash/version bookkeeping.

Write path: an upload streams into `.opendrive/tmp/`, is verified, then one atomic `rename` puts it in place (readers see the old file or the new one, never half of one).
Delete, restore, move are single renames. Path resolution refuses any path that crosses a symlink. If the library folder is missing, or lacks its marker while files are
indexed, the library is **offline** (HTTP 503): nothing is created, deleted or re-indexed, so an unplugged external drive is never mistaken for an empty one.
Changes made on the host are detected (inotify on Linux, periodic stat-walk everywhere; half-written files wait until they stop changing), journaled and pushed to clients.
`odctl scrub` fingerprints files and later detects silent corruption (same size and mtime, different bytes); `odctl gc` removes stale staging/temp/orphaned versions;
`odctl backup` copies the index and certificates (back the plain folders up with any tool).

## 4. Sync engine (ODS/1)
| Feature | Behaviour |
|---|---|
| Chunking | FastCDC (normalised, gear table from a fixed seed so every implementation cuts identically): min 512 KiB, avg 4 MiB, max 8 MiB — parameters are served by the handshake and used by every client |
| Delta | only changed chunks move, both directions; clients reuse chunks of the previous local version; chunk boundaries and hashes are computed **from the real files on demand** (cached against size/mtime/inode, invalidated by any host-side edit); a new file can be assembled server-side from chunks of files already in the same library; rename/move are one filesystem rename |
| Resume | upload is `have` → `PUT chunk` for the missing ones → `commit`; an interrupted transfer repeats only unacknowledged chunks; commit is idempotent |
| Size / names | no size cap (streamed); no extension filter; paths are bytes, any length the OS allows, stored exact and indexed case-folded; per-user case-sensitivity flag |
| Metadata | mtime/birthtime (ns), mode (exec bit), symlinks, hardlink groups, xattrs (Linux `user.*`); sparse files are stored dense |
| Conflicts | per-node revision (`base_rev`) detects concurrent edits; deterministic last-writer-wins on `(mtime, device id)`; the loser is kept as exactly one `.conflicts/<name> (conflict <device> <timestamp>)` per node |
| Change feed | server journal (`/sync/changes?since=N&wait=30` long-poll, plus WebSocket push); clients behind the 90-day journal floor get `reset` and re-snapshot |
| Watching | Linux inotify (renames become server-side moves); one catch-up scan at startup; other platforms: 2 s stat-walk fallback |
| Dedup | **network** dedup only: `have` reports chunks that already exist in the same user's library, so unchanged data is never re-sent. There is no shared chunk store and therefore no cross-user storage dedup (a deliberate trade for plain files) and no way to probe other users' content |
| Versions & trash | last 50 versions per path (plain files in `.opendrive/versions`); deleted items move to `.opendrive/trash` until purged; restore of a folder restores its subtree; trashing the same name twice keeps both |
| Transport | ODS/1 is carried over the HTTPS API (HTTP/1.1 keep-alive); not custom binary multiplexing |

## 5. Identity & access
- Identity = email. Admin adds an email (`odctl user add` or Admin → People) → user in `invited` state + one-time invite code (100 bits, stored hashed, 10 min, single use).
  With SMTP configured the user also gets an e-mail **from the configured admin address** (`[identity] smtp_from`, else the inviting admin's own email) containing a link and the code; without SMTP the admin panel shows the same link + code to hand over directly.
- Redeem: the link opens the invite page with the email already filled in and locked (it cannot be changed) → user chooses a new password (≥ 10 chars, Argon2id t=3 m=64 MiB p=1) → Create & sign in → session. Optional TOTP (RFC 6238); `[security] require_totp=true` makes web sessions unusable until 2FA is set up.
- Roles: `owner`, `admin`, `member`, `guest` (read-only everywhere). Last owner cannot be removed/demoted.
- Web sessions: `HttpOnly; Secure; SameSite=Strict` cookie + CSRF (double-submit header **and** server-side comparison **and** Origin check).
- Native clients: opaque bearer tokens (1 h) + rotating single-use refresh tokens, **bound to the device certificate**; revocation (`odctl device revoke` / Admin) is effective on the very next request.
- WebDAV: HTTP Basic with the account email + account password (no app passwords). There is no second factor on Basic auth, so accounts with TOTP enabled cannot use password-only clients; they sign in through the web interface or a paired device.
- Rate limits on login, redeem, refresh, pairing, Basic auth (per IP and per identity). Uniform error + an always-spent Argon2 verification: no user enumeration.
- **Administrator audit browsing** (opt-in): the owner can enable *Let administrators browse everyone's files*. While on, owners and administrators may list and download any person's files via `?as=<userId>` (UI: *Everyone's files*): strictly read-only, available only where the admin panel is available (loopback listener, or LAN if `admin_from_lan`), every request audited as `admin.browse` (actor, target, method, path), and visible to every user through `GET /api/v1/me` (`adminCanBrowse`) and their Settings. Switching it is itself audited. Default off.
- Audit log (JSON lines): logins/failures, invites, pairing, file deletes/moves, shares, trash, admin actions.

## 6. Transport security (always on, no settings)
- **TLS 1.3 only**; suites `TLS_AES_256_GCM_SHA384`, `TLS_CHACHA20_POLY1305_SHA256`, `TLS_AES_128_GCM_SHA256`; no renegotiation or compression; **early data (0-RTT) disabled**;
  PSK resumption on (tickets). Groups: `X25519MLKEM768` when OpenSSL supports it, else `X25519`, `P-256`.
- **PKI:** a host CA created at init, **name-constrained** to `.local`, `.opendrive.internal`, `localhost` and private/loopback/link-local/CGNAT ranges. The host certificate carries the host's `.local` name and current LAN addresses and is re-issued by the same CA when they change. Device certificates are issued at pairing. Clients pin the CA (no public CA, no ACME, no OCSP).
- **Mutual TLS** for native clients: a client certificate must chain to the host CA or the handshake fails; revoked devices are refused before any request is served.
- **mDNS** (`_opendrive._tcp`) publishes only `{name, port, CA fingerprint}` (tested). It is not a trust anchor.
- Not provided: hiding message sizes/timing (no padding); at-rest encryption inside Open Drive (files are plain on purpose; use FileVault/BitLocker/LUKS).

### 6.1 Pairing (trust bootstrap)
1. The user (Settings → Add a device) or admin (`odctl pair`) creates a pairing secret: 80 bits, 10 minutes, single use, shown as a QR (`opendrive://pair?host=…&port=7778&fp=<CA sha256>&tok=<secret>`) and as `XXXX-XXXX-XXXX-XXXX`.
2. The client connects with TLS *unverified* and records the fingerprint of the leaf certificate it was given.
3. `POST /pair/hello {nonce}` → the host returns `HMAC-SHA256(secret, "od-pair-srv|nonce|leafFp")` for each live secret. The client accepts only if one matches *its own computed value*. A man-in-the-middle with a different certificate cannot produce it. The secret is never sent.
4. Only then does the client fetch the CA (checking it against the QR's fingerprint when present) and pin it.
5. `POST /pair/complete` with `HMAC(secret, "od-pair-cli|nonce|leafFp")`; the host replies with a device certificate + key (generated server-side, delivered once over this authenticated channel), the CA, and tokens. Five failed attempts invalidate every live code.
Browsers cannot do this; they trust the CA manually via `http://<host>:7777/pair` after comparing the fingerprint.

## 7. Web front end
Vue 3 `<script setup>`, Vite, Pinia, Vue Router. **Material You** dynamic colour via `@material/material-color-utilities`: user-selectable seed, derived from a chosen wallpaper (quantiser lazy-loaded), emitted as CSS custom properties, Light/Dark/System persisted per user. Material Symbols via Iconify with **icons bundled at build time and the API provider disabled** (no network). Roboto Flex is bundled. Views: files (list+grid, breadcrumbs, details pane with version history, context menu, drag-and-drop incl. folders and internal moves, previews for image/video/audio/PDF/text), search (filename + full-text for text files ≤ 1 MiB), trash, shares, settings (theme, language, case-sensitivity, 2FA, network drive, device pairing), admin (loopback only). Virtualised lists (windowed rows/cells), route-level code splitting, ≤ 180 KB gzip initial JS **(measured ~95 KB)**, WCAG-oriented (keyboard navigation, roles/labels, focus trap, reduced motion, high-contrast), ICU message format (`intl-messageformat`; English complete, Spanish partial, Arabic sample for RTL), logical-property CSS. PWA: manifest + service worker (shell cache, offline read of cached folder listings), upload queue persisted in IndexedDB.
User content is never rendered same-origin as the app: HTML/SVG/XML are served as `text/plain`, every file response carries `default-src 'none'` and `nosniff`.

## 8. API (all under `https://host:7778`)
| Endpoint | Purpose |
|---|---|
| `POST /api/v1/auth/invite/redeem` · `login` · `refresh` · `password` | identity |
| `GET\|DELETE /api/v1/auth/session` | session info / logout |
| `POST /api/v1/auth/totp/{setup,enable,disable}` | 2FA |
| `GET /api/v1/tree/{path}` | list a directory |
| `GET\|PUT\|DELETE /api/v1/file/{path}` | read (Range, ETag, `?version=`), write (streamed, chunked-TE ok), trash |
| `GET\|PATCH /api/v1/meta/{path}` (alias `/file/{path}/meta`) | metadata, chunk list, versions; rename/mode/mtime/xattrs |
| `POST /api/v1/move` · `copy` | metadata-only move / chunk-sharing copy |
| `GET /api/v1/search?q=` | filename + full-text |
| `GET\|POST\|DELETE /api/v1/share` | internal shares (`?as=<ownerId>` addresses a shared tree) |
| `GET\|POST /api/v1/trash` · `GET\|POST /api/v1/versions` | trash list/restore/purge/empty; version list/restore |
| `GET\|PATCH /api/v1/me` | profile, prefs, usage, case-sensitivity |
| `POST /api/v1/sync/handshake` · `GET /sync/changes` · `GET /sync/snapshot` | ODS/1 negotiation, journal (long-poll), full listing |
| `POST /api/v1/sync/have` · `PUT\|GET /sync/chunk/{sha256}` · `POST /sync/commit` | chunk exchange and atomic commit |
| `GET /api/v1/sync/stream` · `GET /ws` | WebSocket change push |
| `POST /api/v1/pair/{hello,complete,token}` · `GET /pair/ca` | device pairing |
| `/api/v1/admin/{users,users/reinvite,devices,pair,status,audit,gc}` | **loopback listener only** |
| `/dav/*` | WebDAV (PROPFIND, MKCOL, PUT, GET, DELETE, MOVE, COPY, LOCK/UNLOCK (advisory), PROPPATCH (no-op)) |

## 9. Configuration reference (`/etc/opendrive/opend.toml`)
```toml
[server]
bind = "0.0.0.0"
port_http = 7777
port_tls  = 7778
port_admin = 7779          # loopback only
instance_name = "Open Drive"
# public_host = "mac-mini.local"

[storage]
root = "/var/lib/opendrive"
files = ""               # parent of per-user folders (default <root>/files); an explicit path must already exist
rescan_seconds = 60       # safety re-scan for host-side changes (Linux also uses inotify)

[identity]
smtp_host = ""             # empty = never any outbound connection
smtp_port = 465            # 465 implicit TLS, 587 STARTTLS, 25 plain
smtp_user = ""
smtp_pass = ""
smtp_from = ""             # sender of invite e-mail (the admin address); empty = the inviting admin's email
invite_ttl_minutes = 10

[sync]
chunk_min_kib = 512
chunk_avg_mib = 4
chunk_max_mib = 8
conflict_policy = "lww-keep-both"

[security]
require_totp = false
```
There is no TLS section and no at-rest-encryption key, by design.

## 10. Rejected limitations (all verified by tests)
No per-file size caps (40 MB and 512 MiB streamed in tests) · no extension blacklists (`.exe .iso .zip .dll` accepted) · no path-length cap (1,500-character path accepted) · no full-file re-upload on edit (1 of 13 chunks sent for a 1-byte change) · no periodic rescans on Linux (inotify + journal) · no "only syncs when an app is open" (daemon + mount) · no conflict spam (one copy per node) · no cloud round-trips (UI makes zero outbound requests).

## 11. Performance targets **(targets — measured results in STATUS.md)**
≥ 1.1 GB/s LAN throughput on 10 GbE (**not met**: ~80 MB/s ingest, single-threaded) · small-file latency p95 < 500 ms (met: 48 ms) · idle RSS < 1 GB (met: 12 MiB) · UI JS ≤ 180 KB gzip (met: ~95 KB) · 10 M files / 100 TB (untested).

## 12. Naming
Product **Open Drive** (two words); `OpenDrive` in URLs and the scheme `opendrive://`; mDNS `_opendrive._tcp`; binaries `opend`, `odctl`, `odmount`, `od-agent` (`od` is the brand abbreviation); paths `/etc/opendrive/`, `/var/lib/opendrive/`, `/Library/LaunchDaemons/com.opendrive.opend.plist`. The implementation language is not part of any name, path, protocol or API.
