#!/bin/bash
# Builds Sotto for other Macs: a Release build signed with a Developer ID
# certificate, packed into a DMG, notarized by Apple and stapled, so it opens
# on a Mac that has no Xcode and no developer account.
#
#   scripts/release.sh               signed and notarized DMG in dist/
#   scripts/release.sh --unsigned    same build, signed only for this Mac and not
#                                    notarized (to test the script; other Macs
#                                    will refuse to open it without Open Anyway)
#   scripts/release.sh --publish     also attach the DMG to a GitHub release vX.Y.Z
#
# One-time setup on the Mac that makes releases:
#   1. A "Developer ID Application" certificate in the login Keychain
#      (Xcode, Settings, Accounts, Manage Certificates, +).
#   2. Notarization credentials saved in the Keychain under a profile name:
#        xcrun notarytool store-credentials sotto-notary \
#          --apple-id <your Apple Account email> --team-id <team id>
#      It asks for an app-specific password (account.apple.com, Sign-In and
#      Security). The password is stored in the Keychain, never in this repo.
#
# SOTTO_NOTARY_PROFILE overrides the profile name. The Debug build in build/
# that the app is run from is not touched.
set -euo pipefail
cd "$(dirname "$0")/.."

UNSIGNED=0
PUBLISH=0
for arg in "$@"; do
  case "$arg" in
    --unsigned) UNSIGNED=1 ;;
    --publish) PUBLISH=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

PROFILE="${SOTTO_NOTARY_PROFILE:-sotto-notary}"
VERSION="$(sed -n 's/.*MARKETING_VERSION: *"\(.*\)".*/\1/p' project.yml | head -1)"
[ -n "$VERSION" ] || { echo "Could not read MARKETING_VERSION from project.yml" >&2; exit 1; }

if [ "$UNSIGNED" = 1 ]; then
  IDENTITY="-"
  TEAM_SETTING="CODE_SIGNING_ALLOWED=YES"
  NAME="Sotto-$VERSION-unsigned"
else
  IDENTITY="Developer ID Application"
  NAME="Sotto-$VERSION"
  # Overrides on the command line reach the package targets too, and those
  # have no team of their own.
  TEAM="$(sed -n 's/.*DEVELOPMENT_TEAM: *\([A-Z0-9]*\).*/\1/p' project.yml | head -1)"
  TEAM_SETTING="DEVELOPMENT_TEAM=$TEAM"
  if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
    echo "No Developer ID Application certificate in the Keychain. See the setup notes at the top of this script." >&2
    exit 1
  fi
  if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "No notarization credentials under the profile '$PROFILE'. See the setup notes at the top of this script." >&2
    exit 1
  fi
fi
if [ "$PUBLISH" = 1 ] && [ "$UNSIGNED" = 1 ]; then
  echo "An unsigned build is not published." >&2
  exit 2
fi

DERIVED="build/release"
APP="$DERIVED/Build/Products/Release/Sotto.app"
DIST="dist"
DMG="$DIST/$NAME.dmg"

echo "== Building Sotto $VERSION (Release)"
xcodegen generate >/dev/null
# get-task-allow (injected for debugging) must be absent for notarization, and
# a secure timestamp is required.
SIGN_FLAGS="--timestamp"
[ "$UNSIGNED" = 1 ] && SIGN_FLAGS=""
xcodebuild -project Sotto.xcodeproj -scheme Sotto -configuration Release \
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath build/SourcePackages \
  -destination 'platform=macOS,arch=arm64' -skipMacroValidation -skipPackagePluginValidation -quiet \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS="$SIGN_FLAGS" "$TEAM_SETTING" \
  build

echo "== Checking the signature"
codesign --verify --deep --strict "$APP"
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q "get-task-allow"; then
  echo "The build still carries the debugging entitlement and would fail notarization." >&2
  exit 1
fi

echo "== Checking the app runs"
"$APP/Contents/MacOS/Sotto" --selftest | tail -1 | grep -q "SELFTEST OK" || {
  echo "The Release build failed its self test." >&2
  exit 1
}

echo "== Packing $DMG"
mkdir -p "$DIST"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/Sotto.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Sotto $VERSION" -srcfolder "$STAGE" -format UDZO -quiet "$DMG"

if [ "$UNSIGNED" = 0 ]; then
  codesign --sign "$IDENTITY" --timestamp "$DMG"
  echo "== Notarizing (a few minutes)"
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG"
  echo "== Checking macOS accepts it"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
fi

echo "Done: $DMG ($(du -h "$DMG" | cut -f1))"

if [ "$PUBLISH" = 1 ]; then
  NOTES="docs/releases/$VERSION.md"
  [ -f "$NOTES" ] || { echo "No release notes at $NOTES" >&2; exit 1; }
  # On the release page, links to files need the whole address.
  sed "s#(\.\./\.\./#(https://github.com/nicodiferd/sotto/blob/v$VERSION/#g; s#(\.\./#(https://github.com/nicodiferd/sotto/blob/v$VERSION/docs/#g" "$NOTES" \
    | gh release create "v$VERSION" "$DMG" --title "Sotto $VERSION" --target "$(git rev-parse HEAD)" --notes-file -
fi
