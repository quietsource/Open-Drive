#!/bin/bash
# One-shot Open Drive host setup for macOS.  UNTESTED on a real Mac (written without one): run the steps
# one at a time the first time, and read the output.
#
#   packaging/macos/setup.sh "/Volumes/MyDrive/OpenDrive"
#
# Builds from source, installs to /usr/local/bin, and registers a background service that runs as you.
set -euo pipefail
cd "$(dirname "$0")/../.."

FILES="${1:-}"
[ -n "$FILES" ] || { echo "usage: $0 /Volumes/<YourDrive>/OpenDrive   (a folder ON the drive, not the drive's top level)"; exit 2; }
PARENT="$(dirname "$FILES")"
[ -d "$PARENT" ] || { echo "'$PARENT' does not exist. Is the drive plugged in and mounted?"; exit 1; }
[ "$PARENT" != "/Volumes" ] || { echo "Use a folder inside the drive, e.g. /Volumes/MyDrive/OpenDrive"; exit 1; }
mkdir -p "$FILES"

command -v brew >/dev/null || { echo "Homebrew is required: https://brew.sh"; exit 1; }
echo "==> installing build dependencies (Homebrew)"
# Node.js/Python are NOT needed: the web UI ships prebuilt (web/dist.bin). Fewer packages also means fewer source builds on Intel Macs.
brew install nim openssl@3 argon2 >/dev/null
BREW="$(brew --prefix)"; OSSL="$(brew --prefix openssl@3)"      # /opt/homebrew on Apple Silicon, /usr/local on Intel

echo "==> building (daemon + tools; UI is prebuilt)"
export PATH="$OSSL/bin:$PATH"
make all

echo "==> installing to /usr/local/bin (asks for your password)"
sudo mkdir -p /usr/local/bin
sudo install -m 0755 bin/opend bin/odctl bin/odmount /usr/local/bin/

echo "==> registering the background service (runs as $(id -un))"
mkdir -p "$HOME/Library/Logs"; : > "$HOME/Library/Logs/opendrive.log"
PLIST=/Library/LaunchDaemons/com.opendrive.opend.plist
sed -e "s#__USER__#$(id -un)#g" -e "s#__HOME__#$HOME#g" -e "s#__FILES__#$FILES#g" -e "s#__OSSL__#$OSSL#g" -e "s#__BREW__#$BREW#g" \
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
