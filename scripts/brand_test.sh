#!/usr/bin/env bash
# SYNTHETIC branding test (never the production channel): brands a synthetic
# clip generated locally (no external source), then checks that the watermark
# is actually visible, the aspect ratio is unchanged and audio was preserved.
# Safe to run in CI and offline; written to a temp dir, never to OUTPUT_DIR.
# Usage: scripts/brand_test.sh [work_dir]
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

work="${1:-}"
if [[ -z "$work" ]]; then
  work="$(mktemp -d "${TMPDIR:-/tmp}/kafi-brand-test.XXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
else
  mkdir -p "$work"
fi

load_config
validate_config_common
need_cmd ffmpeg
need_cmd ffprobe

work_abs="$(cd "$work" && pwd)"
case "$work_abs" in
  "$OUTPUT_DIR"|"$OUTPUT_DIR"/*) die "brand_test work dir must not be OUTPUT_DIR ($OUTPUT_DIR)" ;;
esac
log "SYNTHETIC branding test (not the production channel), work dir: $work_abs"

source_clip="$work/source.mp4"
branded_clip="$work/branded.mp4"

log "generating synthetic 6s source clip (1280x720, h264+aac)"
ffmpeg -hide_banner -nostdin -loglevel error -y \
  -f lavfi -i "color=c=0x101820:s=1280x720:r=25" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 6 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -b:a 128k \
  "$source_clip"

bash "$REPO_ROOT/scripts/brand_video.sh" "$source_clip" "$branded_clip"

# 1) stream checks: video stays 1280x720 h264 and audio stays present
vstream="$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height -of default=nw=1 "$branded_clip")"
echo "$vstream" | grep -q '^codec_name=h264$' || die "branded video is not h264: $vstream"
echo "$vstream" | grep -q '^width=1280$' || die "video width changed: $vstream"
echo "$vstream" | grep -q '^height=720$' || die "video height changed: $vstream"
astream="$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of default=nw=1 "$branded_clip" || true)"
grep -q '^codec_name=' <<<"$astream" || die "audio stream missing from branded output"

duration="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$branded_clip")"
awk -v d="$duration" 'BEGIN { exit !(d >= 5.0) }' || die "branded duration too short: $duration"

# 2) watermark visibility: compare average luma in the top-right overlay box
#    against an untouched control box of the same size on the dark background.
crop_w=$OVERLAY_WIDTH
crop_h=$(( OVERLAY_WIDTH * 288 / 603 )) # watermark aspect ratio (603x288)
logo_x=$(( 1280 - OVERLAY_MARGIN - crop_w ))
logo_y=$OVERLAY_MARGIN

avg_luma() {
  local x="$1" y="$2" filter_out
  filter_out="$(ffmpeg -hide_banner -nostdin -loglevel error -ss 1 -i "$branded_clip" -frames:v 1 \
    -vf "crop=${crop_w}:${crop_h}:${x}:${y},signalstats,metadata=print:file=-" \
    -f null - 2>/dev/null | sed -n 's/^lavfi\.signalstats\.YAVG=//p' | head -n 1)"
  [[ -n "$filter_out" ]] || die "could not measure luma at ${x},${y}"
  printf '%s' "$filter_out"
}

logo_luma="$(avg_luma "$logo_x" "$logo_y")"
control_luma="$(avg_luma "$OVERLAY_MARGIN" "$OVERLAY_MARGIN")"
log "watermark region luma=$logo_luma, control region luma=$control_luma"

awk -v a="$logo_luma" -v b="$control_luma" 'BEGIN { exit !(a > b + 5) }' \
  || die "watermark not detected in overlay region (logo=$logo_luma control=$control_luma)"

printf 'branding test passed (watermark visible, aspect ratio and audio preserved)\n'
