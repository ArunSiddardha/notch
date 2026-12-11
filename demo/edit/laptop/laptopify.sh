#!/bin/bash
# usage: laptopify.sh in.mp4 out.mp4 [ss t]   -> 3840x2160 MacBook shot (audio kept)
D=/Users/arun/projects/notch-agent/demo/edit/laptop
read SX SY SW SH < $D/geom.txt
IN="$1"; OUT="$2"; EXTRA=()
[ -n "$3" ] && EXTRA=(-ss "$3" -t "$4")
/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg -v error -y "${EXTRA[@]}" -i "$IN" -loop 1 -i $D/bg.png -loop 1 -i $D/mask.png -loop 1 -i $D/frame.png -filter_complex \
"[0:v]scale=${SW}:${SH}:flags=lanczos,format=rgba[s];[2:v]format=gray[m];[s][m]alphamerge[sm];[1:v][sm]overlay=${SX}:${SY}:shortest=1[a];[a][3:v]overlay=0:0,format=yuv420p[v]" \
-map "[v]" -map 0:a? -c:v libx264 -preset medium -crf 14 -r 60 -c:a aac -b:a 256k -shortest "$OUT"
