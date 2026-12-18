#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
FPS=15
WIDTH=800
HOLD=1.2

command -v ffmpeg >/dev/null || { echo "ffmpeg not found. Install it with: brew install ffmpeg" >&2; exit 1; }
command -v node >/dev/null || { echo "node not found." >&2; exit 1; }

frames=$(mktemp -d)
trap 'rm -rf "$frames"' EXIT

node scripts/showcase/record.mjs "$frames" "$FPS" "$@"

mkdir -p docs/media
for dir in "$frames"/*/; do
  name=$(basename "$dir")
  filters="scale=$WIDTH:-1:flags=lanczos,tpad=stop_mode=clone:stop_duration=$HOLD"
  ffmpeg -v error -y -framerate "$FPS" -i "$dir/f%04d.png" \
    -vf "$filters,palettegen=stats_mode=diff" "$frames/$name-palette.png"
  ffmpeg -v error -y -framerate "$FPS" -i "$dir/f%04d.png" -i "$frames/$name-palette.png" \
    -lavfi "$filters [v]; [v][1:v] paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
    -loop 0 "docs/media/$name.gif"
  echo "docs/media/$name.gif $(du -h "docs/media/$name.gif" | cut -f1)"
done
