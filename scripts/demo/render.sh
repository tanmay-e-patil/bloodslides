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
# The app plays the tray sound on landing, 480 ms after dawn and 340 ms after dusk.
"$tmp/film" --tray "$tmp/tray.wav"
"$tmp/film" | ffmpeg "${raw[@]}" -i assets/slide.wav -i "$tmp/tray.wav" \
  -filter_complex '[1:a]asplit=3[a][b][c];[a]adelay=2500:all=1[A];[b]adelay=5000:all=1[B];[c]adelay=10000:all=1[C];[2:a]asplit=2[am][pm];[am]adelay=17480:all=1[D];[pm]adelay=18940:all=1[E];[A][B][C][D][E]amix=inputs=5:normalize=0,volume=2,apad=whole_dur=19.9[s]' \
  -map 0:v -map '[s]' -c:v libx264 -crf 16 -preset fast -pix_fmt yuv420p \
  -c:a aac -b:a 128k -movflags +faststart "$tmp/demo.mp4"
mv "$tmp/poster.jpg" docs/bloodslides-demo.jpg
mv "$tmp/demo.mp4" docs/bloodslides-demo.mp4
