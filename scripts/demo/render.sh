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
# Use the same versionless artwork for the poster and final two seconds.
# Cut before the recorded outro so old preview files cannot reintroduce a tag.
ffmpeg -v error -y -i "$cut" -loop 1 -framerate 60 -i docs/bloodslides-title.jpg \
  -filter_complex "
    [0:v]trim=end_frame=1554,scale=1600:900:flags=lanczos,tpad=stop_mode=clone:stop=126[slides];
    [1:v]trim=end_frame=150,scale=1600:900:flags=lanczos,format=yuva420p,
         fade=in:start_frame=12:nb_frames=24:alpha=1,setpts=PTS+25.5/TB[title];
    [slides][title]overlay=eof_action=repeat[video]" \
  -map '[video]' -map 0:a:0 -t 28 -c:v libx264 -preset medium -crf 21 \
  -pix_fmt yuv420p -c:a copy -movflags +faststart "$tmp/demo.mp4"
ffmpeg -v error -y -ss 2.02 -i "$cut" -frames:v 1 -q:v 2 "$tmp/workspace.jpg"
mv "$tmp/demo.mp4" docs/bloodslides-demo.mp4
mv "$tmp/workspace.jpg" docs/bloodslides-demo.jpg
