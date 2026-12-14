DUE TO AN ISSUE THE DESKTOP CLIENTS AND ANDROID APPLICATION ARE CURRENTLY PULLED AND BEING REWORKED. USE THE WEB BASED VERSION OF OPEN DRIVE FOR THE TIME
BEING UNTIL THE NEW CLIENTS ARE RELEASED.

# Open Drive

**Self-hosted, LAN-first personal cloud: files, notes, and media in one fast native binary.**

Open Drive stores everyone's files as ordinary folders on your own disk (internal or external drive), serves them over pinned **TLS 1.3**, and includes three integrated apps from the top-right app switcher:

| App | What it does |
| --- | --- |
| **Open Drive** | Fast file manager with 6× parallel uploads, streamed ZIP64 folder downloads, version history, trash, sharing, and full-text search. |
| **Open Notes** | Rich-text notes stored as plain files in your drive, synced across web and the offline-first Android app. |
| **Open Media** | Built-in personal media server (Plex/Jellyfin alternative) for movies, TV shows (auto-grouped by show & season), music, and photos — with Continue Watching, resume, subtitles, and optional `ffmpeg` thumbnails & browser conversion. |

> **Zero lock-in:** Your files live as normal files and folders on your host disk. Drop files into your folder on the host and they appear in Open Drive; upload media in **Open Drive** or **Open Media** (saved to `/Media`) and it's immediately playable.

---

## Apps & Downloads

Download installers and APKs from the **[Releases page](https://github.com/quietsource/Open-Drive/releases)** or the latest **GitHub Actions** artifacts:

- **Windows** (`OpenDrive-Setup-1.0.0.exe`) — Native **Nim-WebUI** desktop app. Mounts your Open Drive as a real Windows drive letter (WinFsp + bundled `rclone`, with built-in WebDAV fallback) and opens the full Open Drive interface in a native window.
- **macOS (Apple Silicon)** (`OpenDrive-1.0.0-arm64.dmg`) — Native **Nim-WebUI** desktop app. Mounts your Open Drive in Finder via macOS NetFS and opens the full Open Drive interface.
- **Android** (`OpenDrive-Android-1.0.0.apk`) — Full Open Drive + **offline-first Open Notes** (create and edit notes with no connection; they auto-sync whenever your phone reconnects to your home Wi-Fi).
- **Web** — Works in any browser on your LAN with nothing to install (`https://<host>:7778`).
- **Linux / CLI** — `odctl` (host management) and `odmount` (FUSE3 mount & sync).

---

## Quick Start (Host Server)

### macOS (Homebrew or MacPorts)
```sh
# Install dependencies (ffmpeg is optional, enables Open Media thumbnails & video conversion)
brew install nim openssl@3 argon2 git ffmpeg
# Or with MacPorts:
# sudo port selfupdate && sudo port install nim openssl3 argon2 git ffmpeg

git clone https://github.com/quietsource/Open-Drive.git
cd Open-Drive
packaging/macos/setup.sh "/Volumes/MyDrive/OpenDrive"
```
Then grant `/usr/local/bin/opend` **Full Disk Access** in *System Settings → Privacy & Security*, restart the service, and open `https://localhost:7779` to create your owner account. See [docs/MACOS.md](docs/MACOS.md) for the full guide.

### Linux
```sh
# Debian / Ubuntu dependencies
sudo apt-get install -y gcc libssl-dev libsqlite3-dev libargon2-dev libfuse3-dev pkg-config ffmpeg

git clone https://github.com/quietsource/Open-Drive.git
cd Open-Drive
make all
./bin/opend --files /path/to/your/storage
```
Open `https://localhost:7779` on the host to create the owner account, then connect from any device on your LAN at `https://<host-ip>:7778`.

### Docker
```sh
docker compose up -d
```

---

## Performance & Security

- **Blazing LAN throughput:** Built in compiled Nim with `TCP_NODELAY`, `512 KiB` async socket reads, `4 MiB` disk/media/ZIP streaming buffers, HTTP Range seeking, and `6×` concurrent web uploads.
- **LAN-first & private by default:** No third-party cloud, no telemetry, no outbound calls. Every host generates its own private CA and enforces **TLS 1.3** (with hybrid post-quantum key exchange where OpenSSL 3.5+ supports it).
- **Real filesystem storage:** SQLite (+ FTS5) is only an index over your real folders. External drives are detected safely — if unplugged, Open Drive marks the library offline instead of creating an empty folder.

---

## Tech Stack

- **Server (`src/`):** Nim 2.2+, OpenSSL 3, SQLite3 (FTS5), Argon2id, optional `ffmpeg` for Open Media.
- **Web UI (`web/`):** Vue 3, Pinia, Vue Router, Vite 6 — pre-bundled into `web/dist.bin` and embedded into `opend` (no Node.js needed to run the server).
- **Desktop (`desktop/`):** Nim + `nim-webui` (native WebView2 on Windows, WKWebView on macOS) + local pinned-TLS WebDAV/HTTP bridge.
- **Android (`android/`):** Native Java + Material 3 + OkHttp TLS 1.3 + offline-first `NoteStore` & background Wi-Fi `SyncManager`.

---

## Documentation

- [docs/MACOS.md](docs/MACOS.md) — Setting up an always-on macOS host with an external drive
- [docs/DESKTOP.md](docs/DESKTOP.md) — Windows & macOS desktop apps and drive mounting
- [docs/NOTES.md](docs/NOTES.md) — Open Notes architecture and sync
- [docs/SPEC.md](docs/SPEC.md) — Protocol, security model, and storage design

---

## License

Open Drive is licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE) for details.
