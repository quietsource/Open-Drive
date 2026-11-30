# Open Drive

Self-hosted, LAN-first file sync & storage for an always-on Mac (or Linux box) — a Nextcloud alternative that is **one daemon**, speaks
**TLS 1.3 only**, syncs **at the block level with no size or extension caps**, and gives clients a **real mounted drive**.
Identity is **email-based and admin-provisioned**. Implemented in Nim (backend, CLI, client) with a Vue 3 Material You front end.

| Binary | Role |
|---|---|
| `opend` | the daemon: HTTPS API + WebSocket, embedded SPA, ODS/1 sync, WebDAV, mDNS, identity |
| `odctl` | admin CLI: init, users/invites, devices, pairing codes, gc, scrub, backup, audit |
| `odmount` | client: `pair`, `mirror` (full local copy, live) and `mount` (on-demand FUSE drive, Linux) |
| `od-agent` | macOS menu-bar status/pairing QR (Swift source; **unbuilt**, see `docs/STATUS.md`) |

![files](docs/screens/files-light.png)

> **Read [`docs/STATUS.md`](docs/STATUS.md) before relying on this.** It lists what is tested, the measured performance (the 10 GbE target is *not* met —
> ~80 MB/s ingest on a 4-vCPU VM), every deviation from the original spec, and what is not implemented (Windows client, macOS mount, FSEvents,
> `od-agent`/`.pkg` untested).

## Quick start (Linux or macOS host)

Requirements: Nim ≥ 2.0, OpenSSL 3, SQLite3 (FTS5), libargon2, Node ≥ 18 + Python 3 to build the UI, `openssl` CLI at runtime;
libfuse3 for `odmount mount` on Linux. No Nim packages are needed (standard library only).

```sh
make                                   # builds the SPA, embeds it, builds bin/opend bin/odctl bin/odmount
sudo bin/odctl init --admin-email you@example.com     # CA, certificates, owner invite code
sudo bin/opend --config /etc/opendrive/opend.toml     # or install packaging/linux/opend.service / the launchd plist
```

1. Open `https://localhost:7779/invite` on the host (the loopback admin panel), enter the email and the printed one-time code, choose a password.
2. **Add people:** Admin → People → *Add email* (or `odctl user add alice@example.com`). They get a one-time code (10 min); if SMTP is configured they get an e-mail with a link instead.
3. **Trust the host on another machine:** open `http://<host>:7777/pair`, download the CA, **compare its SHA-256 fingerprint with `odctl status`**, install it (commands are on the page).
   Then browse to `https://<host>.local:7778/`.
4. **Pair a computer:** Settings → *Add a device* (or `odctl pair alice@example.com`) shows a QR + 16-character code, then on the client:
   ```sh
   odmount pair XXXX-XXXX-XXXX-XXXX --host mac-mini.local        # or: odmount pair 'opendrive://pair?...'
   odmount mirror ~/OpenDrive            # full local copy, live, bidirectional
   odmount mount  ~/Drive                # on-demand drive (Linux/FUSE); files hydrate when opened
   ```
   Any OS can instead map `https://<host>.local:7778/dav/` as a network drive with an app password (Settings → Network drive).

## Testing

```sh
make test          # server (125 checks) + client incl. FUSE (38) + policy (13)
node tests/ui.mjs <invite-code>      # browser checks against a running daemon (needs Playwright + Chromium)
make bench         # prints real throughput/latency/memory numbers; asserts nothing
```

## Layout

```
src/odcore/    crypto/SQLite/argon2 FFI, FastCDC chunker, block store, PKI, TLS policy, identity, file tree, GC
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
There is no at-rest encryption (use FileVault) and TLS does not hide message sizes or timing.
