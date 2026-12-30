#!/bin/zsh
# A flag Sotto does not know ends it at once: real processes, on a throwaway home.
# Should that ever break, the app would start for real. So each one runs in a cage of
# macOS that keeps it from the owner's Sotto folder, the Keychain and the screen.
# usage: scripts/try_flags.sh [path to Sotto.app]
set -u
cd "${0:A:h}/.." || exit 2
app="${1:-build/Build/Products/Debug/Sotto.app}/Contents/MacOS/Sotto"
app="${app:A}"
home=$(mktemp -d -t sotto-flags) || exit 2
home="${home:A}"
trap 'rm -rf "$home"' EXIT
failed=0
cage="(version 1)(allow default)
(deny file-read* file-write* (subpath \"$HOME/Library/Application Support/Sotto\") (subpath \"$HOME/Library/Keychains\"))
(deny file-write* (subpath \"$HOME/Library/Preferences\"))
(deny mach-lookup (global-name \"com.apple.windowserver.active\") (global-name \"com.apple.windowserver\") (global-name \"com.apple.SecurityServer\")
  (global-name \"com.apple.securityd.xpc\") (global-name \"com.apple.UNCUserNotification\") (global-name \"com.apple.coreservices.launchservicesd\"))"
expect() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; failed=1; fi; }

# The cage first: without it nothing is started.
if ! sandbox-exec -p "$cage" /usr/bin/true || sandbox-exec -p "$cage" /bin/ls "$HOME/Library/Keychains" >/dev/null 2>&1; then
  echo "FAIL  flags: the cage does not hold, nothing was started"; exit 1
fi

# try <arguments...>: sets code, out. Ends what does not end by itself after 30 s.
try() {
  CFFIXED_USER_HOME="$home" HOME="$home" sandbox-exec -p "$cage" /usr/bin/perl -e 'alarm 30; exec @ARGV' "$app" "$@" >"$home/out" 2>&1
  code=$?
}
untouched() { [[ ! -e "$home/Library/Application Support/Sotto" ]]; }

for flags in "--hlep" "--only ordinary" "--with-model" "-NSQuitAlwaysKeepsWindows NO --nonsense"; do
  try ${=flags}
  expect "flags: $flags ends with the list of commands and opens nothing" '[[ $code == 2 ]] && grep -q -- "--selftest" "$home/out" && grep -q "does not know" "$home/out" && untouched'
done
for flags in "--help" "--learn --help"; do
  try ${=flags}
  expect "flags: $flags prints the commands and opens nothing" '[[ $code == 0 ]] && grep -q -- "--selftest" "$home/out" && untouched'
done
[[ $failed == 0 ]] && echo "FLAGS OK" || { echo "FLAGS FAILED"; exit 1; }
