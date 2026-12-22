#!/usr/bin/env bash
# Snapshot deployment interface for a finished HLS directory. This publishes
# one static snapshot, not a continuous live channel (the live channel is
# served directly by a persistent host running scripts/run_channel.sh).
#
# Default provider is rsync-over-SSH to any host you control (the provider is
# replaceable; nothing here assumes a specific VPS or CDN). Segments are
# uploaded first; the playlist is uploaded to a temp name and atomically
# renamed, so viewers never see a playlist referencing missing segments.
#
# Required env: DEPLOY_HOST DEPLOY_USER DEPLOY_PATH (absolute remote directory)
# Optional env: DEPLOY_PORT DEPLOY_IDENTITY_FILE PUBLIC_URL (playlist URL to verify)
#               DRY_RUN=1 prints the plan without touching the remote.
# Usage: scripts/publish.sh [hls_dir]
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

load_config
dir="${1:-$OUTPUT_DIR}"
[[ "$PUBLISH_METHOD" == "rsync" ]] || die "unsupported PUBLISH_METHOD: $PUBLISH_METHOD (supported: rsync)"
[[ -d "$dir" ]] || die "HLS directory not found: $dir"

# Refuse to publish anything that is not internally consistent.
bash "$REPO_ROOT/scripts/validate_hls.sh" "$dir"

playlist="$dir/$PLAYLIST_NAME"
remote="${DEPLOY_USER}@${DEPLOY_HOST}:${DEPLOY_PATH}"
target_playlist_url="${PUBLIC_URL:-${DEPLOY_HOST:+ssh://$DEPLOY_PATH/$PLAYLIST_NAME}}"

if [[ "$DRY_RUN" == "1" ]]; then
  log "DRY_RUN: would upload ${SEGMENT_PREFIX}*.ts from $dir to $remote/"
  log "DRY_RUN: would upload $playlist to $remote/$PLAYLIST_NAME.upload then atomically rename to $PLAYLIST_NAME"
  log "DRY_RUN: would verify ${PUBLIC_URL:-<PUBLIC_URL not set>}"
  printf 'publish dry-run passed\n'
  exit 0
fi

[[ -n "$DEPLOY_HOST" && -n "$DEPLOY_USER" && -n "$DEPLOY_PATH" ]] \
  || die "DEPLOY_HOST, DEPLOY_USER and DEPLOY_PATH are required for publishing"
[[ "$DEPLOY_HOST" =~ ^[A-Za-z0-9._:-]+$ ]] || die "invalid DEPLOY_HOST"
[[ "$DEPLOY_USER" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid DEPLOY_USER"
[[ "$DEPLOY_PORT" =~ ^[0-9]+$ ]] || die "invalid DEPLOY_PORT"
[[ "$DEPLOY_PATH" =~ ^/[A-Za-z0-9._/-]+$ && "$DEPLOY_PATH" != *..* ]] || die "invalid DEPLOY_PATH (absolute path, no spaces or ..)"
if [[ -n "$DEPLOY_IDENTITY_FILE" ]]; then
  [[ -f "$DEPLOY_IDENTITY_FILE" ]] || die "DEPLOY_IDENTITY_FILE not found"
  [[ "$DEPLOY_IDENTITY_FILE" =~ ^[A-Za-z0-9._/~+-]+$ ]] || die "DEPLOY_IDENTITY_FILE path must not contain spaces or shell metacharacters"
fi

need_cmd rsync
need_cmd ssh
need_cmd curl

ssh_cmd="ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=20 -p $DEPLOY_PORT"
if [[ -n "$DEPLOY_IDENTITY_FILE" ]]; then
  ssh_cmd+=" -i $DEPLOY_IDENTITY_FILE -o IdentitiesOnly=yes"
fi

log "ensuring remote directory exists: $DEPLOY_USER@$DEPLOY_HOST:$DEPLOY_PATH"
$ssh_cmd "$DEPLOY_USER@$DEPLOY_HOST" "mkdir -p -- '$DEPLOY_PATH'"

log "uploading segments to $DEPLOY_HOST:$DEPLOY_PATH"
rsync -rt --no-perms --omit-dir-times \
  --include="${SEGMENT_PREFIX}*.ts" --exclude='*' \
  -e "$ssh_cmd" "$dir/" "$DEPLOY_USER@$DEPLOY_HOST:$DEPLOY_PATH/"

log "uploading playlist atomically"
rsync -t --no-perms \
  -e "$ssh_cmd" "$playlist" "$DEPLOY_USER@$DEPLOY_HOST:$DEPLOY_PATH/$PLAYLIST_NAME.upload"
$ssh_cmd "$DEPLOY_USER@$DEPLOY_HOST" \
  "mv -f -- '$DEPLOY_PATH/$PLAYLIST_NAME.upload' '$DEPLOY_PATH/$PLAYLIST_NAME'"

if [[ -n "${PUBLIC_URL:-}" ]]; then
  [[ "$PUBLIC_URL" =~ ^https?://[^[:space:]]+$ ]] || die "invalid PUBLIC_URL"
  verified=0
  for _ in 1 2 3; do
    if curl -fsS --max-time 20 "$PUBLIC_URL" | head -n 1 | grep -q '^#EXTM3U'; then
      verified=1
      break
    fi
    sleep 3
  done
  (( verified == 1 )) || die "published playlist did not verify at PUBLIC_URL"
  log "verified published playlist at PUBLIC_URL"
fi

log "publish complete: $target_playlist_url"
