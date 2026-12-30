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
#   scripts/release.sh --check       only the checks that come before the long part
#
# Before the long part it looks for everything that would stop it at the end:
# the release notes, a clean tree, the exact package versions, nothing private
# (scripts/check_public.sh), the certificate and the credentials. With
# --unsigned what is missing is only said, so that the script can be tried.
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
CHECK=0
for arg in "$@"; do
  case "$arg" in
    --unsigned) UNSIGNED=1 ;;
    --publish) PUBLISH=1 ;;
    --check) CHECK=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

PROFILE="${SOTTO_NOTARY_PROFILE:-sotto-notary}"
VERSION="$(sed -n 's/.*MARKETING_VERSION: *"\(.*\)".*/\1/p' project.yml | head -1)"
[ -n "$VERSION" ] || { echo "Could not read MARKETING_VERSION from project.yml" >&2; exit 1; }

if [ "$PUBLISH" = 1 ] && [ "$UNSIGNED" = 1 ]; then
  echo "An unsigned build is not published." >&2
  exit 2
fi

NOTES="docs/releases/$VERSION.md"
COMMIT="$(git rev-parse HEAD)"
MISSING=0
# Says what is wrong. Everything at once, so that nobody mends one thing per run.
wrong() { echo "  $1" >&2; MISSING=1; }

echo "== Before the long part (Sotto $VERSION, $(git rev-parse --short HEAD))"
[ -s "$NOTES" ] || wrong "There are no release notes at $NOTES."
[ -z "$(git status --porcelain)" ] || wrong "There are changes that are not committed: a release is built from a commit."
RESOLVED="$(git ls-files '*Package.resolved' | head -1)"
[ -n "$RESOLVED" ] || wrong "The exact package versions (Package.resolved) are not in the repo."
WORDS_FLAG="--need-words"
[ "$UNSIGNED" = 1 ] && WORDS_FLAG=""
scripts/check_public.sh --try >/dev/null || wrong "scripts/check_public.sh does not find what it should."
# shellcheck disable=SC2086
scripts/check_public.sh $WORDS_FLAG || wrong "Something private is in the files, or was not checked (scripts/check_public.sh)."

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
  security find-identity -v -p codesigning | grep -q "Developer ID Application" \
    || wrong "There is no Developer ID Application certificate in the Keychain. See the setup notes at the top of this script."
  if ! ANSWER="$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1)"; then
    wrong "Apple does not accept the notarization credentials under the profile '$PROFILE'. Its answer:"
    printf '%s\n' "$ANSWER" | tail -4 | sed 's/^/    /' >&2
  fi
fi
if [ "$PUBLISH" = 1 ]; then
  if gh auth status >/dev/null 2>&1; then
    if gh release view "v$VERSION" >/dev/null 2>&1; then wrong "There is a release v$VERSION already."; fi
    gh api "repos/{owner}/{repo}/commits/$COMMIT" >/dev/null 2>&1 || wrong "This commit is not on GitHub yet. Push it first."
  else
    wrong "The GitHub CLI is not signed in (gh auth login)."
  fi
fi
if [ "$MISSING" = 1 ] && [ "$UNSIGNED" = 0 ]; then
  echo "Not ready for a release. Nothing was built." >&2
  exit 1
fi
[ "$MISSING" = 0 ] && echo "Everything is there."
[ "$CHECK" = 0 ] || exit "$MISSING"

DERIVED="build/release"
APP="$DERIVED/Build/Products/Release/Sotto.app"
DIST="dist"
DMG="$DIST/$NAME.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# Sends a file to Apple and waits. When Apple refuses, its own words are shown:
# notarytool ends with success all the same, and stapling would fail later with
# a message about something else.
notarize() {
  local file="$1" answer id status
  if ! answer="$(xcrun notarytool submit "$file" --keychain-profile "$PROFILE" --wait --output-format json 2>"$STAGE/notary.err")"; then
    echo "Apple did not take $(basename "$file"). Its answer:" >&2
    cat "$STAGE/notary.err" >&2; printf '%s\n' "$answer" >&2
    exit 1
  fi
  id="$(printf '%s' "$answer" | plutil -extract id raw -o - - 2>/dev/null || true)"
  status="$(printf '%s' "$answer" | plutil -extract status raw -o - - 2>/dev/null || true)"
  if [ "$status" != "Accepted" ]; then
    echo "Apple refused $(basename "$file"): ${status:-no answer}. Its reasons:" >&2
    if [ -n "$id" ]; then xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true; else printf '%s\n' "$answer" >&2; fi
    exit 1
  fi
  echo "Accepted by Apple: $(basename "$file")"
}

echo "== Building Sotto $VERSION (Release)"
mkdir -p build
xcodegen generate >/dev/null
PINNED=""
if [ -n "$RESOLVED" ]; then
  # What was tested, and nothing newer.
  PLACE="Sotto.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
  if [ "$RESOLVED" != "$PLACE" ]; then mkdir -p "$(dirname "$PLACE")" && cp "$RESOLVED" "$PLACE"; fi
  PINNED="-onlyUsePackageVersionsFromResolvedFile"
fi
# get-task-allow (injected for debugging) must be absent for notarization, and
# a secure timestamp is required.
SIGN_FLAGS="--timestamp"
[ "$UNSIGNED" = 1 ] && SIGN_FLAGS=""
# Compilers write the path of each source file into the app. Without the prefix
# map, and without -S for the linker's own list of object files, the download
# tells the name of the home folder it was built in.
# shellcheck disable=SC2086
xcodebuild -project Sotto.xcodeproj -scheme Sotto -configuration Release \
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath build/SourcePackages $PINNED \
  -destination 'platform=macOS,arch=arm64' -skipMacroValidation -skipPackagePluginValidation -quiet \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS="$SIGN_FLAGS" "$TEAM_SETTING" \
  OTHER_CFLAGS="\$(inherited) -ffile-prefix-map=$PWD=." OTHER_SWIFT_FLAGS="\$(inherited) -file-prefix-map $PWD=." \
  OTHER_LDFLAGS="\$(inherited) -Xlinker -S" \
  build > build/release.log 2>&1 || {
    # The packages warn by the thousand: only what stopped it.
    grep -E "error:" build/release.log | sort -u | head -20 >&2
    echo "The build failed. All of it is in build/release.log." >&2
    exit 1
  }

echo "== Checking the signature and the version"
codesign --verify --deep --strict "$APP"
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q "get-task-allow"; then
  echo "The build still carries the debugging entitlement and would fail notarization." >&2
  exit 1
fi
if LC_ALL=C grep -rqF "$HOME" "$APP"; then
  echo "The home folder of this Mac stands in the app:" >&2
  LC_ALL=C grep -rlF "$HOME" "$APP" | sed "s#^$APP/#  #" >&2
  exit 1
fi
BUILT="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
[ "$BUILT" = "$VERSION" ] || { echo "The build says it is $BUILT, not $VERSION." >&2; exit 1; }

echo "== Checking the app runs"
if ! scripts/selftest.sh "$APP" > "$STAGE/selftest.log" 2>&1; then
  grep -E "^FAIL|SELFTEST" "$STAGE/selftest.log" >&2 || tail -5 "$STAGE/selftest.log" >&2
  echo "The Release build failed its self test." >&2
  exit 1
fi
tail -2 "$STAGE/selftest.log" | head -1

if [ "$UNSIGNED" = 0 ]; then
  # The app gets a ticket of its own: dragged out of the disk image it opens on
  # a Mac that is offline, or whose network does not reach Apple.
  echo "== Notarizing the app (a few minutes)"
  ditto -c -k --keepParent "$APP" "$STAGE/Sotto.zip"
  notarize "$STAGE/Sotto.zip"
  xcrun stapler staple -q "$APP"
  xcrun stapler validate -q "$APP"
fi

echo "== Packing $DMG"
mkdir -p "$DIST" "$STAGE/image"
ditto "$APP" "$STAGE/image/Sotto.app"
ln -s /Applications "$STAGE/image/Applications"
rm -f "$DMG"
hdiutil create -volname "Sotto $VERSION" -srcfolder "$STAGE/image" -format UDZO -quiet "$DMG"

if [ "$UNSIGNED" = 0 ]; then
  codesign --sign "$IDENTITY" --timestamp "$DMG"
  echo "== Notarizing the disk image (a few minutes)"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
fi

echo "== Looking at it as another Mac would"
mkdir "$STAGE/mounted"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -quiet -mountpoint "$STAGE/mounted"
LOOK=0
codesign --verify --deep --strict "$STAGE/mounted/Sotto.app" || LOOK=1
if [ "$UNSIGNED" = 0 ]; then
  xcrun stapler validate -q "$STAGE/mounted/Sotto.app" || LOOK=1
  spctl --assess --type execute --verbose "$STAGE/mounted/Sotto.app" || LOOK=1
  spctl --assess --type open --context context:primary-signature --verbose "$DMG" || LOOK=1
fi
hdiutil detach "$STAGE/mounted" -quiet || hdiutil detach "$STAGE/mounted" -force -quiet
[ "$LOOK" = 0 ] || { echo "The finished disk image is not accepted. It is not published." >&2; exit 1; }

echo "Done: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"

if [ "$PUBLISH" = 1 ]; then
  # On the release page, links to files need the whole address.
  sed "s#(\.\./\.\./#(https://github.com/nicodiferd/sotto/blob/v$VERSION/#g; s#(\.\./#(https://github.com/nicodiferd/sotto/blob/v$VERSION/docs/#g" "$NOTES" \
    | gh release create "v$VERSION" "$DMG" --title "Sotto $VERSION" --target "$COMMIT" --notes-file -
fi
