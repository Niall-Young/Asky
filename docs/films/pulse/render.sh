#!/bin/bash
# From anywhere inside an Asky checkout, pass a new output folder as $1.
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
work="$src/../../../build/pulse"
out="${1:-$work/out}"
mkdir -p "$work" "$out"
out="$(cd "$out" && pwd)"
cd "$work"
if [[ ! -d node_modules/@napi-rs/canvas ]]; then
  npm install --prefix "$PWD" --no-fund --no-audit @napi-rs/canvas@0.1.80
fi
if [[ ! -f chrome-199.rgba || "$src/chrome.cpp" -nt chrome-000.rgba ]]; then
  clang++ -std=c++17 -O3 "$src/chrome.cpp" -o chrome
  ./chrome 0 200
fi
python3 "$src/beat.py" mix.wav
ffmpeg -nostdin -y -v error -i mix.wav -af volume=-4dB "$out/Asky-Pulse.wav"
segment(){
  local i=$1
  node "$src/pulse.mjs" "$((i*250))" "$(((i+1)*250))" |
    ffmpeg -nostdin -y -v error -f rawvideo -pix_fmt rgba -s 1920x1080 -r 60 -i - \
      -vf 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p' -color_primaries bt709 \
      -colorspace bt709 -color_trc bt709 -c:v libx264 -threads 2 -preset fast -crf 14 "part$i.mp4"
  test "$(ffprobe -v error -select_streams v -show_entries stream=nb_frames -of csv=p=0 "part$i.mp4")" = 250
  echo "Part $i complete"
}
for offset in 0 4;do
  pids=()
  for j in 0 1 2 3;do segment "$((offset+j))" & pids+=($!);done
  for id in "${pids[@]}";do wait "$id";done
done
for j in {0..7};do printf "file 'part%d.mp4'\nduration 4.166666667\n" "$j";done > edit.txt
mp4="$out/Asky-Pulse.mp4"
ffmpeg -nostdin -y -v error -f concat -safe 0 -i edit.txt -i "$out/Asky-Pulse.wav" \
 -map 0:v -map 1:a -c:v copy -c:a aac -b:a 288k -movflags +faststart -metadata title='Asky' "$mp4"
ffmpeg -nostdin -xerror -v error -i "$mp4" -f null -
ffmpeg -nostdin -v error -y -ss 25.9 -i "$mp4" -frames:v 1 -q:v 2 "$out/Asky-Pulse.jpg"
ffprobe -v error -show_entries stream=duration,codec_name,nb_frames,r_frame_rate,width,height,channels,sample_rate "$mp4"
