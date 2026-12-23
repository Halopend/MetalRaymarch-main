#!/bin/bash
# Cuts the iPhone preview: Scripts/app_preview/edit.sh WORKDIR OUT.mp4
# WORKDIR holds footage/ (render.sh), ui/slider.mov and ui/pick.mov (simulator
# recordings), status.png, end.png and track.wav. 120 BPM: one beat = 15 frames.
set -euo pipefail
work=$(cd "$1" && pwd) out=$2
seg="$work/segments"; rm -rf "$seg"; mkdir -p "$seg"
ff="ffmpeg -v error -y"
tags="-color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv"
enc="-an -c:v libx264 -preset ultrafast -crf 6 -pix_fmt yuv420p $tags"
# scene START FRAMES [SKIP_SECONDS]
scene() { $ff -ss "${3:-0}" -i "$work/footage/$1.mkv" -vf "scale=886:1920:flags=lanczos:out_color_matrix=bt709:out_range=tv,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709,setsar=1,fps=30" -frames:v "$2" $enc "$seg/$1.mkv"; }
# ui START FRAMES RECORDING FROM_SECONDS SPEED
ui() { $ff -i "$work/ui/$3.mov" -vf "trim=start=$4,setpts=(PTS-STARTPTS)/$5,fps=30,scale=886:-2:flags=lanczos,crop=886:1920:0:0,setsar=1,setparams=color_trc=bt709" -frames:v "$2" $enc "$seg/$1.mkv"; }

scene 000 60; scene 060 30; scene 090 30; scene 120 60
ui 180 60 slider 0.35 1.1
for n in 240 270 300 330 360; do scene $n 30; done
scene 390 60
ui 450 25 pick 0.15 1.9; ui 475 5 pick 3.40 1     # scroll, then the tap; cut before the scene loads
scene 480 120
for n in 600 630 660 690; do scene $n 30; done
scene 720 15 1.5; scene 735 15; scene 750 15; scene 765 15
scene 780 15 0.6; scene 795 15; scene 810 15; scene 825 15 0.2
scene 840 45

for f in "$seg"/*.mkv; do echo "file '$f'"; done > "$work/list.txt"
still="-loop 1 -framerate 30 -t 29.5"
$ff -f concat -safe 0 -i "$work/list.txt" $still -i "$work/status.png" $still -i "$work/end.png" -i "$work/track.wav" -filter_complex "[2]format=rgba,fade=in:st=28:d=0.2:alpha=1[e];[0][1]overlay=enable='lt(n,840)'[a];[a][e]overlay=enable='gte(n,840)',format=yuv420p[v];[3]loudnorm=I=-14:TP=-1.5:LRA=7,aresample=48000[s]" \
  -map "[v]" -map "[s]" -frames:v 885 -c:v libx264 -preset fast -profile:v high -level 4.0 -b:v 12.6M -maxrate 14M -bufsize 14M -g 30 -r 30 $tags -c:a aac -b:a 256k -ac 2 -t 29.5 -movflags +faststart "$out"
