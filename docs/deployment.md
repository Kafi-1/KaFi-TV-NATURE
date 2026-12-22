# Deployment Guide

## Target URL

```
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

This URL is the **continuous live channel**. Serving it requires a persistent
compute host that runs the branding pipeline non-stop and an HTTPS web server
that serves its output directory.

GitHub Pages is static snapshot hosting and **cannot** serve a continuously
updated live playlist. The GitHub Pages path in this repo is a snapshot
**preview** under `/preview/` only, and `stage_pages.sh` refuses to stage into
the production `/nature/` path.

## Production architecture

```
authorized live source (HLS)
        │  ffmpeg (continuous, reconnect on glitches, rw_timeout)
        ▼
[KaFi TV NATURE watermark overlay]  libx264 + original audio
        │  HLS muxer, temp_file atomic writes, sliding window
        ▼
OUTPUT_DIR on the persistent host (e.g. /srv/www/cnd/nature)
   index.m3u8 + seg_NNNNNN.ts   (playlist updated every SEGMENT_DURATION)
        │  served directly by nginx/Caddy over HTTPS (no copy step)
        ▼
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

- One process writes; the web server reads the same directory. `temp_file`
  makes ffmpeg write each segment and the playlist under a temp name and
  rename them when complete, so readers never see a partial file.
- Playlist caching must be disabled; segments may be cached.
- CORS `Access-Control-Allow-Origin: *` is required for browser web players.

## Persistent host requirements

Any always-on host you control works (cloud VM, dedicated server, container
host, Raspberry Pi/home server with a public route). No specific VPS provider,
CDN or Cloudflare dependency is assumed.

- `bash` 4+, `ffmpeg`/`ffprobe` with `libx264` and the `hls` muxer, optional
  `node` 18+ only if regenerating watermark assets
- a process supervisor (systemd unit template in `deploy/kafi-tv-nature.service`)
- an HTTPS static web server (nginx example in `deploy/nginx-nature.conf`)
- a TLS certificate for `cnd.kafi-tv.xyz.ci` (e.g. Let's Encrypt/certbot, or
  your own reverse proxy/TLS terminator)
- DNS control: `cnd.kafi-tv.xyz.ci` must point at this host (A/AAAA or CNAME)
  instead of `kafi-1.github.io`
- an authorized `SOURCE_URL` (see [limitations.md](limitations.md))

### Step-by-step

```bash
# 1. On the persistent host
sudo useradd --system --create-home --shell /usr/sbin/nologin kafitv
sudo mkdir -p /opt/kafi-tv-nature /etc/kafi-tv-nature /srv/www/cnd/nature
sudo chown -R kafitv:kafitv /srv/www/cnd/nature
git clone https://github.com/Kafi-1/KaFi-TV-NATURE.git /opt/kafi-tv-nature

# 2. Configure (never commit channel.env)
sudo -u kafitv cp /opt/kafi-tv-nature/config/channel.env.example \
  /etc/kafi-tv-nature/channel.env
# edit /etc/kafi-tv-nature/channel.env:
#   SOURCE_URL=<authorized source>
#   OUTPUT_DIR=/srv/www/cnd/nature
#   MAX_RUN_SECONDS=0            # continuous live mode
#   PUBLIC_URL=https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
sudo chmod 600 /etc/kafi-tv-nature/channel.env

# 3. Verify the host is ready
sudo -u kafitv env CONFIG_FILE=/etc/kafi-tv-nature/channel.env \
  bash /opt/kafi-tv-nature/scripts/check_env.sh

# 4. Install the service (template in deploy/kafi-tv-nature.service)
sudo cp /opt/kafi-tv-nature/deploy/kafi-tv-nature.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now kafi-tv-nature
journalctl -u kafi-tv-nature -f

# 5. Web server + TLS (template in deploy/nginx-nature.conf)
sudo cp /opt/kafi-tv-nature/deploy/nginx-nature.conf /etc/nginx/conf.d/nature.conf
# adjust certificate paths / server_name, then:
sudo nginx -t && sudo systemctl reload nginx
# request/renew TLS with your tool of choice (e.g. certbot --nginx)

# 6. Point DNS at this host: replace the CNAME to kafi-1.github.io with an
#    A/AAAA record (or a CNAME) for cnd.kafi-tv.xyz.ci, then wait for TTL.
```

### Acceptance verification

Run these against the public URL after DNS/TLS are live:

```bash
# Playlist must advance on every reload (MEDIA-SEQUENCE increases).
for i in 1 2 3 4 5; do
  curl -fsS https://cnd.kafi-tv.xyz.ci/nature/index.m3u8 \
    | sed -n 's/^#EXT-X-MEDIA-SEQUENCE:/media-sequence=/p'
  sleep 4
done

# Every referenced segment must be downloadable as MPEG-TS with CORS.
curl -fsS https://cnd.kafi-tv.xyz.ci/nature/index.m3u8 -o /tmp/live.m3u8
seg=$(grep -v '^#' /tmp/live.m3u8 | head -n1)
curl -sI "https://cnd.kafi-tv.xyz.ci/nature/$seg" | grep -iE 'HTTP/|content-type|access-control'

# The playlist must stay live (no ENDLIST) and validate locally.
grep -q '^#EXT-X-ENDLIST' /tmp/live.m3u8 && echo "ERROR: ENDLIST present" || echo "live playlist OK"
```

Acceptance criteria for the channel:

- `MEDIA-SEQUENCE` increases and new segment filenames appear while running
- playback continues past the initial `HLS_LIST_SIZE` window
- the KaFi TV NATURE watermark is visible in the top-right of frames
  (`bash scripts/brand_test.sh` proves overlay visibility on a synthetic clip;
  inspect a live segment with `ffplay`/`ffmpeg -i <segment>` to confirm)
- killing/restarting the source (or the service) reconnects and the playlist
  continues with a sequence number after the previous last and an
  `#EXT-X-DISCONTINUITY` mark
- `systemctl status kafi-tv-nature` stays active; `journalctl` shows
  reconnects/backoff rather than a permanent exit

## Repository configuration (GitHub secrets/variables)

These are used by the CI/test/preview workflows, not by the live host (the
host reads `/etc/kafi-tv-nature/channel.env`).

Settings → Secrets and variables → Actions:

| Name | Type | Required | Purpose |
| --- | --- | --- | --- |
| `SOURCE_URL` | Secret | yes (for HLS Test Run) | Authorized HLS source URL used by the bounded test run. Never hardcoded or echoed. |
| `PAGES_CUSTOM_DOMAIN` | Variable | no | Defaults to `cnd.kafi-tv.xyz.ci`; written into the staged preview `CNAME` |
| `DEPLOY_HOST` | Secret | rsync preview only | SSH host for snapshot previews |
| `DEPLOY_USER` | Secret | rsync preview only | SSH user allowed to write `DEPLOY_PATH` |
| `DEPLOY_PATH` | Secret | rsync preview only | Absolute remote directory for a snapshot preview |
| `DEPLOY_SSH_KEY` | Secret | rsync preview only | Private key for `DEPLOY_USER` |
| `DEPLOY_PORT` | Variable | no (default 22) | SSH port |
| `PUBLIC_URL` | Variable | no | Playlist URL verified after an rsync snapshot preview |

Never commit credentials or `config/channel.env` (gitignored).

## GitHub Actions workflows (tests and previews only)

### 1. `CI` (`.github/workflows/ci.yml`)

Runs on push/PR/manual. Installs ffmpeg, checks environment, verifies
watermark assets, runs unit tests, the synthetic branding test and the local
HLS integration test (including continuous-mode playlist advancement and
restart continuity). No secrets and no external streams.

### 2. `HLS Test Run (bounded - not live)` (`.github/workflows/hls-run.yml`)

Manual dispatch. Input: `duration_minutes` (1–60, default 5). Runs
`scripts/run_channel.sh` for that bounded duration, validates the HLS output,
and uploads the `hls-output` artifact (retained 3 days). This is a **static
snapshot test**, not a live channel; it cannot be made continuous on Actions
(see [actions-live-feasibility.md](actions-live-feasibility.md)).

### 3. `Deploy HLS Snapshot Preview (not live)` (`.github/workflows/deploy.yml`)

Manual dispatch. Inputs: `run_id` (required) and `method` (`github-pages`
default, or `rsync-ssh`). Downloads that run's `hls-output` artifact, validates
it, and publishes a **snapshot preview**:

- `github-pages` stages `CNAME`, `.nojekyll` and `/preview/index.m3u8` +
  referenced segments (`PAGES_SUBDIR=preview`). The production `/nature/` path
  is never written by Pages.
- `rsync-ssh` uploads a snapshot via `scripts/publish.sh`. Do not point it at
  the live web root.

A Pages preview is reachable at
`https://cnd.kafi-tv.xyz.ci/preview/index.m3u8` (while DNS still points to
GitHub Pages) and is a frozen snapshot: it will not advance. It exists only to
inspect the pipeline output without a host; it is not the channel.

### 4. `Error Report` (`.github/workflows/error-report.yml`)

Triggered by `workflow_run: completed` for CI, HLS Test Run and Deploy
Snapshot Preview. On `failure` or `timed_out`, opens/updates a GitHub issue
with a link to the failed run. No logs or secrets included.

## GitHub Pages setup (preview only; optional)

The DNS CNAME `cnd.kafi-tv.xyz.ci → kafi-1.github.io` currently points at
GitHub Pages. Pages is enabled with Actions source, custom domain and HTTPS
(`https://cnd.kafi-tv.xyz.ci/preview/index.m3u8`). When the live host is
ready, replace that DNS record with the host's address; the Pages preview
remains optional and out of the production path.

Pages soft limits: 1 GB published site, 100 GB/month bandwidth, ~10 builds per
hour. Pages deploys replace the previous snapshot atomically.

Local staging check:

```bash
export CONFIG_FILE=none
bash scripts/validate_hls.sh out/nature
bash scripts/stage_pages.sh out/nature _site
find _site -maxdepth 2 -type f | head
```

## Alternative: snapshot publish via rsync over SSH

`scripts/publish.sh` pushes a finished HLS directory to any POSIX host:
segments first (new unique names), then `index.m3u8` uploaded as
`index.m3u8.upload` and atomically renamed. It is suitable for one-shot
snapshots/previews. **It is not a continuous live publisher**: for the live
channel, run `scripts/run_channel.sh` on the host that serves the files and
point the web root at `OUTPUT_DIR` (the architecture above).

## Replacing the hosting provider

Generation and validation are provider-neutral. The live contract is only:

1. a persistent host runs `scripts/run_channel.sh` with `MAX_RUN_SECONDS=0`,
2. `OUTPUT_DIR` is served at `/nature/` over HTTPS with no-cache playlists,
   CORS and correct content types.

Any web server, container platform, reverse proxy or object-storage sync that
preserves atomic segment/playlist visibility satisfies this contract. The
GitHub Pages snapshot preview and rsync snapshot interface remain available as
separate, clearly-labeled preview paths.

## Continuous operation on the host (systemd)

`deploy/kafi-tv-nature.service` runs the supervisor with
`MAX_RUN_SECONDS=0`, restarts on failure (`Restart=always`, `RestartSec=10`)
and stops with SIGTERM (the supervisor then stops ffmpeg and validates the
playlist). Use `journalctl -u kafi-tv-nature -f` for logs. A container
restart policy is an equivalent supervisor; no systemd dependency is required
in the pipeline itself.
