#!/bin/zsh
# Builds Sift.app into ./build and signs it.
#
# Usage: scripts/build-app.sh [debug|release] [install]   (default: release)
#
# "install" also copies the app to /Applications (Raycast, Spotlight).
#
# Signing uses your "Apple Development" certificate if you have one, so macOS
# remembers the Full Disk Access and "control Mail" permissions across
# rebuilds. Override with SIGN_IDENTITY="…" or SIGN_IDENTITY="-" for ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

# Your own settings (not in git): e.g. BUNDLE_ID=com.yourname.sift
[[ -f scripts/local.env ]] && source scripts/local.env
BUNDLE_ID="${BUNDLE_ID:-app.sift.mail}"

CONFIG=release
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    debug|release) CONFIG="$arg" ;;
    install) INSTALL=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done
APP="build/Sift.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Sift"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sift"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 'Apple Development' | sed -E 's/.*"(.*)"/\1/' || true)}"
IDENTITY="${IDENTITY:--}"
codesign --force --options runtime --entitlements Resources/Sift.entitlements --sign "$IDENTITY" "$APP"
echo "Built $APP (signed with: $IDENTITY)"

if (( INSTALL )); then
  DEST=/Applications/Sift.app
  [[ -w /Applications ]] || DEST="$HOME/Applications/Sift.app"
  mkdir -p "$(dirname "$DEST")"
  if pgrep -xq Sift; then osascript -e "quit app id \"$BUNDLE_ID\"" 2>/dev/null || pkill -x Sift || true; sleep 1; fi
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  "$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
  "$LSREGISTER" -f "$DEST"
  echo "Installed $DEST"
fi
