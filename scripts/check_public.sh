#!/bin/bash
# Looks for what must not be in a public repo: home folder paths, mail
# addresses, keys, references to files that are not here, notes inside
# pictures, and private words. Runs before every release (scripts/release.sh).
#
#   scripts/check_public.sh                    every file git knows, and the words in the pictures
#   scripts/check_public.sh --history [base]   also every line added and every message since base
#                                              (default: origin/main), before pushing
#   scripts/check_public.sh --need-words       fails when there is no list of private words
#   scripts/check_public.sh --try              checks the check itself on made-up lines
#
# It prints the kind and the place, never what it found. Private words (people,
# companies, projects) are not in here: they stand in a file outside the repo,
# ~/.config/sotto/private-words.txt or $SOTTO_PRIVATE_WORDS, one per line, whole
# words in any letter case, extended regular expressions allowed, # for remarks.
set -uo pipefail
cd "$(dirname "$0")/.."

WORDS="${SOTTO_PRIVATE_WORDS:-$HOME/.config/sotto/private-words.txt}"
HISTORY=""; NEED=0; TRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --history) HISTORY="origin/main"; case "${2:-}" in ""|--*) ;; *) HISTORY="$2"; shift ;; esac ;;
    --need-words) NEED=1 ;;
    --try) TRY=1 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

SELF="scripts/check_public.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
: > "$TMP/found"

HOMES='/(Users|home)/[A-Za-z][A-Za-z0-9._-]*|/var/folders/|/private/tmp/|~/(Developer|orca|Documents|Desktop)/'
# Placeholders that are nobody's folder.
HOMES_FINE='^/(Users|home)/(you|me|name|user|someone|somebody|example|runner|dana|ana|ben|shared)$'
MAIL='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
MAIL_FINE='@([A-Za-z0-9-]+\.)*(example(\.[A-Za-z]+)?|[A-Za-z0-9-]+\.example|users\.noreply\.github\.com)$|^noreply@anthropic\.com$|^git@github\.com$|^[a-z]@[a-z]\.com$|@[0-9]+x\.(png|jpg)$'
KEYS='sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|hf_[A-Za-z0-9]{30,}|-----BEGIN [A-Z ]*PRIVATE KEY|eyJ[A-Za-z0-9_-]{20,}\.eyJ|AuthKey_[A-Z0-9]{8,}'
# An app-specific password from Apple: four times four letters, and not a piece of a longer name.
KEYS="$KEYS|(^|[^a-z-])[a-z]{4}(-[a-z]{4}){3}([^a-z-]|\$)"
ELSEWHERE='(^|[^A-Za-z0-9_/])reports/[a-z0-9-]+\.md|sotto-(land|build|bench)\.sh|chat-scratch'

if [ -f "$WORDS" ]; then
  sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$WORDS" | grep -v '^$' > "$TMP/words" || true
  [ -s "$TMP/words" ] || { echo "The list of private words is empty: $WORDS" >&2; exit 1; }
elif [ "$NEED" = 1 ]; then
  echo "There is no list of private words at $WORDS (see the top of this script)." >&2; exit 1
else
  echo "note: no list of private words at $WORDS, so names are not checked"
fi

# Each address or path by itself: one that is fine must not hide another on the same line.
each() {
  what="$1" bad="$2" fine="$3" awk -F'\t' 'BEGIN { what = ENVIRON["what"]; bad = ENVIRON["bad"]; fine = ENVIRON["fine"] } {
      rest = substr($0, length($1) + 2)
      while (match(rest, bad)) {
        one = substr(rest, RSTART, RLENGTH)
        if (what == "a mail address") one = tolower(one)
        if (one !~ fine) { print what ": " $1; break }
        rest = substr(rest, RSTART + RLENGTH)
      } }' >> "$TMP/found"
}

# What git takes for something else than text, and nobody read: a recording, a PDF, another
# kind of picture. "git ls-files --eol" and the pictures that were read.
unread() {
  awk -F'\t' 'NR == FNR { seen[$1]; next } $1 ~ /^i\/-text/ && !($2 in seen) && $2 !~ /AppIcon\.appiconset\// { print "a file that was not read: " $2 }' \
    "$2" "$1" >> "$TMP/found"
}

# Reads "place<TAB>text" lines, writes "kind: place" for each that has something.
look() {
  local in="$1"
  grep -E "$HOMES" "$in" | each "a home folder" "$HOMES" "$HOMES_FINE"
  cut -f2- "$in" | grep -nE "$KEYS" | cut -d: -f1 > "$TMP/hits" || true
  awk -F'\t' 'NR == FNR { hit[$1]; next } FNR in hit { print "a key: " $1 }' "$TMP/hits" "$in" >> "$TMP/found"
  grep -E "$(printf '\t').*($ELSEWHERE)" "$in" | cut -f1 | sed 's/^/a file that is not in the repo: /' >> "$TMP/found"
  grep -E "$MAIL" "$in" | each "a mail address" "$MAIL" "$MAIL_FINE"
  if [ -s "$TMP/words" ]; then
    cut -f2- "$in" | grep -nwiE -f "$TMP/words" | cut -d: -f1 > "$TMP/hits" || true
    awk -F'\t' 'NR == FNR { hit[$1]; next } FNR in hit { print "a private word: " $1 }' "$TMP/hits" "$in" >> "$TMP/found"
  fi
}

if [ "$TRY" = 1 ]; then
  # Put together from pieces, so that this file does not find itself.
  printf 'widget\nborovn[a-z]*\n' > "$TMP/words"
  {
    printf '1\tsee /%s/kay/notes\n' Users; printf '2\twrite to kay@%s.com or to a@b.example\n' harbor
    printf '3\ttoken %s%s\n' ghp_ aaaaaaaaaaaaaaaaaaaaaaaa; printf '4\tthe Borovnica build\n'
    printf '5\tnumbers in %s/hearing.md\n' reports
    # One that is fine must not hide another on the same line.
    printf '6\tcp /%s/you/a /%s/kay/b\n' Users Users
    printf '7\tthe password is %s-ijkl-mnop.\n' abcd-efgh; printf '8\t%s-ijkl-mnop\n' abcd-efgh; printf 'fine\tlong-name-with-many-more-words, abcd-efgh-ijkl\n'
    printf 'fine\t/Users/you/plan, kay@mail.example, icon_16x16@2x.png, widgets, docs/captions.md\n'
  } > "$TMP/try"
  look "$TMP/try"
  # As git lists them: a text, a recording, the app icon and a picture that was read.
  printf 'i/lf    w/lf    attr/ \tnotes.md\ni/-text w/-text attr/ \ttalk.wav\ni/-text w/-text attr/ \tX/AppIcon.appiconset/a.png\ni/-text w/-text attr/ \tdocs/home.png\n' > "$TMP/listed"
  echo docs/home.png > "$TMP/seen"
  unread "$TMP/listed" "$TMP/seen"
  got="$(sort "$TMP/found" | tr '\n' ';')"
  want='a file that is not in the repo: 5;a file that was not read: talk.wav;a home folder: 1;a home folder: 6;a key: 3;a key: 7;a key: 8;a mail address: 2;a private word: 4;'
  [ "$got" = "$want" ] && { echo "CHECK OK"; exit 0; }
  echo "The check does not work: $got" >&2; exit 1
fi

# 1. The files, by line.
git grep -nI '' -- . ":!$SELF" | sed -E 's/^([^:]+:[0-9]+):/\1	/' > "$TMP/files"
git ls-files | awk '{ print "the name of " $0 "\t" $0 }' >> "$TMP/files"
look "$TMP/files"

# Pages that are named and do not exist.
git grep -noE 'docs/[A-Za-z0-9_/.-]+\.md' -- . ":!$SELF" ':!*Tests.swift' ':!*Sample.swift' | while IFS=: read -r file line page; do
  [ -e "$page" ] || echo "a page that does not exist: $file:$line" >> "$TMP/found"
done

# 2. The pictures: what is written in them, and the notes files carry along.
pictures=()
while IFS= read -r file; do [ -f "$file" ] && pictures+=("$file"); done < <(git ls-files | grep -iE '\.(png|jpe?g|gif|heic|tiff?)$' | grep -v 'AppIcon.appiconset')
if [ ${#pictures[@]} -gt 0 ]; then
  if swift scripts/read_pictures.swift "${pictures[@]}" > "$TMP/read" 2> "$TMP/read.err"; then
    sed -E 's/^([^:]+): /written in \1	/' "$TMP/read" > "$TMP/pictures"
    look "$TMP/pictures"
  else
    tail -3 "$TMP/read.err" >&2; echo "pictures that could not be read" >> "$TMP/found"
  fi
fi
printf '%s\n' ${pictures[@]+"${pictures[@]}"} > "$TMP/seen"
git ls-files --eol > "$TMP/listed"
unread "$TMP/listed" "$TMP/seen"
while IFS= read -r file; do
  if [ -f "$file" ] && mdls -raw -name kMDItemWhereFroms -name kMDItemLatitude -name kMDItemAuthors "$file" 2>/dev/null | tr '\0' '\n' | grep -qv '(null)'; then
    echo "where a picture comes from, or who made it: $file" >> "$TMP/found"
  fi
  LC_ALL=C grep -aqE 'tEXt|iTXt|zTXt|GPSLatitude|<dc:creator' "$file" 2>/dev/null && echo "notes inside a picture: $file" >> "$TMP/found"
done < <(git ls-files | grep -iE '\.(png|jpe?g|gif|heic|tiff?|svg|pdf)$')

# 3. What is only in the commits.
if [ -n "$HISTORY" ]; then
  git rev-parse -q --verify "$HISTORY^{commit}" >/dev/null || { echo "Unknown base: $HISTORY" >&2; exit 2; }
  git log -p --no-color --no-ext-diff --format='commit %h' "$HISTORY..HEAD" -- . ":!$SELF" | awk '
    /^commit [0-9a-f]+$/ { at = $2; next }
    /^\+\+\+ / { file = substr($0, 7); next }
    /^\+/ { print "commit " at ", " file "\t" substr($0, 2) }' > "$TMP/added"
  look "$TMP/added"
  git log --format='commit %h%n%B' "$HISTORY..HEAD" | awk '
    /^commit [0-9a-f]+$/ { at = $2; next } { print "the message of " at "\t" $0 }' > "$TMP/messages"
  look "$TMP/messages"
  git log --format='%h%x09%ae%n%h%x09%ce' "$HISTORY..HEAD" | awk '{ print "who made " $0 }' > "$TMP/people"
  look "$TMP/people"
fi

if [ -s "$TMP/found" ]; then
  sort "$TMP/found" | uniq -c | sed -E 's/^ *1 //; s/^ *([0-9]+) (.*)/\2 (\1 times)/'
  echo "NOT READY FOR THE PUBLIC: $(sort -u "$TMP/found" | wc -l | tr -d ' ') places"
  exit 1
fi
echo "PUBLIC OK"
