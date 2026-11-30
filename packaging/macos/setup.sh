#!/bin/bash
# One-shot Open Drive host setup for macOS (Intel or Apple Silicon).  UNTESTED on a real Mac (written without one):
# read the output as it runs.
#
#   packaging/macos/setup.sh "/Volumes/MyDrive/OpenDrive"
#
# Prefers MacPorts; falls back to Homebrew. Builds from source, installs to /usr/local/bin, and registers a
# background service that runs as you and starts at boot.
set -euo pipefail
cd "$(dirname "$0")/../.."

FILES="${1:-}"
[ -n "$FILES" ] || { echo "usage: $0 /Volumes/<YourDrive>/OpenDrive   (a folder ON the drive, not the drive's top level)"; exit 2; }
PARENT="$(dirname "$FILES")"
[ -d "$PARENT" ] || { echo "'$PARENT' does not exist. Is the drive plugged in and mounted?"; exit 1; }
[ "$PARENT" != "/Volumes" ] || { echo "Use a folder inside the drive, e.g. /Volumes/MyDrive/OpenDrive"; exit 1; }
mkdir -p "$FILES"
xcode-select -p >/dev/null 2>&1 || { echo "Install the Xcode command-line tools first:  xcode-select --install"; exit 1; }

# ---- dependencies: nim (>= 2), OpenSSL 3, argon2. The web UI ships prebuilt (no Node.js / Python needed).
if [ -x /opt/local/bin/port ]; then
  echo "==> installing build dependencies with MacPorts (asks for your password)"
  sudo /opt/local/bin/port -q selfupdate
  sudo /opt/local/bin/port -q install nim openssl3 argon2 || sudo /opt/local/bin/port -q install openssl3 argon2
  PFX=/opt/local; OSSL=/opt/local/libexec/openssl3
  export PATH="/opt/local/bin:$PATH"
elif command -v brew >/dev/null 2>&1; then
  echo "==> MacPorts not found; using Homebrew"
  brew install nim openssl@3 argon2 >/dev/null
  PFX="$(brew --prefix)"; OSSL="$(brew --prefix openssl@3)"
else
  echo "Install MacPorts first (https://www.macports.org/install.php), then run this again."; exit 1
fi
[ -f "$OSSL/lib/libssl.3.dylib" ] || { echo "OpenSSL 3 not found at $OSSL/lib (expected libssl.3.dylib)"; exit 1; }
[ -f "$PFX/lib/libargon2.dylib" ] || [ -f "$PFX/lib/libargon2.a" ] || { echo "argon2 not found under $PFX/lib"; exit 1; }
[ -x "$OSSL/bin/openssl" ] || { echo "openssl binary not found at $OSSL/bin/openssl"; exit 1; }

# the packaged Nim may be too old; Open Drive needs 2.0 or newer. Build the official release from source if so.
NIMMAJOR="$(nim --version 2>/dev/null | sed -n 's/.*Version \([0-9]*\)\..*/\1/p')"
if [ -z "$NIMMAJOR" ] || [ "$NIMMAJOR" -lt 2 ]; then
  echo "==> Nim 2.x not available from the package manager; building Nim 2.2.6 from source (about 5 minutes)"
  curl -fsSL https://nim-lang.org/download/nim-2.2.6.tar.xz | tar -xJ -C "$HOME"
  (cd "$HOME/nim-2.2.6" && sh build.sh && ./bin/nim c -d:release koch && ./koch boot -d:release)
  export PATH="$HOME/nim-2.2.6/bin:$PATH"
fi
nim --version | head -1

echo "==> building (daemon + tools; UI is prebuilt)"
make all

echo "==> installing to /usr/local/bin (asks for your password)"
sudo mkdir -p /usr/local/bin
sudo install -m 0755 bin/opend bin/odctl bin/odmount /usr/local/bin/

echo "==> registering the background service (runs as $(id -un))"
mkdir -p "$HOME/Library/Logs"; : > "$HOME/Library/Logs/opendrive.log"
PLIST=/Library/LaunchDaemons/com.opendrive.opend.plist
sed -e "s#__USER__#$(id -un)#g" -e "s#__HOME__#$HOME#g" -e "s#__FILES__#$FILES#g" -e "s#__OSSL__#$OSSL#g" -e "s#__BREW__#$PFX#g" \
    packaging/macos/com.opendrive.opend.plist | sudo tee "$PLIST" >/dev/null
sudo chown root:wheel "$PLIST"; sudo chmod 644 "$PLIST"
sudo launchctl bootout system "$PLIST" 2>/dev/null || true
sudo launchctl bootstrap system "$PLIST"

cat <<EOF

Open Drive is starting. Watch it come up:    tail -f "$HOME/Library/Logs/opendrive.log"

IMPORTANT, once: macOS must let the service read your external drive.
  System Settings > Privacy & Security > Full Disk Access > "+" > press Cmd+Shift+G, type /usr/local/bin/opend > Open > switch it on.
Then restart it:    sudo launchctl kickstart -k system/com.opendrive.opend

Your files will be ordinary folders under:   $FILES/<email>/
EOF
