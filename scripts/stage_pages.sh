#!/usr/bin/env bash
# Stages a validated HLS directory as a static GitHub Pages SNAPSHOT PREVIEW
# (not a live channel — Pages cannot update a playlist continuously):
#   <site_dir>/CNAME                     custom domain
#   <site_dir>/.nojekyll                 skip Jekyll processing
#   <site_dir>/<PAGES_SUBDIR>/index.m3u8 playlist (default PAGES_SUBDIR=preview)
#   <site_dir>/<PAGES_SUBDIR>/seg_*.ts   only segments referenced by the playlist
# The production live path is served by a persistent host, not Pages.
# Usage: scripts/stage_pages.sh <hls_dir> [site_dir]
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

load_config
[[ "$PAGES_SUBDIR" != "nature" ]] || die "PAGES_SUBDIR=nature is reserved for the production live host; use the preview subdir for Pages"

hls_dir="${1:-$OUTPUT_DIR}"
site_dir="${2:-$PAGES_SITE_DIR}"
[[ -d "$hls_dir" ]] || die "HLS directory not found: $hls_dir"
[[ "$PAGES_CUSTOM_DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] \
  || die "invalid PAGES_CUSTOM_DOMAIN: $PAGES_CUSTOM_DOMAIN"
[[ "$PAGES_SUBDIR" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
  || die "invalid PAGES_SUBDIR: $PAGES_SUBDIR"

# Never stage something that would publish an incomplete playlist.
bash "$REPO_ROOT/scripts/validate_hls.sh" "$hls_dir"

case "$site_dir" in
  /*) ;;
  *) site_dir="$REPO_ROOT/$site_dir" ;;
esac
[[ "$site_dir" != "/" && "$site_dir" != "$REPO_ROOT" ]] || die "refusing unsafe site_dir: $site_dir"

rm -rf -- "$site_dir"
mkdir -p -- "$site_dir/$PAGES_SUBDIR"
printf '%s\n' "$PAGES_CUSTOM_DOMAIN" > "$site_dir/CNAME"
: > "$site_dir/.nojekyll"

while IFS= read -r uri; do
  [[ -n "$uri" ]] || continue
  cp -- "$hls_dir/$uri" "$site_dir/$PAGES_SUBDIR/$uri"
done < <(hls_referenced_segments "$hls_dir/$PLAYLIST_NAME")
cp -- "$hls_dir/$PLAYLIST_NAME" "$site_dir/$PAGES_SUBDIR/$PLAYLIST_NAME"

count="$(hls_referenced_segments "$site_dir/$PAGES_SUBDIR/$PLAYLIST_NAME" | grep -c . || true)"
printf 'staged Pages site: %s -> %s (domain=%s, url=https://%s/%s/%s, segments=%s)\n' \
  "$hls_dir" "$site_dir" "$PAGES_CUSTOM_DOMAIN" "$PAGES_CUSTOM_DOMAIN" "$PAGES_SUBDIR" "$PLAYLIST_NAME" "$count"
