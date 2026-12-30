#!/bin/zsh
# The whole way of a dictation, 0.3 against 0.4: the final half once, on finished
# code, then the time from release to text. Needs a Release build.
#
#   scripts/whole_pass.sh <tag> quality|times|report
#
# BENCH may hold a command that waits for its turn on this Mac.
# Both parts go on where they stopped. Every timing run takes less than two minutes.
set -u
cd "${0:A:h}/.." || exit 2
tag="${1:?a new name for this pass}"; part="${2:-quality}"
turn() { if [[ -n "${BENCH:-}" ]]; then "$BENCH" "$@"; else shift; "$@"; fi }

# A copy, so that a build in between does not change what is measured.
if [[ ! -d "build/Whole-$tag.app" ]]; then
  [[ -d build/Build/Products/Release/Sotto.app ]] || { echo "make a Release build first"; exit 2; }
  cp -cR build/Build/Products/Release/Sotto.app "build/Whole-$tag.app"
fi
app="build/Whole-$tag.app/Contents/MacOS/Sotto"
log="build/whole-$tag-$part.log"

case "$part" in
  quality)
    for round in {1..12}; do
      turn text "$app" --selftest --bench whole --tag "$tag" --split final --minutes 9 --read --show 40 > "$log" 2>&1 || break
      grep -q "Time is up" "$log" || break
    done
    grep -v "^\\[\|^- \|^  *\(meant\|before\|after\|heard\|text\|wanted\|now\|3.0\) " "$log" ;;
  times)
    # Both versions in turn, so that a busy minute does not hit only one of them.
    for round in 1 2 3; do
      for words in 5 15 40 150; do
        [[ $round == 3 && $words != 150 ]] && continue
        for version in 3.0 4.0; do
          turn timing "$app" --selftest --bench whole --tag "$tag" --time $words --variants $version > "$log" 2>&1 || { tail -3 "$log"; exit 1; }
        done
      done
    done
    tail -5 "$log" ;;
  report) "$app" --selftest --bench whole --tag "$tag" --time report 2>/dev/null | tail -5 ;;
esac
