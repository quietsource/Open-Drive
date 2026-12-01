# Open Drive for Windows and macOS

One app, one codebase (`desktop/`, Electron). It does three things:
1. **Creates a real drive.** Windows: the next free drive letter (Z:, then Y:, …). macOS: a volume in Finder's sidebar.
2. **Is the full Open Drive interface** (files, sharing, trash, Notes, settings, administration) in its own window.
3. **Lives in the tray / menu bar** so the drive stays available; start-at-login is one click.

The same files are reachable three ways: the drive, this app, and the browser. They are one library on your host.

## How the drive works
Neither OS needs a kernel driver or extra software, because both can mount a WebDAV share as a drive. The app runs a small
bridge on `127.0.0.1` (only this computer can reach it) that forwards to your host's `/dav` over **pinned TLS 1.3** and adds
your sign-in. So the OS never handles certificates or passwords, which is where Windows' own WebDAV mapping usually fails.

```
Explorer / Finder ──http──▶ 127.0.0.1:PORT/OpenDrive ──TLS 1.3, pinned CA──▶ host:7778/dav
```
Safety: requests from web pages (Origin / Sec-Fetch headers) and unexpected Host names are refused, so a website cannot touch
your drive; the host certificate must be issued by the CA you confirmed at setup (checked before any credential is sent).

Code layout: everything is shared except `src/drive/win.js` and `src/drive/mac.js` (the ~40 lines each that mount/unmount).

### Windows notes
- **Two drive modes.** *Best:* WinFsp + the bundled rclone give a real Windows drive with the true size and free space of your
  host's disk, no 50 MB file limit, and better speed. On first run the app offers to install WinFsp (downloaded from the
  WinFsp project and checked against a pinned SHA-256; one administrator approval). *Basic:* without WinFsp, Windows' built-in
  WebDAV mapping is used. It works, but Explorer then shows your **C: drive's** size (a limitation of Windows' WebDAV client,
  which ignores the size the host reports); the real numbers are in the Open Drive sidebar.
- Windows' WebDAV client is off by default and refuses files over 50 MB. On first run the app asks for **one administrator
  approval** to start the *WebClient* service and lift that limit to 4 GB. Without it, mapping or large files fail.
- Explorer shows the label "Open Drive". Disconnect/connect from the tray menu.
- The installer is unsigned: SmartScreen says "Windows protected your PC" → *More info* → *Run anyway*.

### macOS notes
- Apple-silicon `.dmg`. Drag Open Drive to Applications. It is not notarised: first launch, right-click → **Open**
  (or `xattr -dr com.apple.quarantine "/Applications/Open Drive.app"`).
- The drive mounts with macOS's built-in WebDAV client (no admin rights, no extra software).

## First run
Enter the host address (or **Find my host automatically**), your email and an **app password** (Open Drive web → Settings).
The app shows the host certificate's fingerprint for you to confirm, then signs in, creates the drive and opens Open Drive.
Sign in to the interface once with your normal password; the session is remembered.

## Build
- CI: Actions → *Desktop apps* builds both on GitHub's Windows and Apple-silicon runners and attaches them to a release.
- Local: `cd desktop && npm ci && npm run dist:win` (on Windows) / `npm run dist:mac` (on an Apple-silicon Mac).
- Tests (Linux): `make test-desktop` runs the bridge against a real host, with Node and with Electron's own Node, and drives
  the real Electron app headless (setup, fingerprint prompt, wrong password, trusted window, remembered session).
  Creating the drive itself (`net use` / macOS mount) can only be exercised on Windows and macOS.
