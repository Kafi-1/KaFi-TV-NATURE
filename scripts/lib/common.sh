#!/usr/bin/env bash
# Shared helpers for KaFi TV NATURE scripts. Source this file; do not execute it.
# shellcheck shell=bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT

PLAYLIST_NAME="index.m3u8"
SEGMENT_PREFIX="seg_"
export PLAYLIST_NAME SEGMENT_PREFIX

log() {
  printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2
}

die() {
  log "ERROR: $*"
  exit 1
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Load a KEY=value env file. Existing environment variables take precedence,
# so CI secrets/vars and explicit overrides always win over the file.
# Only KEY=value lines and # comments are supported; values are literal
# (no shell expansion), optional matching single/double quotes are stripped.
load_env_file() {
  local file="$1" line key value
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="$(trim "$line")"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || die "invalid config line in $file: $line"
    key="$(trim "${line%%=*}")"
    value="$(trim "${line#*=}")"
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || die "invalid config key in $file: $key"
    if [[ "$value" =~ ^\"(.*)\"$ ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    fi
    if [[ -z "${!key+x}" ]]; then
      printf -v "$key" '%s' "$value"
      export "${key?}"
    fi
  done < "$file"
}

load_config() {
  local config_file="${CONFIG_FILE:-$REPO_ROOT/config/channel.env}"
  if [[ "$config_file" != "none" && "$config_file" != "-" && -f "$config_file" ]]; then
    log "loading config: $config_file"
    load_env_file "$config_file"
  fi
  apply_defaults
}

apply_defaults() {
  : "${OUTPUT_DIR:=out/nature}"
  case "$OUTPUT_DIR" in
    /*) ;;
    *) OUTPUT_DIR="$REPO_ROOT/$OUTPUT_DIR" ;;
  esac
  : "${LOGO_PATH:=assets/watermark.png}"
  case "$LOGO_PATH" in
    /*) ;;
    *) LOGO_PATH="$REPO_ROOT/$LOGO_PATH" ;;
  esac
  : "${SOURCE_URL:=}"
  : "${SEGMENT_DURATION:=4}"
  : "${HLS_LIST_SIZE:=6}"
  : "${VIDEO_CRF:=18}"
  : "${VIDEO_PRESET:=veryfast}"
  : "${AUDIO_MODE:=copy}"
  : "${OVERLAY_WIDTH:=300}"
  : "${OVERLAY_MARGIN:=36}"
  : "${RECONNECT_DELAY_INITIAL:=2}"
  : "${RECONNECT_DELAY_MAX:=60}"
  : "${STALE_SEGMENT_AGE:=300}"
  : "${MAX_RUN_SECONDS:=0}"
  : "${PUBLISH_METHOD:=rsync}"
  : "${DEPLOY_HOST:=}"
  : "${DEPLOY_USER:=}"
  : "${DEPLOY_PORT:=22}"
  : "${DEPLOY_PATH:=}"
  : "${DEPLOY_IDENTITY_FILE:=}"
  : "${PUBLIC_URL:=}"
  : "${DRY_RUN:=0}"
  : "${PAGES_CUSTOM_DOMAIN:=cnd.kafi-tv.xyz.ci}"
  : "${PAGES_SUBDIR:=preview}"
  : "${PAGES_SITE_DIR:=_site}"
  export OUTPUT_DIR LOGO_PATH SOURCE_URL SEGMENT_DURATION HLS_LIST_SIZE
  export VIDEO_CRF VIDEO_PRESET AUDIO_MODE OVERLAY_WIDTH OVERLAY_MARGIN
  export RECONNECT_DELAY_INITIAL RECONNECT_DELAY_MAX STALE_SEGMENT_AGE MAX_RUN_SECONDS
  export PUBLISH_METHOD DEPLOY_HOST DEPLOY_USER DEPLOY_PORT DEPLOY_PATH
  export DEPLOY_IDENTITY_FILE PUBLIC_URL DRY_RUN
  export PAGES_CUSTOM_DOMAIN PAGES_SUBDIR PAGES_SITE_DIR
}

validate_config_common() {
  [[ "$SEGMENT_DURATION" =~ ^[0-9]+$ ]] && (( SEGMENT_DURATION >= 2 && SEGMENT_DURATION <= 15 )) \
    || die "SEGMENT_DURATION must be an integer between 2 and 15"
  [[ "$HLS_LIST_SIZE" =~ ^[0-9]+$ ]] && (( HLS_LIST_SIZE >= 3 && HLS_LIST_SIZE <= 30 )) \
    || die "HLS_LIST_SIZE must be an integer between 3 and 30"
  [[ "$VIDEO_CRF" =~ ^[0-9]+$ ]] && (( VIDEO_CRF >= 0 && VIDEO_CRF <= 51 )) \
    || die "VIDEO_CRF must be an integer between 0 and 51"
  [[ "$VIDEO_PRESET" =~ ^(ultrafast|superfast|veryfast|faster|fast|medium|slow|slower|veryslow)$ ]] \
    || die "VIDEO_PRESET is not a valid x264 preset"
  [[ "$AUDIO_MODE" =~ ^(copy|aac)$ ]] || die "AUDIO_MODE must be copy or aac"
  [[ "$OVERLAY_WIDTH" =~ ^[0-9]+$ ]] && (( OVERLAY_WIDTH >= 16 && OVERLAY_WIDTH <= 1920 )) \
    || die "OVERLAY_WIDTH must be an integer between 16 and 1920"
  [[ "$OVERLAY_MARGIN" =~ ^[0-9]+$ ]] && (( OVERLAY_MARGIN <= 500 )) \
    || die "OVERLAY_MARGIN must be an integer between 0 and 500"
  [[ "$RECONNECT_DELAY_INITIAL" =~ ^[0-9]+$ ]] && (( RECONNECT_DELAY_INITIAL >= 1 )) \
    || die "RECONNECT_DELAY_INITIAL must be a positive integer"
  [[ "$RECONNECT_DELAY_MAX" =~ ^[0-9]+$ ]] && (( RECONNECT_DELAY_MAX >= RECONNECT_DELAY_INITIAL )) \
    || die "RECONNECT_DELAY_MAX must be >= RECONNECT_DELAY_INITIAL"
  [[ "$STALE_SEGMENT_AGE" =~ ^[0-9]+$ ]] && (( STALE_SEGMENT_AGE >= 30 )) \
    || die "STALE_SEGMENT_AGE must be an integer >= 30"
  [[ "$MAX_RUN_SECONDS" =~ ^[0-9]+$ ]] || die "MAX_RUN_SECONDS must be a non-negative integer"
  [[ "$DRY_RUN" =~ ^(0|1)$ ]] || die "DRY_RUN must be 0 or 1"
  [[ -f "$LOGO_PATH" && -s "$LOGO_PATH" ]] || die "watermark not found or empty: $LOGO_PATH"
}

validate_config() {
  validate_config_common
  [[ -n "$SOURCE_URL" ]] || die "SOURCE_URL is required (set it in config/channel.env or the environment)"
  [[ "$SOURCE_URL" =~ ^https?://[^[:space:]]+$ ]] || die "SOURCE_URL must be an http(s) URL"
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

playlist_path() {
  printf '%s/%s' "${1:-$OUTPUT_DIR}" "$PLAYLIST_NAME"
}

# Last HLS media sequence number present in a playlist. Prints -1 when the
# playlist does not exist or has no segments.
hls_last_sequence() {
  local playlist="$1" result
  if [[ ! -f "$playlist" ]]; then
    printf '%s' -1
    return 0
  fi
  # Single pass over one open file so a concurrent atomic playlist replace
  # cannot mix two generations (media sequence from one, EXTINF count from another).
  result="$(awk '
    /^#EXT-X-MEDIA-SEQUENCE:/ {
      seq = $0
      sub(/^#EXT-X-MEDIA-SEQUENCE:[ \t]*/, "", seq)
      sub(/[^0-9].*$/, "", seq)
      if (seq == "") seq = 0
    }
    /^#EXTINF:/ { count++ }
    END {
      if (seq == "") seq = 0
      print seq + count - 1
    }
  ' "$playlist" 2>/dev/null || true)"
  printf '%s' "${result:--1}"
}

# Current EXT-X-MEDIA-SEQUENCE (0 when absent). With -hls_flags append_list,
# ffmpeg numbers the newly appended segments starting after the entries it
# loads from the existing playlist, so passing the media sequence as
# -start_number makes new segment names continue exactly at last+1.
hls_media_sequence() {
  local playlist="$1" seq
  [[ -f "$playlist" ]] || { printf '0'; return 0; }
  seq="$(sed -n 's/^#EXT-X-MEDIA-SEQUENCE:\([0-9][0-9]*\).*/\1/p' "$playlist" | head -n 1)"
  printf '%s' "${seq:-0}"
}

# Lists segment basenames referenced by the playlist, one per line.
hls_referenced_segments() {
  local playlist="$1"
  [[ -f "$playlist" ]] || return 0
  grep -v '^#' "$playlist" | tr -d '\r' | sed '/^[[:space:]]*$/d'
}

file_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}
