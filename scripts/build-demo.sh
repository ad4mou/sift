#!/bin/zsh
# Builds "Sift Demo.app": Sift with an invented mailbox (demo/emails.json),
# for screen recordings. Separate app, separate data, never reads your mail.
#
# Usage: scripts/build-demo.sh [install]
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Sift Demo.app"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Sift"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sift"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns demo/emails.json "$APP/Contents/Resources/"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.sift.demo" \
  -c "Set :CFBundleURLTypes:0:CFBundleURLName app.sift.demo" \
  -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 siftdemo" \
  -c "Add :SiftDemo bool true" "$PLIST"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 'Apple Development' | sed -E 's/.*"(.*)"/\1/' || true)}"
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"
echo "Built $APP"

if [[ "${1:-}" == install ]]; then
  DEST="/Applications/Sift Demo.app"
  if pgrep -f "$DEST/Contents/MacOS/Sift" >/dev/null; then osascript -e 'quit app id "app.sift.demo"' || true; sleep 1; fi
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
  "$LSREGISTER" -f "$DEST"
  echo "Installed $DEST"
fi
