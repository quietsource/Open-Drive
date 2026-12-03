# Open Notes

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

## Android app: the whole suite in one APK (`android/`)
The app is **Open Drive and Open Notes together**, with the same apps switcher (top left, 3×3 grid) as the web.
- **Open Drive** is the full web interface inside the app: files, upload (including the phone's file picker), download to
  `Downloads/Open Drive`, sharing, trash, settings, administration. It only ever loads your own host, over TLS 1.3, and
  accepts only a certificate issued by the host CA you confirmed at setup. You sign in once with your normal Open Drive
  password (and 2FA code if enabled); the session is kept. If the host is out of reach it says so and offers Notes.
- **Open Notes** is native and offline-first (below). Choosing Notes in the web switcher inside the app opens this
  native screen instead of the web version.

Native Notes details:
Native Java, Material 3 with Material You colours, minSdk 29 (Android 10: TLS 1.3).
- Notes are stored on the phone and work with no network.
- **Automatic LAN-only sync.** The app syncs when Wi-Fi/Ethernet connects, shortly after each edit, every few seconds
  while open, and in the background about every 15 minutes on unmetered Wi-Fi. It refuses cellular and VPN networks and
  any non-private address. If the host's address changes, it finds the host again with mDNS (`_opendrive._tcp`) by the
  certificate fingerprint the host announces.
- **Security.** TLS 1.3 only, trusting only your host's own certificate authority (never the public CAs), no cleartext.
  First connect shows the CA fingerprint to confirm. Notes sync signs in with the same email and password you use in
  Open Drive on the web (change the web password and the phone asks for the new one).

### Install
1. Copy the `OpenDrive-Android-1.0.0.apk` from the [Releases page](https://github.com/quietsource/open-drive/releases) to the phone (or build it, below) and open it; allow "install unknown apps" for
   the app you opened it from. The APK is signed with a debug key, which is fine for sideloading your own build.
2. Open the app → **Find my host on this network** → email + password → check the fingerprint → **Trust and connect**.
   Notes sync uses that password; for the Open Drive side you then sign in once with the same credentials and the
   session is kept.

### Build
`make apk` (needs the Android SDK, `ANDROID_HOME`, JDK 17), or run the *Android Notes APK* GitHub workflow.
No network or Gradle daemon available? `tools/build-apk-local.ps1` rebuilds the
same sources offline with the pre-seeded cache in `.tools` (see
`.tools/README.md`); it is a validation build — the workflow stays canonical.

## Tests
`make test-notes`: `tests/notes_dav_e2e.py` replays the app's exact requests (first-run folder, listing with revisions,
PUT with base revision, conflicts, delete) against a real host; `tests/ui_notes.mjs` drives the web product in a browser.
The Android UI itself is not covered by automated tests here: it compiles and its protocol is tested, but it has not been
run on a device or emulator.

The Drive side of the Android app is the web interface in a WebView; it is covered by the web tests (including the Notes hand-over in `tests/ui_notes.mjs`) but, like the rest of the app, has not been run on a real device.
