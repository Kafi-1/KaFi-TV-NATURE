#!/usr/bin/env bash
# Validates an HLS output directory before it is published or deployed.
# Usage: scripts/validate_hls.sh <hls_dir>
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

dir="${1:-${OUTPUT_DIR:-}}"
[[ -n "$dir" ]] || die "usage: validate_hls.sh <hls_dir>"
[[ -d "$dir" ]] || die "HLS directory not found: $dir"

playlist="$dir/$PLAYLIST_NAME"
[[ -f "$playlist" && -s "$playlist" ]] || die "playlist missing or empty: $playlist"

# During a live run the writer atomically replaces the playlist; read one
# snapshot copy so every check sees the same generation of the file.
view="$(mktemp "${TMPDIR:-/tmp}/kafi-validate.XXXXXX")"
trap 'rm -f -- "$view"' EXIT
cp -- "$playlist" "$view" || die "failed to read playlist: $playlist"

first_line="$(head -n 1 "$view" | tr -d '\r')"
[[ "$first_line" == "#EXTM3U" ]] || die "playlist does not start with #EXTM3U"

grep -q '^#EXT-X-TARGETDURATION:' "$view" || die "missing #EXT-X-TARGETDURATION"
grep -q '^#EXT-X-MEDIA-SEQUENCE:' "$view" || die "missing #EXT-X-MEDIA-SEQUENCE"

media_seq="$(sed -n 's/^#EXT-X-MEDIA-SEQUENCE:\([0-9][0-9]*\).*/\1/p' "$view" | head -n 1)"
extinf_count="$(grep -c '^#EXTINF:' "$view" || true)"
uri_count="$(grep -v '^#' "$view" | sed '/^[[:space:]]*$/d' | wc -l | tr -d ' ')"
(( extinf_count > 0 )) || die "playlist has no segments"
(( extinf_count == uri_count )) || die "EXTINF count ($extinf_count) does not match segment URI count ($uri_count)"

index=0
while IFS= read -r uri; do
  uri="${uri%$'\r'}"
  [[ -n "$uri" ]] || continue
  [[ "$uri" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "unsafe or non-relative segment URI: $uri"
  [[ "$uri" != *.tmp ]] || die "playlist references a temporary file: $uri"
  file="$dir/$uri"
  [[ -f "$file" && -s "$file" ]] || die "referenced segment missing or empty: $uri"
  if [[ "$uri" =~ ^${SEGMENT_PREFIX}([0-9]+)\.ts$ ]]; then
    seq=$((10#$media_seq + index))
    expected="$(printf '%s%06d.ts' "$SEGMENT_PREFIX" "$seq")"
    [[ "$uri" == "$expected" ]] || die "sequence gap: expected $expected at position $index, found $uri"
  fi
  index=$((index + 1))
done < <(grep -v '^#' "$view" || true)

printf 'valid HLS: %s (%s segments, media sequence %s..%s)\n' \
  "$playlist" "$extinf_count" "$media_seq" "$((media_seq + extinf_count - 1))"
