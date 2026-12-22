#!/usr/bin/env bash
# Verifies the local environment and configuration before generating HLS.
# Usage: scripts/check_env.sh [--config-only]
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

config_only=0
[[ "${1:-}" == "--config-only" ]] && config_only=1

load_config
validate_config
log "config OK (output=$OUTPUT_DIR, segment=${SEGMENT_DURATION}s, list=$HLS_LIST_SIZE, crf=$VIDEO_CRF, audio=$AUDIO_MODE)"

if (( config_only == 1 )); then
  printf 'config check passed\n'
  exit 0
fi

need_cmd ffmpeg
need_cmd ffprobe
need_cmd node

encoders="$(ffmpeg -hide_banner -encoders 2>/dev/null || true)"
muxers="$(ffmpeg -hide_banner -muxers 2>/dev/null || true)"
grep -q 'libx264' <<<"$encoders" || die "ffmpeg build lacks libx264"
grep -qE '(^|[[:space:]])hls([[:space:]]|$)' <<<"$muxers" || die "ffmpeg build lacks the hls muxer"

ffmpeg -hide_banner -version 2>/dev/null | head -n 1
node --version
printf 'environment check passed\n'
