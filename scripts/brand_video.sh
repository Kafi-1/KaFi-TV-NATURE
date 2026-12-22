#!/usr/bin/env bash
# Overlays the KaFi TV NATURE watermark on a single input (file or stream URL)
# and writes a branded MP4. ONE-OFF CLIP UTILITY (used by the synthetic
# branding test); it is NOT the live channel. Continuous branded HLS is
# produced by scripts/run_channel.sh (MAX_RUN_SECONDS=0).
# Aspect ratio and audio are preserved; video is re-encoded with libx264.
# Usage: scripts/brand_video.sh <input> <output.mp4> [max_seconds]
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

input="${1:-}"
output="${2:-}"
max_seconds="${3:-}"
[[ -n "$input" && -n "$output" ]] || die "usage: brand_video.sh <input> <output.mp4> [max_seconds]"
[[ -f "$input" || "$input" =~ ^https?:// ]] || die "input not found: $input"

load_config
validate_config_common
need_cmd ffmpeg

filter="[1:v]scale=${OVERLAY_WIDTH}:-1[logo];[0:v][logo]overlay=x=main_w-overlay_w-${OVERLAY_MARGIN}:y=${OVERLAY_MARGIN}:eof_action=repeat:format=auto[v]"

cmd=(
  ffmpeg -hide_banner -nostdin -loglevel warning -y
  -i "$input"
  -loop 1 -framerate 1 -i "$LOGO_PATH"
  -filter_complex "$filter"
  -map "[v]" -map "0:a?" -shortest
  -c:v libx264 -preset "$VIDEO_PRESET" -crf "$VIDEO_CRF" -pix_fmt yuv420p
  -profile:v high -sc_threshold 0
)
if [[ "$AUDIO_MODE" == "copy" ]]; then
  cmd+=(-c:a copy)
else
  cmd+=(-c:a aac -b:a 128k)
fi
if [[ -n "$max_seconds" ]]; then
  [[ "$max_seconds" =~ ^[0-9]+$ ]] || die "max_seconds must be an integer"
  cmd+=(-t "$max_seconds")
fi
cmd+=(-movflags +faststart "$output")

log "branding $input -> $output"
"${cmd[@]}"
log "done: $output"
