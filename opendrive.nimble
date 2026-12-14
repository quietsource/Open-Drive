# Package
version       = "1.0.0"
author        = "Open Drive contributors"
description   = "Self-hosted, LAN-first file sync & storage"
license       = "GPL-3.0-only"
srcDir        = "src"
bin           = @["opend", "odctl", "odmount"]

# Dependencies: the Nim standard library only. System libraries: OpenSSL (libssl/libcrypto 3.x),
# SQLite3 (with FTS5), libargon2, and on Linux libfuse3 for `odmount mount`.
requires "nim >= 2.0.0"
