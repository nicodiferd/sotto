#!/bin/bash
# Runs Sotto on made-up data, next to the real one, to click through it.
#
#   scripts/practice.sh [--empty] [--dark | --light] [--no-model] [--meeting] [--menu-bar]
#
# Copies the Debug build in build/ and gives the copy its own bundle id, so its
# preferences, window position and permissions are not the user's. The copy is
# signed for this Mac only and without the microphone, calendar and Apple
# Events entitlements, so macOS refuses those even if the code asked.
# It opens in the background, behind the other windows. The key lives in
# memory and the data folder goes away when the copy quits.
set -euo pipefail
cd "$(dirname "$0")/.."

for arg in "$@"; do
  case "$arg" in
    --empty | --dark | --light | --no-model | --meeting | --menu-bar) ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

SOURCE="build/Build/Products/Debug/Sotto.app"
COPY="build/practice/Sotto Practice.app"
ID="app.sotto.practice"
[ -d "$SOURCE" ] || { echo "Build Sotto first: $SOURCE is missing" >&2; exit 1; }

# Only ever a process started from this very copy.
RUNNING="$(pgrep -f "^$PWD/$COPY/Contents/MacOS/Sotto" || true)"
[ -z "$RUNNING" ] || { echo "The practice copy is already running, process $RUNNING. Quit it first: kill $RUNNING" >&2; exit 1; }

rm -rf "$COPY"
mkdir -p build/practice
cp -Rc "$SOURCE" "$COPY"
plutil -replace CFBundleIdentifier -string "$ID" "$COPY/Contents/Info.plist"
plutil -replace CFBundleName -string "Sotto Practice" "$COPY/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "Sotto Practice" "$COPY/Contents/Info.plist"

# A debug build loads its code from Sotto.debug.dylib, which the hardened
# runtime only allows from the same signer or with library validation off.
ENTITLEMENTS="build/practice/practice.entitlements"
cat > "$ENTITLEMENTS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
find "$COPY/Contents" -name '*.dylib' -exec codesign --force --sign - --options runtime {} \; 2>/dev/null
codesign --force --sign - --options runtime --entitlements "$ENTITLEMENTS" "$COPY" 2>/dev/null
codesign --verify "$COPY"
[ "$(codesign -dv "$COPY" 2>&1 | sed -n 's/^Identifier=//p')" = "$ID" ] || { echo "The copy has the wrong bundle id" >&2; exit 1; }

open -g -n "$PWD/$COPY" --args --practice "$@"
for _ in $(seq 20); do
  PID="$(pgrep -f "^$PWD/$COPY/Contents/MacOS/Sotto" || true)"
  [ -z "$PID" ] || break
  sleep 0.25
done
[ -n "$PID" ] || { echo "The practice copy did not start" >&2; exit 1; }
echo "Practice copy running. Quit it with: kill $PID"
