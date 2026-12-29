#!/bin/bash
# Run from the repo root on macOS with Xcode command line tools and ffmpeg.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
clang -I native -fobjc-arc -O2 scripts/demo/film.m -o "$tmp/film" \
  -framework ApplicationServices -framework AVFoundation -framework Carbon \
  -framework Cocoa -framework CoreGraphics -framework IOKit -framework QuartzCore \
  -framework ScreenCaptureKit -framework ServiceManagement
raw=(-v error -y -f rawvideo -pix_fmt rgba -s 1600x900 -r 30 -i -)
"$tmp/film" 0.52 | ffmpeg "${raw[@]}" -frames:v 1 -q:v 2 "$tmp/poster.jpg"
# Only changing slides triggers the switch sound in the app.
"$tmp/film" | ffmpeg "${raw[@]}" -i assets/slide.wav \
  -filter_complex '[1:a]asplit=3[a][b][c];[a]adelay=2500:all=1[A];[b]adelay=5000:all=1[B];[c]adelay=10000:all=1[C];[A][B][C]amix=inputs=3:normalize=0,volume=2,apad=whole_dur=17.5[s]' \
  -map 0:v -map '[s]' -c:v libx264 -crf 16 -preset fast -pix_fmt yuv420p \
  -c:a aac -b:a 128k -movflags +faststart "$tmp/demo.mp4"
mv "$tmp/poster.jpg" docs/bloodslides-demo.jpg
mv "$tmp/demo.mp4" docs/bloodslides-demo.mp4
