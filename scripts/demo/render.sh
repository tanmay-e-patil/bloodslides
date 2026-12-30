#!/bin/bash
# Run from the repo root on macOS 26+. Use --from-preview to export an existing cut.
set -euo pipefail
case "$*" in
  "") bash scripts/demo/record.sh ;;
  --from-preview) ;;
  *) echo "Usage: bash scripts/demo/render.sh [--from-preview]" >&2; exit 2 ;;
esac

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cut=scripts/demo/preview.mp4
# Keep the slide animation at 60 fps and the original AAC mix.
ffmpeg -v error -y -i "$cut" -map 0:v:0 -map 0:a:0 -vf scale=1600:900:flags=lanczos \
  -c:v libx264 -preset medium -crf 21 -pix_fmt yuv420p -c:a copy -movflags +faststart "$tmp/demo.mp4"
# The README shows the workspace. The website opens on the release title.
ffmpeg -v error -y -ss 2.02 -i "$cut" -frames:v 1 -q:v 2 "$tmp/workspace.jpg"
ffmpeg -v error -y -ss 27 -i "$cut" -frames:v 1 -q:v 2 "$tmp/title.jpg"
mv "$tmp/demo.mp4" docs/bloodslides-demo.mp4
mv "$tmp/workspace.jpg" docs/bloodslides-demo.jpg
mv "$tmp/title.jpg" docs/bloodslides-title.jpg
