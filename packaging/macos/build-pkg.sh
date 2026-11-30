#!/bin/bash
# Builds a signed-or-unsigned installer package on macOS. UNTESTED in this repository's CI (needs macOS).
#   packaging/macos/build-pkg.sh [SIGN_IDENTITY]   e.g.  "Developer ID Installer: Your Name (TEAMID)"
set -euo pipefail
cd "$(dirname "$0")/../.."
VERSION=${VERSION:-1.0.0}
STAGE=$(mktemp -d)
make -s all
mkdir -p "$STAGE/usr/local/bin" "$STAGE/Library/LaunchDaemons" "$STAGE/Applications"
cp bin/opend bin/odctl bin/odmount "$STAGE/usr/local/bin/"
cp packaging/macos/com.opendrive.opend.plist "$STAGE/Library/LaunchDaemons/"
if command -v swift >/dev/null; then
  (cd packaging/macos/od-agent && swift build -c release)
  APP="$STAGE/Applications/Open Drive Agent.app"
  mkdir -p "$APP/Contents/MacOS"
  cp packaging/macos/od-agent/.build/release/od-agent "$APP/Contents/MacOS/od-agent"
  cp packaging/macos/od-agent/Info.plist "$APP/Contents/Info.plist"
fi
SCRIPTS=$(mktemp -d)
cat > "$SCRIPTS/postinstall" <<'EOS'
#!/bin/bash
# Storage root, config and logs; the first-run wizard is `odctl init`.
mkdir -p /etc/opendrive /var/lib/opendrive /var/log/opendrive
chmod 700 /var/lib/opendrive
if [ ! -f /var/lib/opendrive/index.sqlite ]; then
  echo "Open Drive installed. Run:  sudo odctl init --admin-email you@example.com   then   sudo launchctl load -w /Library/LaunchDaemons/com.opendrive.opend.plist"
else
  launchctl unload /Library/LaunchDaemons/com.opendrive.opend.plist 2>/dev/null || true
  launchctl load -w /Library/LaunchDaemons/com.opendrive.opend.plist
fi
exit 0
EOS
chmod +x "$SCRIPTS/postinstall"
ARGS=(--root "$STAGE" --scripts "$SCRIPTS" --identifier com.opendrive.pkg --version "$VERSION" --install-location /)
[ $# -gt 0 ] && ARGS+=(--sign "$1")
pkgbuild "${ARGS[@]}" "OpenDrive-$VERSION.pkg"
echo "built OpenDrive-$VERSION.pkg"
