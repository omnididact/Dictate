#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-bench/corpus}"
sox=$(command -v sox || echo /opt/homebrew/bin/sox)
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

tail -n +2 bench/corpus.tsv | while IFS=$'\t' read -r id voice rate text; do
    [ -n "$id" ] || continue
    say -v "$voice" -r "$rate" -o "$tmp/$id.aiff" "$text" </dev/null
    "$sox" "$tmp/$id.aiff" -r 16000 -c 1 -b 16 "$out/$id.wav" pad 0.5 0.8 </dev/null
    printf '%s\n' "$text" | sed -E 's/\[\[[^]]*\]\]//g; s/ +/ /g; s/^ //; s/ $//' >"$out/$id.txt"
done
echo "Rendered $(tail -n +2 bench/corpus.tsv | grep -c .) clips into $out"
