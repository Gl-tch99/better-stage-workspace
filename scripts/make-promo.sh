#!/usr/bin/env bash
# Makes the README promo video: records `--demo --tour` on the main display, then adds a title
# card, captions and an end card. Writes docs/promo.mp4 and docs/promo.webp (the inline preview).
# The terminal needs Screen Recording permission; the main display is covered for ~40 s.
# Needs ffmpeg (with libx264 and libwebp) and ImageMagick.
#
#   RECORDING=path/to/tour.mov   reuse a recording instead of making a new one
#   KEEP_DOTS=x:w                part of the menu bar left sharp, as fractions of the screen
#                                width (default: the demo's dots on a 5K display); the rest is
#                                blurred so other menu bar items stay out of the video
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
calc() { awk "BEGIN { printf \"%.3f\", $1 }"; }

# 1. Recording. The tour starts 1.2 s after launch and takes about 26 s.
TOUR=${RECORDING:-$WORK/tour.mov}
if [[ -z "${RECORDING:-}" ]]; then
  swift build --product BetterStage
  BIN="$(swift build --show-bin-path)/BetterStage"
  screencapture -v -V 36 -D 1 -x "$TOUR" &
  REC=$!
  sleep 1.5
  "$BIN" --demo --tour &
  APP=$!
  sleep 37
  kill "$APP"
  wait "$REC" || true
fi

# 2. Static layers.
ICON=$ROOT/Support/AppIcon-1024.png
SF=/System/Library/Fonts/SFNS.ttf       # has the ⌥ ⌃ glyphs
BOLD=Helvetica-Neue-Bold
MED=Helvetica-Neue-Medium
cd "$WORK"

magick -size 1920x1080 gradient:'#161b26'-'#07080c' \
  \( -size 1920x1080 radial-gradient:'#2a3350'-none -alpha set -channel A -evaluate multiply 0.55 +channel \) \
  -compose screen -composite bg.png
# The recording sits in a rounded 1600x900 frame with a shadow; captions go in the band below.
magick -size 1600x900 xc:black -fill white -draw "roundrectangle 0,0 1599,899 18,18" -alpha off mask.png
magick bg.png \( -size 1920x1080 xc:none -fill 'rgba(0,0,0,0.85)' -draw "roundrectangle 160,44 1759,943 18,18" -blur 0x28 \) \
  -composite \( -size 1920x1080 xc:none -fill none -stroke 'rgba(255,255,255,0.10)' -strokewidth 2 \
  -draw "roundrectangle 159,35 1760,936 19,19" \) -composite stage.png

magick bg.png \( "$ICON" -resize 300x300 \) -gravity center -geometry +0-150 -composite \
  -font $BOLD -pointsize 104 -fill white -annotate +0+70 "Better Stage" \
  -font $MED -pointsize 40 -fill '#aab3c5' -annotate +0+160 "A macOS workspace manager that leaves the screen to your windows" \
  intro.png
magick bg.png \( "$ICON" -resize 220x220 \) -gravity center -geometry +0-190 -composite \
  -font $BOLD -pointsize 88 -fill white -annotate +0+0 "Better Stage" \
  -font $SF -pointsize 40 -fill '#d5dbe6' -annotate +0+90 "Hold ⌥ to see everything. Let go to get there." \
  -font $MED -pointsize 32 -fill '#7f8aa0' -annotate +0+180 "Free and open source  ·  macOS 26+" \
  -font $MED -pointsize 32 -fill '#7fa8ff' -annotate +0+230 "github.com/nicholasxjy/better-stage-workspace" \
  outro.png

# Captions: text, start, end in seconds into the clip, following the tour's steps.
CAPTIONS=(
  "Hold ⌥  —  every workspace, live, in one row"        0.6  4.6
  "Let go of ⌥  —  and you are there"                    4.6  7.2
  "Hold ⌃⌥  —  a deck of windows fans out"               7.2  11.0
  "Deck: windows stack like cards, titles peeking out"   11.0 14.6
  "Point at the menu bar dots  —  the shelf drops down"  14.6 18.8
  "A quick ⌥1 goes straight back"                        18.9 21.7
  "Tiles, deck or free  —  a layout for every workspace" 21.7 25.5
)

# 3. Composition.
SS=2.3     # the demo desktop is up
DUR=25.5
INTRO=3.0
OUTRO=4.0
XF=0.6

read -r SRC_W SRC_H < <(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$TOUR" | tr x ' ')
IFS=: read -r KX KW <<< "${KEEP_DOTS:-0.498:0.086}"
BAR_H=$(( SRC_H * 226 / 10000 / 2 * 2 ))
KEEP_X=$(( $(calc "$KX * $SRC_W" | cut -d. -f1) / 2 * 2 ))
KEEP_W=$(( $(calc "$KW * $SRC_W" | cut -d. -f1) / 2 * 2 ))
BLUR=$(( BAR_H / 2 - 2 ))

inputs=()
filters=""
last=base
n=5
for ((i = 0; i < ${#CAPTIONS[@]}; i += 3)); do
  a=${CAPTIONS[i+1]} b=${CAPTIONS[i+2]}
  d=$(calc "$b - $a")
  magick -size 1920x144 xc:none -font $SF -pointsize 44 -fill white -stroke white -strokewidth 0.8 \
    -gravity center -annotate +0+4 "${CAPTIONS[i]}" "cap$n.png"
  inputs+=(-loop 1 -framerate 30 -t "$d" -i "cap$n.png")
  filters+="[$n:v]format=rgba,fade=in:st=0:d=0.3:alpha=1,fade=out:st=$(calc "$d - 0.3"):d=0.3:alpha=1,setpts=PTS-STARTPTS+$a/TB[c$n];"
  filters+="[$last][c$n]overlay=0:936:eof_action=pass[v$n];"
  last=v$n
  n=$((n + 1))
done

ffmpeg -v error -y \
  -ss $SS -t $DUR -i "$TOUR" \
  -loop 1 -framerate 30 -t $DUR -i stage.png \
  -loop 1 -framerate 30 -t $DUR -i mask.png \
  -loop 1 -framerate 30 -t $INTRO -i intro.png \
  -loop 1 -framerate 30 -t $OUTRO -i outro.png \
  "${inputs[@]}" \
  -filter_complex "
    [0:v]fps=30,setpts=PTS-STARTPTS,split=3[s0][s1][s2];
    [s1]crop=$SRC_W:$BAR_H:0:0,boxblur=luma_radius=$BLUR:luma_power=3:chroma_radius=$((BLUR / 2)):chroma_power=3[bar];
    [s2]crop=$KEEP_W:$BAR_H:$KEEP_X:0[dots];
    [s0][bar]overlay=0:0[t1];
    [t1][dots]overlay=$KEEP_X:0,scale=1600:900:flags=lanczos,format=rgba[scr];
    [2:v]format=gray,scale=1600:900[m];
    [scr][m]alphamerge[scrm];
    [1:v]format=rgba[bg];
    [bg][scrm]overlay=160:36[base];
    $filters
    [$last]format=yuv420p,setsar=1[demo];
    [3:v]format=yuv420p,setsar=1[intro];
    [4:v]format=yuv420p,setsar=1[outro];
    [intro][demo]xfade=transition=fade:duration=$XF:offset=$(calc "$INTRO - $XF")[a];
    [a][outro]xfade=transition=fade:duration=$XF:offset=$(calc "$INTRO + $DUR - 2 * $XF")[out]
  " \
  -map "[out]" -c:v libx264 -preset slow -crf 22 -pix_fmt yuv420p -movflags +faststart -an "$ROOT/docs/promo.mp4"

# A GIF of the same length is ~20 MB; animated WebP is a tenth of that.
ffmpeg -v error -y -i "$ROOT/docs/promo.mp4" -vf "fps=15,scale=1280:-1:flags=lanczos" \
  -c:v libwebp_anim -quality 75 -loop 0 "$ROOT/docs/promo.webp"
echo "Wrote docs/promo.mp4 and docs/promo.webp"
