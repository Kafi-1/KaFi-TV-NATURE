# Deployment Guide

## Target URL and what this repo does not provide

Configured target:

```
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

This repository produces the HLS files and can publish them to any host you
control via SSH/rsync. It does **not** create or manage:

- the DNS record / TLS certificate for `cnd.kafi-tv.xyz.ci`,
- the web server or CDN that serves `/nature/` over HTTPS,
- the SSH account, key, or remote directory used for publishing.

All of that is external infrastructure you must set up once. Nothing in the
pipeline assumes a specific VPS provider, Cloudflare, or any particular
hosting service.

## Host requirements for the target

Any static HTTPS origin works, as long as it:

- serves `/nature/index.m3u8` and `/nature/seg_*.ts` over HTTPS with
  `Access-Control-Allow-Origin: *` (needed for browser-based players),
- returns correct content types (`application/vnd.apple.mpegurl` for `.m3u8`,
  `video/mp2t` for `.ts`) and sensible `Cache-Control` for playlists
  (no-cache / short max-age) and segments (immutable / long max-age),
- completes the atomic same-directory rename (`mv index.m3u8.upload index.m3u8`)
  performed by `publish.sh` within one filesystem (normal POSIX host or
  object-storage mount is fine).

Example nginx location (on your own server):

```nginx
location = /nature/index.m3u8 {
    root /srv/www/cnd;
    add_header Cache-Control "no-cache";
    add_header Access-Control-Allow-Origin "*";
    types { application/vnd.apple.mpegurl m3u8; }
}
location ~ ^/nature/seg_[0-9]+\.ts$ {
    root /srv/www/cnd;
    add_header Cache-Control "public, max-age=86400, immutable";
    add_header Access-Control-Allow-Origin "*";
}
```

Note: `publish.sh` writes into `DEPLOY_PATH`, so with the example above
`DEPLOY_PATH=/srv/www/cnd/nature` maps to `https://<host>/nature/index.m3u8`.

## GitHub configuration

Add these under **Settings → Secrets and variables → Actions**.

| Name | Type | Required | Purpose |
| --- | --- | --- | --- |
| `SOURCE_URL` | Secret | yes (for `HLS Run`) | Authorized HLS source URL. Never hardcoded, never logged. |
| `DEPLOY_HOST` | Secret | deploy only | SSH host of your static origin |
| `DEPLOY_USER` | Secret | deploy only | SSH user allowed to write `DEPLOY_PATH` |
| `DEPLOY_PATH` | Secret | deploy only | Absolute remote directory for `index.m3u8` + segments |
| `DEPLOY_SSH_KEY` | Secret | deploy only | Private key for `DEPLOY_USER` (use a dedicated, write-limited key) |
| `DEPLOY_PORT` | Variable | no (default 22) | SSH port |
| `PUBLIC_URL` | Variable | recommended | `https://cnd.kafi-tv.xyz.ci/nature/index.m3u8`; verified after publish |

The key's host key is accepted on first use (`StrictHostKeyChecking=accept-new`);
for production hardening, pre-seed `known_hosts` on the runner or extend
`publish.sh` with a pinned known-hosts file.

Never put credentials in `config/channel.env` in the repository; that file is
gitignored. `config/channel.env.example` contains no secrets.

## Workflows

### 1. `CI` (`.github/workflows/ci.yml`)

Runs on push/PR/manual. Installs ffmpeg, checks the environment, verifies
watermark assets, runs unit tests, the synthetic branding test and the
local HLS integration test. No secrets needed, no external streams touched.

### 2. `HLS Run (bounded)` (`.github/workflows/hls-run.yml`)

Manual dispatch. Inputs:

- `duration_minutes` (1–60, default 5) — the run stops at this duration.
- `deploy` (boolean, default false) — publish the artifact after validation.

Steps: install ffmpeg, validate config and that `SOURCE_URL` secret exists,
run `scripts/run_channel.sh` bounded to `duration_minutes * 60` seconds,
validate the HLS directory, upload the `hls-output` artifact (retained 3 days),
and optionally call `scripts/publish.sh`.

**Important:** this is a bounded batch run, not 24/7 streaming. See
[limitations.md](limitations.md).

### 3. `Deploy HLS Artifact` (`.github/workflows/deploy.yml`)

Manual dispatch with `run_id` of a previous `HLS Run (bounded)` run. Downloads
that run's `hls-output` artifact, validates it, and publishes it via
`scripts/publish.sh`. Use this to re-publish a validated artifact without
regenerating, or to keep generation and publishing as separate approvals.

### 4. `Error Report` (`.github/workflows/error-report.yml`)

Triggered by `workflow_run: completed` for CI, HLS Run and Deploy. On failure,
opens a GitHub issue (or comments on the existing open issue for that run)
with a link to the failed run. It does not include logs or secrets and cannot
trigger itself.

## Publishing an artifact: step by step

1. Run **HLS Run (bounded)** with a safe `duration_minutes` (start with 1–5).
2. Inspect the `hls-output` artifact: `index.m3u8`, `seg_*.ts`.
3. Run **Deploy HLS Artifact** with that run's numeric ID (visible in the run
   URL), or dispatch **HLS Run** with `deploy: true` next time.
4. `publish.sh` uploads segments first, then atomically swaps `index.m3u8`,
   then (if `PUBLIC_URL` is set) verifies the public playlist responds with
   `#EXTM3U`.

Local equivalent:

```bash
export CONFIG_FILE=none
export DEPLOY_HOST=your-host.example
export DEPLOY_USER=deploy
export DEPLOY_PATH=/srv/www/cnd/nature
export PUBLIC_URL=https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
# Either load your key into ssh-agent (recommended) or point at a key file:
# export DEPLOY_IDENTITY_FILE="$HOME/.ssh/kafi_deploy_key"
bash scripts/publish.sh out/nature
```

## Continuous operation (not on GitHub Actions)

For uninterrupted output, run `scripts/run_channel.sh` on a persistent compute
host you control (a small VM, a home server, or a container platform). The
repo makes no assumption about which — it only needs bash, ffmpeg with
libx264, ffprobe and node (node only for watermark regeneration and tests).

With `MAX_RUN_SECONDS=0` the supervisor reconnects forever and validates on
SIGTERM. Example systemd unit template (adjust paths/user):

```ini
[Unit]
Description=KaFi TV NATURE HLS branding
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=/opt/kafi-tv-nature
EnvironmentFile=/etc/kafi-tv-nature/channel.env
ExecStart=/usr/bin/bash scripts/run_channel.sh
Restart=always
RestartSec=10
KillSignal=SIGTERM

[Install]
WantedBy=multi-user.target
```

For publishing continuously, either point the output directory directly at
the web root (same filesystem) or run a periodic publish loop that calls
`scripts/publish.sh` only when `validate_hls.sh` succeeds. Keep the public
host serving the same directory that `run_channel.sh` writes to if possible,
which removes the publish hop entirely.

## Replacing the hosting provider

`PUBLISH_METHOD` is validated in `scripts/publish.sh` (currently `rsync`).
To use a different provider (object storage CLI, another sync tool), add a
new method branch there that preserves the ordering guarantee: new segments
first, playlist last as an atomic replace. The generation, validation,
cleanup and workflow layers do not change.
