#!/usr/bin/env bash
# Continuous HLS branding supervisor.
#
# Reads SOURCE_URL (authorized source), overlays the watermark top-right,
# writes HLS to OUTPUT_DIR/index.m3u8 + seg_NNNNNN.ts, and reconnects with
# exponential backoff when the source or ffmpeg fails. Playlist writes are
# atomic (ffmpeg temp_file flag), sequence numbers continue across restarts
# via append_list + EXT-X-DISCONTINUITY, and expired segments are cleaned up.
#
# MAX_RUN_SECONDS=0 means run until terminated (use a real supervisor/service
# for that); a positive value bounds the run (used by GitHub Actions).
# Usage: scripts/run_channel.sh
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

load_config
validate_config
need_cmd ffmpeg
need_cmd ffprobe

mkdir -p "$OUTPUT_DIR"
playlist="$OUTPUT_DIR/$PLAYLIST_NAME"

child_pid=""
shutdown() {
  log "received termination signal; stopping ffmpeg"
  if [[ -n "$child_pid" ]] && kill -0 "$child_pid" 2>/dev/null; then
    kill -TERM "$child_pid" 2>/dev/null || true
    wait "$child_pid" 2>/dev/null || true
  fi
  child_pid=""
  local rc=0
  if [[ -f "$playlist" ]]; then
    bash "$REPO_ROOT/scripts/cleanup.sh" "$OUTPUT_DIR" "$STALE_SEGMENT_AGE" >/dev/null 2>&1 || true
    if bash "$REPO_ROOT/scripts/validate_hls.sh" "$OUTPUT_DIR"; then
      log "playlist valid after shutdown"
    else
      log "ERROR: playlist failed validation after shutdown"
      rc=1
    fi
  else
    log "ERROR: no playlist present at shutdown"
    rc=1
  fi
  exit "$rc"
}
trap shutdown INT TERM

started_at="$(date +%s)"
attempt=0
successful_runs=0

if (( MAX_RUN_SECONDS > 0 )); then
  log "supervisor started (mode=bounded duration=${MAX_RUN_SECONDS}s output=$OUTPUT_DIR)"
else
  log "supervisor started (mode=continuous output=$OUTPUT_DIR; runs until SIGINT/SIGTERM)"
fi

while true; do
  now="$(date +%s)"
  elapsed=$((now - started_at))
  if (( MAX_RUN_SECONDS > 0 )); then
    remaining=$((MAX_RUN_SECONDS - elapsed))
    if (( remaining <= 0 )); then
      log "run duration reached (${MAX_RUN_SECONDS}s); stopping"
      break
    fi
  else
    remaining=0
  fi

  last_seq="$(hls_last_sequence "$playlist")"
  next_seq=$((last_seq + 1))
  start_arg=0
  append=0
  flags="independent_segments+temp_file+delete_segments+omit_endlist"
  if (( last_seq >= 0 )); then
    append=1
    flags+="+append_list+discont_start"
    # append_list numbers loaded entries from -start_number, so media sequence
    # makes the appended segments continue at last_seq+1.
    start_arg="$(hls_media_sequence "$playlist")"
  fi

  filter="[1:v]scale=${OVERLAY_WIDTH}:-1[logo];[0:v][logo]overlay=x=main_w-overlay_w-${OVERLAY_MARGIN}:y=${OVERLAY_MARGIN}:eof_action=repeat:format=auto[v]"
  cmd=(
    ffmpeg -hide_banner -nostdin -loglevel warning -y
    -reconnect 1 -reconnect_streamed 1 -reconnect_on_network_error 1 -reconnect_delay_max 5 -rw_timeout 20000000
    -i "$SOURCE_URL"
    -loop 1 -framerate 1 -i "$LOGO_PATH"
    -filter_complex "$filter"
    -map "[v]" -map "0:a?" -shortest
    -c:v libx264 -preset "$VIDEO_PRESET" -crf "$VIDEO_CRF" -pix_fmt yuv420p
    -profile:v high -sc_threshold 0
    -force_key_frames "expr:gte(t,n_forced*${SEGMENT_DURATION})"
  )
  if [[ "$AUDIO_MODE" == "copy" ]]; then
    cmd+=(-c:a copy)
  else
    cmd+=(-c:a aac -b:a 128k)
  fi
  cmd+=(
    -f hls -hls_time "$SEGMENT_DURATION" -hls_list_size "$HLS_LIST_SIZE"
    -hls_flags "$flags"
    -hls_segment_filename "$OUTPUT_DIR/${SEGMENT_PREFIX}%06d.ts"
    -start_number "$start_arg"
  )
  if (( remaining > 0 )); then
    cmd+=(-t "$remaining")
  fi
  cmd+=("$playlist")

  attempt=$((attempt + 1))
  log "starting ffmpeg attempt=$attempt start_number=$start_arg next_segment=$next_seq append=$append"
  attempt_started="$(date +%s)"
  "${cmd[@]}" &
  child_pid=$!
  set +e
  wait "$child_pid"
  rc=$?
  set -e
  child_pid=""
  ran_for=$(( $(date +%s) - attempt_started ))
  (( rc == 0 )) && successful_runs=$((successful_runs + 1))
  log "ffmpeg exited rc=$rc after ${ran_for}s"

  bash "$REPO_ROOT/scripts/cleanup.sh" "$OUTPUT_DIR" "$STALE_SEGMENT_AGE" >/dev/null 2>&1 || true

  now="$(date +%s)"
  if (( MAX_RUN_SECONDS > 0 && now - started_at >= MAX_RUN_SECONDS )); then
    log "run duration reached (${MAX_RUN_SECONDS}s); stopping"
    break
  fi

  # Reset backoff after a healthy session, otherwise grow exponentially.
  if (( ran_for >= 30 )); then
    attempt=0
  fi
  delay=$(( RECONNECT_DELAY_INITIAL << (attempt > 6 ? 6 : attempt) ))
  (( delay > RECONNECT_DELAY_MAX )) && delay="$RECONNECT_DELAY_MAX"
  if (( MAX_RUN_SECONDS > 0 )); then
    remaining=$((MAX_RUN_SECONDS - (now - started_at)))
    (( delay > remaining )) && delay="$remaining"
    (( delay <= 0 )) && break
  fi
  log "reconnecting in ${delay}s"
  sleep "$delay"
done

(( successful_runs > 0 )) || die "no ffmpeg run completed successfully; nothing was generated"
if [[ -f "$playlist" ]]; then
  bash "$REPO_ROOT/scripts/validate_hls.sh" "$OUTPUT_DIR" || die "generated HLS failed validation"
else
  die "no playlist was produced at $playlist"
fi
log "supervisor finished successfully"
