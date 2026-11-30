# Status: what is built, what is verified, what is not

Everything below was run in this repository on Linux x86-64 (4 vCPU VM, OpenSSL 3.0.13). **There was no macOS or
Windows machine available**, so anything macOS/Windows-specific is written but unverified, and is marked as such.

## Verification summary

| Suite | What it proves | Result |
|---|---|---|
| `tests/e2e.py` (`make test-server`) | transport gates, identity, files/chunking, search, sharing, ODS/1 sync, conflicts, WebDAV, pairing, revocation, WebSocket, egress surface, mDNS payload | 125 / 125 |
| `tests/client_e2e.py` (`make test-client`) | `odmount`: pairing, mirror (push, pull, delta, live inotify, renames, conflicts, symlink/hardlink/mode/xattr), FUSE mount (read, write, rename, truncate, delete), revocation | 38 / 38 |
| `tests/policy_e2e.py` (`make test-policy`) | `require_totp` enforcement, TOTP, SMTP invite delivery against a fake SMTP server | 13 / 13 |
| `tests/ui.mjs` (real Chromium) | login/invite, upload, preview, grid/list, context menu, details, theming (light/dark/seed), trash, search, a11y names, phone width, RTL, **zero outbound requests** | 18 / 18 |

The CI-gate tests named in the spec exist and pass: `tls_version_is_13` (TLS 1.2/1.1 refused), `no_weak_suites` (a suite outside the
allowlist is refused; each allowed suite negotiates), `pinning_enforced` (default trust store rejects the host; a client cert from a rogue CA
fails the handshake), `plaintext_never_leaves_host` (see "Deviations" for how this is checked), and PSK resumption.
`throughput_parity` is **not** implemented (it needs a 10 GbE reference rig).

## Measured performance (`make bench`, this VM)

| Metric | Spec target | Measured here | Verdict |
|---|---|---|---|
| Host write throughput, 1 stream (TLS + FastCDC + SHA-256 + store) | ≥ 1.1 GB/s | **~80 MB/s** | **Not met.** CPU-bound in one thread (chunker ≈ 240 MB/s, SHA-256 ≈ 500 MB/s per core, plus TLS and disk). The daemon is a single-threaded event loop. |
| Host read throughput, 1 stream over TLS | ≥ 1.1 GB/s | ~660–700 MB/s | Not met on this VM; the NIC was loopback, no 10 GbE was available. |
| AES-256-GCM raw speed (1 core) | "not the bottleneck" | ~10 GB/s | True: encryption is not the limit, our single thread is. |
| Small-file PUT latency p95 (new TLS connection each, incl. handshake) | < 500 ms | **48 ms** | Met. |
| Idle RSS | < 1 GB | **12 MiB** | Met. |
| RSS while streaming a 512 MiB upload | n/a | ~77 MiB (flat) | Bounded (after fixing a leak found by this very benchmark; see git history). |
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
8. **Cross-user dedup is physical only.** `have` would otherwise be an oracle for "does anyone on this host have this chunk". A chunk uploaded by
   one user is stored once but is only reported present to users who uploaded it.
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
- **"Packfiles"** are append-only pack files for chunks < 128 KiB with the index in SQLite (not git-format). Space in packs is not compacted
  (`odctl gc` frees loose chunks and index rows; pack compaction is not implemented).
- **No `trees/<user>/<snapshot>` manifest snapshots.** The tree lives in SQLite; history is per-file versions (last 50) + trash.
- **Sparse files** are stored dense (zero runs dedupe on disk); **hardlinks** are recorded as a group id and re-created by `odmount` mirror;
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
- On-demand mount is single-threaded (libfuse `-s`) and writes are committed whole-file-on-close (chunk delta applies to the upload, not to
  in-place block writes); there is no placeholder-file integration with Finder/Explorer.
