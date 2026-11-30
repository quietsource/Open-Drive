# Open Drive on a Mac, with an external drive — start to finish

> **Honest status:** everything here was written and tested on Linux. I had no Mac, so the macOS path is **untested**. The code was reviewed for macOS
> (fixed constants, junk-file filtering, Homebrew OpenSSL, soft-failing Bonjour), but expect to meet a snag or two on first run. Section 11 says what to send back if you do.

You will end up with: Open Drive running in the background on the Mac, starting at boot; everyone's files stored as **ordinary folders on the external drive**;
and any phone/PC/tablet using it from a browser with nothing installed.

## 0. Intel Macs (e.g. a 2018 Mac mini)
* Fully supported by the instructions below. Homebrew installs to **`/usr/local`** on Intel (not `/opt/homebrew`); the setup script and the service use `brew --prefix`, so nothing to change. A 2018 mini tops out at macOS 15 (Sequoia).
* Homebrew has been reducing official support for Intel Macs, so `brew` may print an "unsupported configuration" warning, and a package may have no prebuilt download for your macOS version, in which case it compiles from source (slower, but it normally works). The web UI ships **prebuilt**, so you do **not** need Node.js or Python; the only packages installed are `nim`, `openssl@3` and `argon2`.
* If Homebrew refuses outright, tell me the exact message. Fallbacks: **MacPorts** (supports Intel: `sudo port install nim openssl3 argon2`; I would adapt the paths in the plist and build flags), or Docker Desktop with the repo's `docker-compose.yml` (untested).

## 1. Prepare the external drive
* **Format:** APFS or *Mac OS Extended (Journaled)* is best. exFAT works (no Unix permissions, fine for plain storage). **Avoid NTFS** (macOS can only read it).
* **Make a folder on the drive for Open Drive**, e.g. `/Volumes/MyDrive/OpenDrive`. Do **not** use the drive's top level: macOS scatters `.Spotlight-V100`, `.fseventsd`, `.Trashes` there.
  (Open Drive ignores those and `.DS_Store` / `._*` files, but a subfolder keeps things tidy.)
* In Finder: select the drive → *Get Info* → make sure **"Ignore ownership on this volume" is unticked**.
* If you encrypt the drive, remember an encrypted volume will not mount by itself after a reboot until someone unlocks it (save its password in Keychain to auto-mount). While it is not mounted Open Drive reports "offline" and **will not** create an empty library elsewhere.
* Existing files on the drive? Either (a) put them in `/Volumes/MyDrive/OpenDrive/<your-email>/` (they appear automatically), or (b) leave them where they are and *adopt* that folder (section 6).

## 2. Mac settings (always-on host)
* *System Settings → Energy*: **Prevent automatic sleeping when the display is off** and **Start up automatically after a power failure**.
* *System Settings → General → Sharing → Local hostname*: pick a simple name (e.g. `mac-mini`). Other devices will reach you at `https://mac-mini.local:7778`.
* Give the Mac a fixed address (router DHCP reservation) so that `https://<ip>:7778` also stays valid.

## 3. Install
Needs Xcode command-line tools (`xcode-select --install`) and [Homebrew](https://brew.sh) (Apple Silicon or Intel).
```sh
git clone https://github.com/quietsource/Open-Drive.git
cd Open-Drive
packaging/macos/setup.sh "/Volumes/MyDrive/OpenDrive"
```
The script installs `nim openssl@3 argon2` with Homebrew, builds (`make all`; the UI is prebuilt), copies `opend odctl odmount` to `/usr/local/bin`, and registers a background
service (`/Library/LaunchDaemons/com.opendrive.opend.plist`) that **runs as you** (so files on the drive belong to you) and restarts if it stops. Read its output; run the
commands by hand if you prefer. Why Homebrew's OpenSSL: macOS's own `openssl` is LibreSSL, which lacks things Open Drive needs, so the service is pointed at OpenSSL 3.

## 4. Let macOS read the drive (once)
*System Settings → Privacy & Security → **Full Disk Access** → "+" → press ⌘⇧G, type `/usr/local/bin/opend` → Open → switch it on.* Then:
```sh
sudo launchctl kickstart -k system/com.opendrive.opend
```
Without this you will see `Operation not permitted` in the log. Also allow incoming connections if macOS asks (or:
`sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add /usr/local/bin/opend --unblockapp /usr/local/bin/opend`).

## 5. First start and first account
```sh
tail -f ~/Library/Logs/opendrive.log
```
You will see the addresses and a **setup code**. On the Mac open **https://localhost:7779** (the admin address; this computer only), accept the one-time certificate warning, and create the
owner account (no code needed at localhost). The optional *Folder for your files* field adopts an existing folder (section 6); leave it empty to use
`/Volumes/MyDrive/OpenDrive/<your-email>/`.

## 6. Existing files on the drive
* **Easiest:** drop them into your folder `…/OpenDrive/<your-email>/` in Finder. They appear in Open Drive within a few seconds of opening the folder in the browser (a periodic scan catches the rest within a minute).
* **Adopt a folder in place:** *Admin → People → Change folder* and enter the full path, e.g. `/Volumes/MyDrive/My Photos`. Nothing is copied or moved. Files already there simply appear.

## 7. Add your wife (separate folder, only hers)
*Admin → People →* enter her email → *Add email*. Give her the one-time code. She opens **https://mac-mini.local:7778** on her phone/PC, chooses *Redeem invite*, sets a password.
Her files live in `…/OpenDrive/<her-email>/` and you cannot see them unless you enable **"Let administrators browse everyone's files"** on that same People page
(read-only, every access logged, and she is told in her Settings that it is on).

## 8. Other devices
Open `https://mac-mini.local:7778` (or the IP). The browser warns **once** that the certificate is from an unknown authority: this host is its own certificate authority.
Compare the fingerprint with `odctl status` and continue, or remove the warning permanently via *Trust this host on this device* on the login page. Upload, download, preview, search,
share and trash work in the browser. A native client (`odmount`) is optional and only adds a synced folder.

## 9. Check it works
1. From a phone: upload a photo. In Finder, open `…/OpenDrive/<your-email>/` — the file is there, readable by Finder/Preview.
2. In Finder, copy another file into that folder. Open the folder in the browser — it appears.
3. Delete the photo in the browser. It moves to `…/<your-email>/.opendrive/trash/` (hidden folder; plain files) and can be restored.
4. Eject the drive (properly). The browser shows the library as offline instead of empty. Reconnect: it resumes.

## 10. Day to day
* **Backups:** your files are plain folders on the drive: back the drive up with Time Machine/`rsync`. Also back up the index + certificates (they hold users, shares and the host identity):
  `OPENDRIVE_FILES="/Volumes/MyDrive/OpenDrive" odctl backup ~/OpenDriveBackup` (run as the same user the service runs as).
* **Update:** `cd Open-Drive && git pull && packaging/macos/setup.sh "/Volumes/MyDrive/OpenDrive"`.
* **Stop/start:** `sudo launchctl bootout system /Library/LaunchDaemons/com.opendrive.opend.plist` / `sudo launchctl bootstrap system /Library/LaunchDaemons/com.opendrive.opend.plist`.
* **Integrity check:** `odctl scrub` detects silent disk corruption. **Reclaim leftovers:** `odctl gc`.
* Not available on macOS yet: the menu-bar app (`od-agent`, unbuilt), the on-demand mounted drive (`odmount mount`, Linux only). FSEvents is not used: changes you make in Finder are noticed when a folder is opened or on the 60-second scan.

## 11. If something goes wrong
Send me the output of: `tail -50 ~/Library/Logs/opendrive.log`, `sw_vers`, `uname -m`, `brew --prefix openssl@3`, and the first error of `make all`. Likely suspects:
| Symptom | Cause / fix |
|---|---|
| `Operation not permitted` in the log | Full Disk Access for `/usr/local/bin/opend` (section 4) |
| Build error mentioning `openssl` / `argon2.h` | `brew install openssl@3 argon2`; run `make` from a shell where `brew --prefix` works |
| Crash at start about `SSL_CTX_set_ciphersuites` or a missing `libssl` symbol | the service is loading LibreSSL: check `DYLD_FALLBACK_LIBRARY_PATH` in the plist points at `$(brew --prefix openssl@3)/lib` |
| `The files folder … does not exist. Is the drive connected?` | the drive is not mounted yet; mount it, then `sudo launchctl kickstart -k system/com.opendrive.opend` |
| `https://mac-mini.local:7778` does not load, the IP does | `.local` name resolution on that device; use the IP |
| Port already in use | something else uses 7777/7778/7779: set `OPENDRIVE_PORT_TLS` etc. in the plist |
