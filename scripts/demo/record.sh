#!/bin/bash
# Run from the repository root with Screen Recording enabled (macOS 26+).
set -euo pipefail
node scripts/demo/sync_menu.mjs
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
clang -I native -fobjc-arc -O2 -framework WebKit -framework ApplicationServices -framework AVFoundation -framework Carbon -framework Cocoa -framework CoreGraphics -framework IOKit -framework QuartzCore -framework ScreenCaptureKit -framework ServiceManagement -framework CoreMedia scripts/demo/record.m -o "$tmp/record"
"$tmp/record" "$tmp/capture.mov"
ffmpeg -v error -y -i "$tmp/capture.mov" -t 28 -vf fps=60 -c:v libx264 -crf 19 \
  -preset veryfast -pix_fmt yuv420p -movflags +faststart "$tmp/preview.mp4"
mv "$tmp/preview.mp4" scripts/demo/preview.mp4
bash scripts/demo/sound.sh
ffmpeg -v error -y -ss 2.02 -i scripts/demo/preview.mp4 -frames:v 1 -q:v 2 scripts/demo/poster.jpg
ffmpeg -v error -y -i scripts/demo/preview.mp4 -filter_complex \
  '[0:v]trim=end=9,setpts=PTS-STARTPTS[open];[0:v]trim=start=25,setpts=PTS-STARTPTS[end];[open][end]concat=n=2:v=1:a=0,scale=1440:810,fps=30[v]' \
  -map '[v]' -an -c:v libx264 -crf 20 -preset fast -movflags +faststart scripts/demo/hero.mp4
