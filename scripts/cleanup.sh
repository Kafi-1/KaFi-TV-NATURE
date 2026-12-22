#!/usr/bin/env bash
# Safely deletes expired segmentation files from an HLS output directory.
# A file is only removed when it is NOT referenced by index.m3u8 and is older
# than STALE_SEGMENT_AGE seconds. Playlists and unknown files are never touched.
# Usage: scripts/cleanup.sh <hls_dir> [max_age_seconds]
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

dir="${1:-${OUTPUT_DIR:-}}"
max_age="${2:-${STALE_SEGMENT_AGE:-300}}"
[[ -n "$dir" && -d "$dir" ]] || die "HLS directory not found: ${dir:-<empty>}"
[[ "$max_age" =~ ^[0-9]+$ ]] || die "max age must be an integer number of seconds"

playlist="$dir/$PLAYLIST_NAME"
declare -A referenced=()
if [[ -f "$playlist" ]]; then
  while IFS= read -r uri; do
    [[ -n "$uri" ]] && referenced["$uri"]=1
  done < <(hls_referenced_segments "$playlist")
fi

now="$(date +%s)"
deleted=0
kept=0
shopt -s nullglob
for file in "$dir/${SEGMENT_PREFIX}"*.ts "$dir/${SEGMENT_PREFIX}"*.tmp; do
  [[ -f "$file" ]] || continue
  base="$(basename "$file")"
  if [[ -n "${referenced[$base]:-}" ]]; then
    kept=$((kept + 1))
    continue
  fi
  mtime="$(file_mtime "$file")"
  age=$((now - mtime))
  if (( age >= max_age )); then
    rm -f -- "$file"
    deleted=$((deleted + 1))
    log "removed expired segment: $base (age ${age}s)"
  else
    kept=$((kept + 1))
  fi
done
printf 'cleanup complete: removed=%s kept=%s dir=%s\n' "$deleted" "$kept" "$dir"
