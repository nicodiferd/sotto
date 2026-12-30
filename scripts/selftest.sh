#!/bin/zsh
# Runs every section of the self test at the same time, each in a process with
# its own folder, key and preferences. Prints every PASS and FAIL and ends with
# SELFTEST OK. Fails when a section fails, stops early, or nothing ran.
# usage: scripts/selftest.sh [path to Sotto.app]
set -u
cd "${0:A:h}/.." || exit 2
app="${1:-build/Build/Products/Debug/Sotto.app}/Contents/MacOS/Sotto"
[[ -x "$app" ]] || { echo "FAIL  no app at $app, build it first"; echo "SELFTEST FAILED"; exit 2; }
logs=$(mktemp -d -t sotto-selftest) || exit 2
trap 'rm -rf "$logs"' EXIT

sections=(${(f)"$("$app" --selftest --list-sections)"})
pids=()
for section in $sections; do
  "$app" --selftest --only "$section" > "$logs/$section" 2>&1 &
  pids+=(${!})
done

failed=()
for index in {1..${#sections}}; do
  section=$sections[$index]
  wait $pids[$index]; code=$?
  # The last line says that the section got to its end.
  if [[ $code != 0 || "$(tail -1 "$logs/$section")" != "SELFTEST OK" ]]; then
    failed+=$section
    grep -q "^FAIL" "$logs/$section" || { echo "FAIL  section $section stopped with exit code $code"; tail -5 "$logs/$section"; }
  fi
  grep -E "^(PASS|FAIL) " "$logs/$section"
done
# Numbers in the screens that are off the spacing scale: not more than there were.
scale=$(scripts/ui_scale.sh); echo "$scale" > "$logs/ui-scale"; echo "$scale"
[[ "$scale" == PASS* ]] || failed+=ui-scale
packages=$(scripts/package_versions.sh); echo "$packages" > "$logs/packages"; echo "$packages"
[[ "$packages" == PASS* ]] || failed+=packages
# A flag nobody knows must not open the app.
flags=$(scripts/try_flags.sh "${app%/Contents/MacOS/Sotto}"); echo "$flags" > "$logs/start-flags"; echo "$flags" | grep -E "^(PASS|FAIL) "
[[ "$flags" == *"FLAGS OK" ]] || failed+=start-flags
count=$(cat "$logs"/*(N) /dev/null | grep -c "^PASS")
(( count > 0 )) || failed+=nothing-ran
echo "$count checks passed in ${#sections} sections"
if (( ${#failed} )); then echo "SELFTEST FAILED ($failed)"; exit 1; fi
echo "SELFTEST OK"
