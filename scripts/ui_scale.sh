#!/bin/zsh
# Counts numbers in the screens that are not on the spacing scale (2, 4, 8, 12,
# 16, 20), radii that are not 4, 6, 8 or 12, and type styles the screens no
# longer use. The pill keeps its own measures and is left out.
# Fails when there are more than scripts/ui_scale.baseline says. The baseline
# is what the code paths of 3.0 still hold: it may only go down.
# usage: scripts/ui_scale.sh [--list] [--update]
set -u
cd "${0:A:h}/.." || exit 2
found=$(grep -rnE --include='*.swift' \
  -e '(spacing: |\.padding\(([.a-zA-Z\[\], ]+, )?)(1|3|5|6|7|9|10|13|14|18|24)\)' \
  -e 'spacing: (1|3|5|6|7|9|10|13|14|18|24)[,)]' \
  -e 'cornerRadius: (3|5|7|14)[,)]' \
  -e '\.title3|\.caption2|\.body\.weight\(\.medium\)|controlSize\(\.large\)' \
  Sotto/UI | grep -v '^Sotto/UI/Pill/')
count=$(printf '%s' "$found" | grep -c '' )
baseline=$(cat scripts/ui_scale.baseline 2>/dev/null || echo 0)
[[ "${1:-}" == "--list" ]] && printf '%s\n' "$found"
if [[ "${1:-}" == "--update" ]]; then
  (( count <= baseline )) || [[ ! -f scripts/ui_scale.baseline ]] || { echo "ui scale: $count is more than $baseline, the baseline only goes down"; exit 1; }
  echo "$count" > scripts/ui_scale.baseline
  echo "ui scale: baseline is now $count"
  exit 0
fi
if (( count > baseline )); then
  echo "FAIL ui scale: $count numbers off the scale, the baseline is $baseline (scripts/ui_scale.sh --list)"
  exit 1
fi
echo "PASS ui scale: $count numbers off the scale, at most $baseline"
