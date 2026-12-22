# KaFi TV NATURE — HLS Branding Pipeline

Automated FFmpeg branding pipeline for **KaFi TV** channel **NATURE**: it
overlays a clean, text-only "KaFi TV / NATURE" watermark in the top-right
corner of an authorized live HLS source and produces a standards-compliant,
continuously updated live HLS output (`index.m3u8` + MPEG-TS segments).

The target URL for the public live channel is:

```
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

## Live architecture vs. snapshots

A continuous live channel requires a **persistent compute host** running
`scripts/run_channel.sh` with `MAX_RUN_SECONDS=0` under a process supervisor;
the web server serves `OUTPUT_DIR` directly over HTTPS (templates in
`deploy/`). GitHub Actions and GitHub Pages are static/snapshot only, so in
this repository they are used **only for tests and previews**:

- `HLS Test Run (bounded - not live)` — manual bounded test, uploads a
  snapshot artifact.
- `Deploy HLS Snapshot Preview (not live)` — publishes a frozen snapshot
  preview at `/preview/index.m3u8` on Pages (or via rsync). It never writes
  the production `/nature/` path.

See [docs/deployment.md](docs/deployment.md) for host setup (systemd, nginx,
TLS, DNS) and
[docs/actions-live-feasibility.md](docs/actions-live-feasibility.md) for why
Actions cannot host continuous live HLS.

## Repository layout

```
assets/                 watermark.svg + transparent watermark.png (generated, verified in CI)
config/                 channel.env.example (copy to channel.env, gitignored)
deploy/                 systemd unit + nginx vhost templates for the live host
scripts/
  make_watermark.mjs    single-source generator for SVG + PNG watermark
  check_env.sh          verify config, tools, ffmpeg encoders/muxers
  brand_video.sh        one-off clip utility (NOT the live channel)
  brand_test.sh         synthetic branding test (no external source)
  run_channel.sh        continuous HLS supervisor: overlay, HLS muxing, reconnect, continuity
  cleanup.sh            safe removal of expired/unreferenced segments
  validate_hls.sh       playlist + segment integrity validation
  publish.sh            snapshot deploy interface (rsync over SSH)
  stage_pages.sh        stages validated HLS + CNAME for Pages preview only
  lib/common.sh         shared helpers (config, sequence math, validation bits)
tests/
  run_tests.sh          unit tests (no ffmpeg/network needed)
  integration_hls.sh    full pipeline test with a local synthetic HLS source
  static_server.mjs     local test file server
.github/workflows/
  ci.yml                environment setup, ffmpeg install, tests, branding test
  hls-run.yml           HLS Test Run (bounded - not live), workflow_dispatch
  deploy.yml            Deploy HLS Snapshot Preview (not live)
  error-report.yml      opens/updates an issue when a workflow fails
docs/
  architecture.md       pipeline design and failure handling
  deployment.md         live host setup, DNS/TLS, GitHub secrets/variables
  actions-live-feasibility.md  why Actions cannot run the live channel
  limitations.md        honest constraints + legal/source requirements
  operations.md         runbook: local run, live host, troubleshooting
```

## Quick start (local machine with ffmpeg + ffprobe + node)

```bash
# 1. Configure an authorized source
cp config/channel.env.example config/channel.env
$EDITOR config/channel.env     # set SOURCE_URL to a source you may rebrand

# 2. Verify environment and config
bash scripts/check_env.sh

# 3. Branding test on a synthetic clip (offline, proves overlay works)
bash scripts/brand_test.sh

# 4. Run the live channel locally until Ctrl-C (continuous mode)
MAX_RUN_SECONDS=0 bash scripts/run_channel.sh
#    or a bounded test run:
MAX_RUN_SECONDS=60 bash scripts/run_channel.sh
bash scripts/validate_hls.sh out/nature
```

Serve `OUTPUT_DIR` with a web server following the rules in
`deploy/nginx-nature.conf` (no-cache playlist, CORS, correct content types).

## Watermark

`assets/watermark.svg` and `assets/watermark.png` are generated from the same
vector definition by `node scripts/make_watermark.mjs`:

- Text-only: "KaFi TV" with "NATURE" subtitle, no icons or graphics.
- Transparent background, white text, clean rounded geometric typography.
- Regenerate with `node scripts/make_watermark.mjs`; CI fails if committed
  assets drift from the generator (`--check` compares decoded PNG pixels).

## Architecture (short version)

```
authorized live HLS source
        │  ffmpeg (reconnect, rw_timeout)
        ▼
[overlay top-right PNG] ──> libx264 (crf 18, veryfast, keyframes per segment) + audio copy/aac
        │
        ▼
HLS muxer ── atomic playlist writes (temp_file) ──> OUTPUT_DIR/index.m3u8 + seg_*.ts
        │                 ▲ append_list + EXT-X-DISCONTINUITY on reconnect
        │                 └ sequence numbers continue via media sequence + start_number
        ▼
nginx/Caddy serves OUTPUT_DIR directly over HTTPS
        ▼
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

See [docs/architecture.md](docs/architecture.md) for details.

## Limitations and honest constraints

- **GitHub Actions cannot host the continuous live channel.** Workflows are
  bounded and upload snapshots; runners are ephemeral with no public inbound
  endpoint. Continuous output needs a persistent host running
  `scripts/run_channel.sh`. No workflow claims otherwise.
- **The sample stream is third-party.** The Stingray/Naturescape test URL in
  `config/channel.env.example` is provided only as a configured test source;
  do not assume permission to redistribute or modify it. Actual processing
  must use a source you are authorized to use.
- **Live hosting is external infrastructure.** DNS, TLS and the persistent
  host are operations outside this repo. GitHub Pages only serves a preview
  snapshot at `/preview/`, never the production `/nature/` path.
- **Watermark PNG uses a built-in vector font definition.** No external font
  is required on runners; if you need a licensed brand font, replace the
  glyphs or render the SVG with your fonts and update the PNG accordingly.

Full details: [docs/limitations.md](docs/limitations.md).

## Testing

```bash
bash tests/run_tests.sh             # unit tests, no ffmpeg required
bash scripts/brand_test.sh          # needs ffmpeg/ffprobe
bash tests/integration_hls.sh       # needs ffmpeg/ffprobe/node
```

CI runs all three on every push/PR, including continuous-mode playlist
advancement and restart continuity. ffmpeg-dependent tests need ffmpeg
installed locally; they are not skipped silently in CI.

## Deployment

See [docs/deployment.md](docs/deployment.md) for live host setup, GitHub
secrets/variables, and the preview workflows; [docs/operations.md](docs/operations.md)
for the runbook.
