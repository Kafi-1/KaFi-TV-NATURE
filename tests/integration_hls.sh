#!/usr/bin/env bash
# Integration test for the full HLS pipeline using a locally generated
# synthetic source served over HTTP on 127.0.0.1. No third-party streams.
# Requires ffmpeg, ffprobe and node. Verifies:
#   - branding to HLS works and playlist validates
#   - restart continues sequence numbers with EXT-X-DISCONTINUITY (append_list)
#   - bounded run stops on time, output dimensions are preserved
#   - unreachable source exits non-zero instead of silently succeeding
# Usage: tests/integration_hls.sh
# shellcheck shell=bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

need_cmd ffmpeg
need_cmd ffprobe
need_cmd node

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kafi-hls-it.XXXXXX")"
SERVER_PID=""
cleanup_all() {
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf -- "$WORK"
}
trap cleanup_all EXIT

src="$WORK/src"
out="$WORK/out"
mkdir -p "$src"

log "generating 24s synthetic HLS source (640x360)"
ffmpeg -hide_banner -nostdin -loglevel error -y \
  -f lavfi -i "testsrc2=size=640x360:rate=25" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 24 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 50 -keyint_min 50 -sc_threshold 0 \
  -c:a aac -b:a 96k \
  -f hls -hls_time 2 -hls_list_size 0 \
  -hls_segment_filename "$src/src_%06d.ts" "$src/index.m3u8"

node "$ROOT/tests/static_server.mjs" "$src" > "$WORK/server.log" 2>&1 &
SERVER_PID=$!
port=""
for _ in $(seq 1 50); do
  port="$(sed -n 's/^PORT=\([0-9][0-9]*\)$/\1/p' "$WORK/server.log" | head -n 1 || true)"
  [[ -n "$port" ]] && break
  sleep 0.2
done
[[ -n "$port" ]] || { cat "$WORK/server.log" >&2; die "static test server did not start"; }
log "test source server listening on 127.0.0.1:$port"

export CONFIG_FILE=none
export SOURCE_URL="http://127.0.0.1:$port/index.m3u8"
export OUTPUT_DIR="$out"
export SEGMENT_DURATION=2
export HLS_LIST_SIZE=4
export VIDEO_PRESET=ultrafast
export VIDEO_CRF=28
export OVERLAY_WIDTH=120
export OVERLAY_MARGIN=12
export STALE_SEGMENT_AGE=30
export RECONNECT_DELAY_INITIAL=1
export RECONNECT_DELAY_MAX=2

log "run 1: bounded 10s branding run"
MAX_RUN_SECONDS=10 bash "$ROOT/scripts/run_channel.sh"
bash "$ROOT/scripts/validate_hls.sh" "$out"
seq_after_1="$(hls_last_sequence "$out/index.m3u8")"
[[ "$seq_after_1" -ge 1 ]] || die "run 1 produced no segments"
grep -q '^#EXT-X-ENDLIST' "$out/index.m3u8" && die "live playlist must not contain ENDLIST"
grep -q '\.tmp' "$out/index.m3u8" && die "playlist references temp files"
first_seg="$(hls_referenced_segments "$out/index.m3u8" | head -n 1)"
dims="$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$out/$first_seg")"
[[ "$dims" == "640x360" ]] || die "aspect/dimensions not preserved: $dims"
aseg="$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of default=nw=1:nk=1 "$out/$first_seg" || true)"
[[ -n "$aseg" ]] || die "audio missing from HLS segment"
log "run 1 OK (last sequence $seq_after_1, dimensions $dims)"

log "run 2: restart against same output dir"
MAX_RUN_SECONDS=8 bash "$ROOT/scripts/run_channel.sh"
bash "$ROOT/scripts/validate_hls.sh" "$out"
seq_after_2="$(hls_last_sequence "$out/index.m3u8")"
(( seq_after_2 > seq_after_1 )) || die "sequence did not continue across restart ($seq_after_1 -> $seq_after_2)"
grep -q '^#EXT-X-DISCONTINUITY' "$out/index.m3u8" || die "restart did not mark EXT-X-DISCONTINUITY"
window="$(grep -c '^#EXTINF:' "$out/index.m3u8")"
(( window <= HLS_LIST_SIZE )) || die "playlist window exceeds HLS_LIST_SIZE ($window)"
log "run 2 OK (sequence continued $seq_after_1 -> $seq_after_2, window $window, discontinuity marked)"

log "run 3: unreachable source must fail"
kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
if MAX_RUN_SECONDS=3 bash "$ROOT/scripts/run_channel.sh" >/dev/null 2>&1; then
  die "run against unreachable source unexpectedly succeeded"
fi
log "run 3 OK (unreachable source reported as failure)"

printf 'integration HLS test passed\n'
