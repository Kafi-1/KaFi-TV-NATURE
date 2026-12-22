# Deployment Guide

## Target URL

```
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

Output is published to **GitHub Pages** for the repo
`Kafi-1/KaFi-TV-NATURE` (default branch `main`). The rsync-over-SSH route
remains available as an alternative provider.

### DNS status (checked 2026-12-22)

- `cnd.kafi-tv.xyz.ci` has a `CNAME` record → `kafi-1.github.io.` (TTL 600).
- No CAA record restricts certificate issuance.
- HTTP currently returns GitHub Pages 404 and HTTPS presents a certificate
  without `cnd.kafi-tv.xyz.ci` because the repository Pages site has not been
  enabled/configured yet (`has_pages: false`). DNS itself is done.

## One-time GitHub Pages setup (repository admin, once)

GitHub Pages must be switched to Actions-based deployment with the custom
domain. Either use the web UI or the API:

**Web UI:** Repository → Settings → Pages → Build and deployment →

1. Source: **GitHub Actions**
2. Custom domain: `cnd.kafi-tv.xyz.ci` → **Save**
3. Wait for the DNS check to pass, then enable **Enforce HTTPS**
   (the certificate is provisioned automatically after the domain is set;
   it can take a few minutes and occasionally longer).

**Or with `gh` CLI:**

```bash
# First time (Pages not enabled yet):
gh api -X POST repos/Kafi-1/KaFi-TV-NATURE/pages \
  -f build_type=workflow -f cname=cnd.kafi-tv.xyz.ci
# If Pages already exists, update it instead:
gh api -X PUT repos/Kafi-1/KaFi-TV-NATURE/pages \
  -f build_type=workflow -f cname=cnd.kafi-tv.xyz.ci
```

If GitHub shows a domain-verification challenge, add the TXT record it
displays (host is on `cnd.kafi-tv.xyz.ci`) in the DNS panel for
`kafi-tv.xyz.ci`. The CNAME record shown above is already correct.

The `Deploy HLS Artifact` workflow calls `actions/configure-pages@v5` with
`enablement: true`, which can enable the Actions Pages source on its first
run, but it does **not** set the custom domain — do the setup above once.

## Repository configuration

Settings → Secrets and variables → Actions:

| Name | Type | Required | Purpose |
| --- | --- | --- | --- |
| `SOURCE_URL` | Secret | yes (for `HLS Run`) | Authorized HLS source URL. Never hardcoded or echoed. |
| `PAGES_CUSTOM_DOMAIN` | Variable | no | Defaults to `cnd.kafi-tv.xyz.ci`; written into the staged `CNAME` |
| `DEPLOY_HOST` | Secret | rsync-ssh only | SSH host of your own static origin |
| `DEPLOY_USER` | Secret | rsync-ssh only | SSH user allowed to write `DEPLOY_PATH` |
| `DEPLOY_PATH` | Secret | rsync-ssh only | Absolute remote directory for `index.m3u8` + segments |
| `DEPLOY_SSH_KEY` | Secret | rsync-ssh only | Private key for `DEPLOY_USER` |
| `DEPLOY_PORT` | Variable | no (default 22) | SSH port |
| `PUBLIC_URL` | Variable | no | Playlist URL verified after rsync publish |

Never commit credentials or `config/channel.env` (gitignored).

## Workflows

### 1. `CI` (`.github/workflows/ci.yml`)

Runs on push/PR/manual. Installs ffmpeg, checks environment, verifies
watermark assets, runs unit tests, synthetic branding test and the local HLS
integration test. No secrets and no external streams.

### 2. `HLS Run (bounded)` (`.github/workflows/hls-run.yml`)

Manual dispatch. Inputs: `duration_minutes` (1–60, default 5) and `deploy`
(boolean, default false; rsync-ssh only). It runs
`scripts/run_channel.sh` for `duration_minutes * 60` seconds, validates the
HLS output, and uploads the `hls-output` artifact (retained 3 days). This is
a bounded batch run, not 24/7 streaming.

### 3. `Deploy HLS Artifact` (`.github/workflows/deploy.yml`)

Manual dispatch. Inputs: `run_id` (required) and `method`
(`github-pages` default, or `rsync-ssh`). It downloads that run's
`hls-output` artifact, validates it, and publishes it.

For `github-pages` it runs `scripts/stage_pages.sh`, which builds:

```
_site/CNAME                      -> cnd.kafi-tv.xyz.ci
_site/.nojekyll
_site/nature/index.m3u8          -> https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
_site/nature/seg_*.ts            (only segments referenced by the playlist)
```

Then `actions/configure-pages`, `actions/upload-pages-artifact` and
`actions/deploy-pages` publish it. Nothing is uploaded unless
`scripts/validate_hls.sh` passes first.

### 4. `Error Report` (`.github/workflows/error-report.yml`)

Triggered by `workflow_run: completed` for CI, HLS Run and Deploy. On
`failure` or `timed_out`, opens a GitHub issue (or comments on the existing
open issue) with a link to the failed run. No logs or secrets included; it
cannot trigger itself.

## Publishing the target URL: step by step

1. Complete the one-time Pages setup above.
2. Run **HLS Run (bounded)** (start with 1–5 minutes).
3. Copy the run ID from its URL and run **Deploy HLS Artifact** with
   `method: github-pages` and that `run_id`.
4. Verify:

```bash
curl -fsS https://cnd.kafi-tv.xyz.ci/nature/index.m3u8 | head -n 5
# #EXTM3U ... should now return a valid playlist served over HTTPS
```

Local staging check (no GitHub needed):

```bash
export CONFIG_FILE=none
bash scripts/validate_hls.sh out/nature
bash scripts/stage_pages.sh out/nature _site
find _site -maxdepth 2 -type f | head
```

## GitHub Pages limits you should know

- Pages is **static hosting**. `Deploy HLS Artifact` publishes a snapshot of
  the artifact (playlist + its current window segments). Old snapshots are
  replaced; old files disappear on the next deploy. Pages does not support
  continuous in-place playlist updates.
- Soft limits: 1 GB published site, 100 GB/month bandwidth, ~10 builds per
  hour. Exceeding them may get the site throttled by GitHub. Segments are
  small at default settings, but a 60-minute bounded run at CRF 18 can
  produce a few hundred MB — use short runs for Pages testing and a real
  static host for anything heavy/continuous.
- Pages deployments are not a verified 24/7 streaming solution. For
  continuous output run `scripts/run_channel.sh` on a persistent host you
  control (see below) and serve its output directory directly or via
  `scripts/publish.sh`.

## Alternative: rsync over SSH (own host)

`scripts/publish.sh` (`method: rsync-ssh` / `PUBLISH_METHOD=rsync`) pushes a
finished HLS directory to any POSIX host you control:

1. `mkdir -p` the remote directory (operator-provided absolute path).
2. Upload `seg_*.ts` (new unique names; nothing references them yet).
3. Upload `index.m3u8` as `index.m3u8.upload`, then atomically `mv` it over
   `index.m3u8` on the remote host.
4. Optionally verify `PUBLIC_URL` returns a playlist starting with `#EXTM3U`.

Host requirements: HTTPS static origin serving `/nature/index.m3u8` and
`/nature/seg_*.ts` with `Access-Control-Allow-Origin: *`, correct content
types (`application/vnd.apple.mpegurl`, `video/mp2t`), no-cache for the
playlist and long cache for segments, and same-filesystem rename support.

Example nginx location:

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

With that config set `DEPLOY_PATH=/srv/www/cnd/nature`.

## Continuous operation (not on GitHub Actions)

For uninterrupted output, run `scripts/run_channel.sh` on a persistent compute
host you control (VM, server, container). With `MAX_RUN_SECONDS=0` the
supervisor reconnects forever and validates on SIGTERM. Example systemd unit
(adjust paths/user):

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

Point the output directory at the web root if it is on the same filesystem,
or publish periodically with `scripts/publish.sh` after
`scripts/validate_hls.sh` succeeds.

## Replacing the hosting provider

Generated HLS is provider-neutral. Existing paths:

- `github-pages` via `scripts/stage_pages.sh` + `actions/deploy-pages`.
- `rsync-ssh` via `scripts/publish.sh`.

To add another provider, add a staging/publish script that preserves the
ordering guarantee (new segments first, playlist last, atomic where
supported) and a job in `.github/workflows/deploy.yml`. Generation,
validation, cleanup and tests do not change.
