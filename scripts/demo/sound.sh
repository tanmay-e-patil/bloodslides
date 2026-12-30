#!/bin/bash
# Run from the repository root. Replaces only the preview's audio track.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
clang -I native -fobjc-arc -O2 scripts/demo/film.m -o "$tmp/film" \
  -framework ApplicationServices -framework AVFoundation -framework Carbon \
  -framework Cocoa -framework CoreGraphics -framework IOKit -framework QuartzCore \
  -framework ScreenCaptureKit -framework ServiceManagement
"$tmp/film" --tray "$tmp/tray.wav"
# Cue times in milliseconds. Use the native samples for switches and theme landings.
# A short, filtered excerpt of the slide supplies quieter menu ticks.
mix='anullsrc=r=44100:cl=mono:d=28[s0];'
count=1
cue() {
    mix+="[$1:a]$2,volume=$3dB,adelay=$4:all=1[s$count];"
    count=$((count+1))
}
for t in 1550 5150 6120 7120 7700 8280 10050 19100 21100 24000 24480 24960 25440; do
    cue 1 anull 9 "$t"
done
for t in 9200 11000 12320 16680 18560 20500; do
    cue 1 'atrim=duration=0.095,highpass=f=900,afade=t=out:st=0.04:d=0.055' 5 "$t"
done
for t in 720 13910 14780 26120; do
    cue 2 anull 9 "$t"
done
for ((i=0;i<count;i++)); do mix+="[s$i]"; done
mix+="amix=inputs=$count:normalize=0[a]"
ffmpeg -v error -y -i scripts/demo/preview.mp4 -i assets/slide.wav -i "$tmp/tray.wav" \
    -filter_complex "$mix" -map 0:v -map '[a]' -c:v copy -c:a aac -b:a 160k \
    -movflags +faststart "$tmp/preview.mp4"
mv "$tmp/preview.mp4" scripts/demo/preview.mp4
