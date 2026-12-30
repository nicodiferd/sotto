#!/bin/zsh
# Two real processes on one throwaway folder: never both at once. The app of the
# owner is on another folder and is not looked at, asked or touched.
# usage: scripts/try_two.sh [path to Sotto.app]
set -u
cd "${0:A:h}/.." || exit 2
app="${1:-build/Build/Products/Debug/Sotto.app}/Contents/MacOS/Sotto"
folder=$(mktemp -d -t sotto-two) || exit 2
folder="${folder:A}"
failed=0

# start <name> <arguments...>: one more process on the folder
start() { "$app" --selftest --guard-try "$folder" "${@:2}" >/dev/null 2>&1 & local last=${!}; pids[$1]=$last; }
typeset -A pids
said() { grep -q "$1" "$folder/log" 2>/dev/null; }
until_said() { for _ in {1..300}; do said "$1" && return 0; sleep 0.1; done; return 1; }
expect() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; failed=1; fi; }
# The second one may only open after the first one has closed.
in_order() { awk -v a="$1" -v b="$2" '$2==a && /closed/ {c=$1} $2==b && /open,/ {o=$1} END {exit !(c && o && o>=c)}' "$folder/log"; }
round() { rm -f "$folder/log"; }

start old --old --busy 2 --seconds 40; until_said "$pids[old] open,"
start new --answer go --seconds 3; wait $pids[new]; code=$?
expect "asks about an old one, waits until it has written, and goes on" 'said "$pids[new] asks about $pids[old]" && in_order $pids[old] $pids[new] && [[ $code == 0 ]]'
cat "$folder/log"; round

start old --old --seconds 6; until_said "$pids[old] open,"
start new --answer quit; wait $pids[new]; code=$?
expect "stops itself without opening anything" '[[ $code == 3 ]] && ! said "$pids[new] open," && ! said "$pids[old] closed"'
wait $pids[old]; cat "$folder/log"; round

start one --busy 1 --seconds 40; until_said "$pids[one] open,"
start two --answer go --seconds 3; wait $pids[two]
expect "two new ones: the lock decides, and the second one asks" 'said "$pids[two] asks about $pids[one]" && in_order $pids[one] $pids[two] && ! said "$pids[one] lets go"'
cat "$folder/log"; round

start one --seconds 40; until_said "$pids[one] open,"
kill -9 $pids[one]; wait $pids[one] 2>/dev/null
start two --seconds 1; wait $pids[two]
expect "after a crash the lock is free" 'said "$pids[two] open," && ! said "$pids[two] asks"'
cat "$folder/log"; round

start new --aside other --seconds 12; until_said "$pids[new] open,"
start old --old --busy 1 --seconds 40; wait $pids[old]; until_said "$pids[new] takes back"
expect "an old one opens while a new one runs: it lets go, asks, and goes on afterwards" 'said "$pids[new] lets go" && said "$pids[new] asks while running" && said "$pids[old] closed" && said "$pids[new] takes back"'
wait $pids[new]; cat "$folder/log"; round

start new --meeting-on --seconds 12; until_said "$pids[new] open,"
start old --old --busy 1 --seconds 40; wait $pids[old]; until_said "$pids[new] takes back"
expect "during a meeting the old one goes, and nothing is asked" 'said "$pids[old] closed" && said "$pids[new] takes back" && ! said "$pids[new] asks while running"'
wait $pids[new]; cat "$folder/log"; round

start new --aside quit --seconds 40; until_said "$pids[new] open,"
start old --old --seconds 5; wait $pids[new]
expect "or it quits itself" 'said "$pids[new] lets go" && said "$pids[new] closed" && ! said "$pids[old] closed"'
wait $pids[old]; cat "$folder/log"

rm -rf "$folder"
[[ $failed == 0 ]] && echo "TWO OK" || { echo "TWO FAILED"; exit 1; }
