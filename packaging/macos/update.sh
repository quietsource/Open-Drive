#!/bin/sh
# Update Open Drive on the host from a source folder (unzipped repo). Run on the Mac over SSH:
#   ssh -t second@192.168.1.132 'cd ~/open-drive-main && sh packaging/macos/update.sh'
# -t is needed because sudo asks for your password.
set -e
# An SSH session has a minimal PATH: add where MacPorts, Homebrew and a source-built Nim live.
for d in /opt/local/bin /opt/local/sbin /usr/local/bin /opt/homebrew/bin "$HOME"/nim-*/bin "$HOME/.nimble/bin"; do [ -d "$d" ] && PATH="$d:$PATH"; done
export PATH
command -v nim >/dev/null || { echo "Nim not found. Run: ssh second@HOST 'bash -lc \"which nim\"' and add that folder to PATH, or re-run packaging/macos/setup.sh"; exit 1; }
cd "$(dirname "$0")/../.."
echo "== building"
make
echo "== installing"
sudo install -m 755 bin/opend /usr/local/bin/opend
[ -f bin/odctl ] && sudo install -m 755 bin/odctl /usr/local/bin/odctl
echo "== restarting"
sudo launchctl kickstart -k system/com.opendrive.opend
sleep 2
tail -n 15 "$HOME/Library/Logs/opendrive.log" 2>/dev/null || true
echo "done. If files stop appearing, re-check System Settings > Privacy & Security > Full Disk Access for /usr/local/bin/opend"
