# Status: what is built, what is verified, what is not

Everything below was run in this repository on Linux x86-64 (4 vCPU VM, OpenSSL 3.0.13). **There was no macOS or
Windows machine available**, so anything macOS/Windows-specific is written but unverified, and is marked as such.

## Verification summary

| Suite | What it proves | Result |
|---|---|---|
| `tests/e2e.py` (`make test-server`) | transport gates, identity, files/chunking, search, sharing, ODS/1 sync, conflicts, WebDAV, pairing, revocation, WebSocket, egress surface, mDNS payload | 125 / 125 |
| `tests/client_e2e.py` (`make test-client`) | `odmount`: pairing, mirror (push, pull, delta, live inotify, renames, conflicts, symlink/hardlink/mode/xattr), FUSE mount (read, write, rename, truncate, delete), revocation | 38 / 38 |
| `tests/policy_e2e.py` (`make test-policy`) | `require_totp` enforcement, TOTP, SMTP invite delivery against a fake SMTP server | 13 / 13 |
| `tests/setup_e2e.py` (`make test-setup`) | zero-config first run: no config/`init`; setup code from LAN, no code on loopback; setup closes after the owner exists; opt-in LAN admin | 24 / 24 |
| `tests/library_e2e.py` (`make test-library`) | the plain-file storage model: uploads are real files; host-side create/edit/rename/delete/copy-in appear without restart; trash and versions are plain files; move/copy are filesystem operations; chunks come from real files (and a new file can be assembled from existing ones); symlinks cannot be followed; `.opendrive` is unreachable; adopting an existing folder in place (no copy); offline/unplugged/replaced drive handling; refusing to start on a missing files folder; scrub detects silent corruption | 65 / 65 |
| `tests/audit_e2e.py` (`make test-audit`) | separate per-person folders; admin audit is off by default, owner-only switch, read-only (no write/delete/move), blocked for members and (by default) from the LAN listener, audited per access, transparent to users, instantly revocable; deliberate sharing unaffected | 34 / 34 |
| `tests/ui_audit.mjs` (real Chromium) | owner and wife in separate browsers: wife sees only her files; owner flips the admin switch, browses her folder read-only with a banner, downloads a file, sees the access in the audit log; wife's Settings reflects the switch | 14 / 14 |
| `tests/ui_journey.mjs` (real Chromium) | a browser with nothing installed: set up the owner, upload, download byte-identical, owner invites a second person, second person signs up on a phone-sized screen and uploads, isolation between users, no third-party requests | 9 / 9 |
| `tests/ui.mjs` (real Chromium) | login/invite, upload, preview, grid/list, context menu, details, theming (light/dark/seed), trash, search, a11y names, phone width, RTL, **zero outbound requests** | 18 / 18 |

The CI-gate tests named in the spec exist and pass: `tls_version_is_13` (TLS 1.2/1.1 refused), `no_weak_suites` (a suite outside the
allowlist is refused; each allowed suite negotiates), `pinning_enforced` (default trust store rejects the host; a client cert from a rogue CA
fails the handshake), `plaintext_never_leaves_host` (see "Deviations" for how this is checked), and PSK resumption.
`throughput_parity` is **not** implemented (it needs a 10 GbE reference rig).

## Measured performance (`make bench`, this VM)

| Metric | Spec target | Measured here | Verdict |
|---|---|---|---|
| Host write throughput, 1 stream (TLS + FastCDC + SHA-256 + write) | ≥ 1.1 GB/s | **~90 MB/s** | **Not met.** CPU-bound in one thread (chunker ≈ 240 MB/s, SHA-256 ≈ 500 MB/s per core, plus TLS and disk). The daemon is a single-threaded event loop. |
| Host read throughput, 1 stream over TLS | ≥ 1.1 GB/s | ~930 MB/s (plain `read`+TLS) | Not met on this VM; the NIC was loopback, no 10 GbE was available. |
| AES-256-GCM raw speed (1 core) | "not the bottleneck" | ~10 GB/s | True: encryption is not the limit, our single thread is. |
| Small-file PUT latency p95 (new TLS connection each, incl. handshake) | < 500 ms | **48 ms** | Met. |
| Idle RSS | < 1 GB | **12 MiB** | Met. |
| RSS while streaming a 512 MiB upload | n/a | ~87 MiB (flat) | Bounded (after fixing a leak found by this very benchmark; see git history). |
| Directory listing, 2,000 entries of 200,000 files | n/a | 21 ms | – |
| Filename search over 200,000 files | n/a | 46 ms | – |
| RSS with a 200,000-file index | < 8 GB @ 10 M files | 126 MiB (index.sqlite 42 MiB) | 10 M files / 100 TB **not tested**. |
| 1 GB file, 1 chunk changed | ≤ 4 MiB transferred | 1 chunk: avg 4 MiB, **max 8 MiB** (measured 1-of-13 at 64 KiB avg) | Met on average; worst case is one max-size chunk (8 MiB), so "≤ 4 MiB" is only true on average. |
| Web UI initial JS | ≤ 180 KB gzip | **~95 KB** (app 78 + ICU 12 + colour 4) | Met. TTI not measured. |
| Mount read latency (cached) | < 2 ms | not measured | – |

Path to the throughput target (not done): multi-threaded chunk+hash pipeline, fewer buffer copies in the chunker, `kTLS`/`sendfile`
on Linux hosts, and moving blocking disk I/O off the event loop.

## Deviations from the original spec (and why)

These are deliberate. Most fix problems in the spec itself; a few are honest scope cuts.

**Fixed spec problems**
1. **"No TLS configuration exists" vs. a name-constrained, rotating CA.** Kept: no TLS settings. But the CA is now *name-constrained* to
   `.local`, `.opendrive.internal`, `localhost` and RFC 1918/CGNAT/link-local/loopback ranges, so trusting it system-wide cannot be abused to impersonate
   public sites. The host certificate lists the current LAN addresses and is re-issued by the same CA at daemon start when they change (observed
   during development). Clients pin the CA, not the leaf, so they need no re-pairing. A long-running daemon does not re-issue until restart.
2. **Typed pairing code had no MITM protection** (the QR carried a fingerprint, the typed code did not). Replaced with a protocol where the host
   proves knowledge of the secret with `HMAC(secret, nonce ‖ leaf-cert-fingerprint)` *before the client trusts anything*, so a relay with a
   different certificate cannot answer. The code is 80 bits (16 base32 characters), not 6 digits/words. Tested, including wrong code, reuse,
   and a QR with a wrong CA fingerprint.
3. **Browsers cannot silently install a CA.** The "10 seconds, once" claim is false for browsers. The plaintext port serves a `/pair` page and
   the public CA with per-OS install commands and the fingerprint to compare out of band. `odmount pair --install-ca` automates it for the client.
4. **0-RTT removed.** Early data is never accepted (replay safety by construction); reconnects use 1-RTT PSK resumption, which is cheap on a LAN.
5. **"Zero-copy sendfile with TLS"** is only possible with kTLS (Linux). Dropped the claim; the data path copies.
6. **Admin UI contradiction.** There is one SPA. Admin APIs and the Admin view exist **only on the loopback listener (127.0.0.1:7779)**, which also
   rejects non-localhost `Host` headers (DNS-rebinding defence). `odctl` works on the same index directly.
7. **At-rest encryption removed** as the spec's §20.7 says; FileVault is the answer. The leftover config key and §11 bullet are gone.
8. **No shared chunk store.** The first version stored files as opaque, deduplicated chunks (unreadable without Open Drive, not browsable, no way to adopt an existing
   folder). Files are now ordinary files in the user's own folder; dedup is network-level only, per user, and `have` can never be used to probe other users' content. (Old text: a chunk uploaded by
   one user was stored once but only reported present to users who uploaded it.)
9. **Port 7777** is a permanent redirect-only listener (plus the public CA / pair page), not "closed after first navigation".
10. **Metadata path vs. a file called `meta`.** `/api/v1/file/{path}/meta` works as in the spec *unless a real file named `meta` exists there*;
    `/api/v1/meta/{path}` is the unambiguous form.

**Scope cuts / differences**
- **Protocol is "ODS/1 over HTTPS"** (HTTP/1.1 + keep-alive + JSON/octet-stream, change journal with long-poll and a WebSocket push channel),
  not custom length-prefixed multiplexed binary frames, and **HTTP/2 / ALPN `ods/1` are not implemented**.
- **Bearer tokens are opaque random tokens** (hash stored server-side), not signed tokens. Equivalent security, simpler revocation.
- **Version vectors:** a per-node vector is stored and bumped, but conflict *detection* uses the server's per-node revision (`base_rev`), since
  the server is the single serialisation point. LWW on `(mtime, device id)` is deterministic; the loser is kept as exactly one
  `.conflicts/<name> (conflict <device> <ts>)` per node.
- **No `trees/<user>/<snapshot>` manifest snapshots.** The tree lives in SQLite; history is per-file versions (last 50) + trash.
- **Sparse files** are stored dense; **hardlinks** are recorded as a group id and re-created by `odmount` mirror;
  extended attributes are preserved on Linux (`user.*`); macOS/Windows metadata (resource forks, ACLs, alternate streams) is not.
- **Watchers:** Linux inotify only. macOS FSEvents and Windows ReadDirectoryChangesW backends are *not implemented*; other platforms fall
  back to a 2-second stat-walk. Startup does one catch-up scan.
- **mDNS:** the host announces `_opendrive._tcp` (payload verified to contain only name/port/fingerprint). The client does not browse mDNS; it
  relies on the OS resolving `<host>.local`.
- **TLS record padding is not applied**, so on-the-wire sizes and timing are observable; the "no sizes" language in the original §20 is not
  claimed. X25519MLKEM768 is enabled automatically when the linked OpenSSL supports it (3.5+); this build's OpenSSL 3.0 uses X25519.
- **Static linking:** macOS cannot link fully statically. The binaries are self-contained apart from system OpenSSL, SQLite, libargon2
  (and libfuse3 on Linux for `odmount`).
- **First-run wizard** is `odctl init` (CLI), not a localhost web wizard.
- **`plaintext_never_leaves_host`** is checked without packet capture: the test asserts the only listening sockets are the three documented TCP ports
  and UDP 5353, that the plain port serves only redirects + the public CA, that no connection to a non-loopback peer is established, and that the exact
  mDNS bytes contain only `{name,port,fp}`. It does not sniff the wire.

## Not implemented / not verified
- **Windows client** (WinFsp drive letter, `odmount.exe`): not implemented. Use WebDAV (`packaging/windows/README.md`).
- **macOS client mount** (macFUSE/FSKit): not implemented; mirror mode compiles in principle but is untested there.
- **`od-agent`** (menu-bar app): Swift source in `packaging/macos/od-agent`, **never compiled** (no macOS here).
- **`.pkg` installer script** (`packaging/macos/build-pkg.sh`) and launchd plist: **untested**. A systemd unit is provided for Linux.
- Signed/notarised builds: n/a.
- 10 M files / 100 TB scale, 10 GbE throughput, long-soak/crash-recovery testing: **not done**.
- Service worker: served and registered by the app, but could not be exercised in the headless test (needs a browser that trusts the CA).
- **Storage model v2 is not compatible with v1** (opaque chunk store) instances; v1 never shipped to anyone, so there is no migrator and the daemon refuses an old index with a clear message.
- Large trees: the first index of a very large existing folder walks it once (one folder at a time, yielding to requests); a 10 M-file library has not been tried. A host-side change inside a folder with more than the inotify watch limit is picked up by the periodic walk instead of instantly. macOS FSEvents / Windows watchers are not implemented (periodic walk only).
- Files are indexed once they have been unchanged for ~2 s, so a file copied in appears a couple of seconds later. A folder copied into an adopted library is walked completely.
- Copying a very large folder through the API is a synchronous disk copy (it blocks other requests while it runs).
- Extended attributes sent by clients are stored in the index only (not written onto the host files).
- On-demand mount is single-threaded (libfuse `-s`) and writes are committed whole-file-on-close (chunk delta applies to the upload, not to
  in-place block writes); there is no placeholder-file integration with Finder/Explorer.

## Hosting platforms (what is actually true)
| Host | Verified | Notes |
|---|---|---|
| Linux | **yes** (all suites) | |
| macOS | **no** | Compiles from the same sources in principle (`caffeinate`, `getifaddrs`, `fsync` paths are POSIX/macOS-aware) but was never built or run. `build-pkg.sh`, the launchd plist and `od-agent` are untested. |
| Linux VM on macOS/Windows | by analogy | Bridged network works like bare metal. With NAT the VM cannot see the address clients use, so set `OPENDRIVE_EXTRA_IPS` (certificate SAN) and reach it by that IP. mDNS does not cross NAT. |
| Docker | **no** (recipe only) | `Dockerfile` / `docker-compose.yml` follow the zero-config path; the admin listener is published to the Docker host's loopback only. |
| Windows native | **no, not built** | Blockers, in order: (1) certificate generation shells out to the `openssl` CLI, which Windows lacks — needs in-process X.509 via libcrypto (also removes a runtime dependency everywhere); (2) interface enumeration uses `getifaddrs` (needs `GetAdaptersAddresses`); (3) mDNS socket options (`SO_REUSEPORT`) and multicast join differ on Winsock; (4) `fsync`/sleep-assertion equivalents (`FlushFileBuffers`, `SetThreadExecutionState`); (5) shipping OpenSSL/SQLite/argon2 DLLs and a mingw or MSVC build; (6) a Windows machine or CI runner to test it on. Until then Windows users run the Docker image or a WSL2 distro; Windows *clients* need nothing (browser, or WebDAV for a drive letter). |

**Where files live:** ordinary files in ordinary folders on the host (see README). An external drive is supported by pointing `storage.files` (or one user's folder) at it; the daemon refuses to run, and libraries go offline, rather than start empty when the drive is missing.

**Clients:** any device with a browser and a network path to the host is a full client (browse, upload, download, preview, search, share, trash,
version restore, invite acceptance, 2FA, theme). `odmount` is optional and only adds a mounted drive or synced folder. One unavoidable first-visit step:
the host is its own CA, so a browser shows a one-time certificate warning unless the CA is trusted on that device; a publicly trusted certificate would
avoid it but needs a domain and internet access, which this LAN-first design does not assume.
