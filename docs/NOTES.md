# Open Drive Notes

A second product in the same app, Google-Docs-style notes that sync the same way your files do. Switch with the
apps button (the 3×3 grid) at the top left of Open Drive; Notes opens at `/notes`.

## How it works
- **A note is a file.** Each note is a small JSON file, `Notes/<id>.odnote`, in your own library folder on the host
  (`id`, `title`, `html`, `text`, `created`, `updated`, `pinned`). So notes are versioned, restorable from the Open Drive
  trash, backed up with your files, and visible in the Files view and in Finder on the host.
- **No new sync protocol.** The web app writes notes with the normal file API; the phone uses WebDAV. Both go through the
  same engine: base revisions, one conflict copy per concurrent edit, the change journal and live change stream.
- **Concurrent edits lose nothing.** If two devices edit one note before syncing, the host keeps both versions and each
  client turns the loser into a new note titled "… (conflict copy)".
- **Formatting.** Headings, bold/italic/underline/strike, bulleted/numbered lists, checklists, quotes, alignment, links.
  HTML from other devices is sanitised on load (no scripts, styles or unknown tags), on the web and on Android.

## Android app (`android/`, APK in `releases/`)
Native Java, Material 3 with Material You colours, minSdk 29 (Android 10: TLS 1.3).
- Notes are stored on the phone and work with no network.
- **Automatic LAN-only sync.** The app syncs when Wi-Fi/Ethernet connects, shortly after each edit, every few seconds
  while open, and in the background about every 15 minutes on unmetered Wi-Fi. It refuses cellular and VPN networks and
  any non-private address. If the host's address changes, it finds the host again with mDNS (`_opendrive._tcp`) by the
  certificate fingerprint the host announces.
- **Security.** TLS 1.3 only, trusting only your host's own certificate authority (never the public CAs), no cleartext.
  First connect shows the CA fingerprint to confirm. It signs in with an **app password** (Open Drive → Settings), which
  can be revoked there at any time.

### Install
1. Copy `releases/OpenDriveNotes-1.0.0.apk` to the phone (or build it, below) and open it; allow "install unknown apps" for
   the app you opened it from. The APK is signed with a debug key, which is fine for sideloading your own build.
2. In Open Drive on your computer: Settings → create an app password.
3. Open Open Drive Notes → tap the sync line (or ⋮ → Sync settings) → **Find my host on this network** → email + app
   password → check the fingerprint → **Trust and connect**.

### Build
`make apk` (needs the Android SDK, `ANDROID_HOME`, JDK 17), or run the *Android Notes APK* GitHub workflow.

## Tests
`make test-notes`: `tests/notes_dav_e2e.py` replays the app's exact requests (first-run folder, listing with revisions,
PUT with base revision, conflicts, delete) against a real host; `tests/ui_notes.mjs` drives the web product in a browser.
The Android UI itself is not covered by automated tests here: it compiles and its protocol is tested, but it has not been
run on a device or emulator.
