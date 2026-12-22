# KaFi TV NATURE — HLS Branding Pipeline

Automated FFmpeg branding pipeline for **KaFi TV** channel **NATURE**: it
overlays a clean, text-only "KaFi TV / NATURE" watermark in the top-right
corner of an authorized HLS source and produces a standards-compliant HLS
output (`index.m3u8` + MPEG-TS segments).

The target URL for the public deployment is:

```
https://cnd.kafi-tv.xyz.ci/nature/index.m3u8
```

The domain's DNS CNAME already points `cnd.kafi-tv.xyz.ci` → `kafi-1.github.io`.
The `Deploy HLS Artifact` workflow stages and publishes the HLS output to
GitHub Pages (`method: github-pages`, default). The repository Pages site
must be enabled once with custom domain `cnd.kafi-tv.xyz.ci` (see
[docs/deployment.md](docs/deployment.md)). An rsync-over-SSH publish path is
also included as an alternative provider.

## Repository layout

```
assets/                 watermark.svg + transparent watermark.png (generated, verified in CI)
config/                 channel.env.example (copy to channel.env, gitignored)
scripts/
  make_watermark.mjs    single-source generator for SVG + PNG watermark
  check_env.sh          verify config, tools, ffmpeg encoders/muxers
  brand_video.sh        brand one file/stream to MP4 (single-pass)
  brand_test.sh         synthetic branding test (no external source)
  run_channel.sh        HLS supervisor: overlay, HLS muxing, reconnect, continuity
  cleanup.sh            safe removal of expired/unreferenced segments
  validate_hls.sh       playlist + segment integrity validation
  publish.sh            provider-neutral deployment interface (rsync over SSH)
  stage_pages.sh        stages validated HLS + CNAME for GitHub Pages
  lib/common.sh         shared helpers (config, sequence math, validation bits)
tests/
  run_tests.sh          unit tests (no ffmpeg/network needed)
  integration_hls.sh    full pipeline test with a local synthetic HLS source
  static_server.mjs     local test file server
.github/workflows/
  ci.yml                environment setup, ffmpeg install, tests, branding test
  hls-run.yml           bounded manual HLS generation run (workflow_dispatch)
  deploy.yml            deployment interface (github-pages or rsync-ssh)
  error-report.yml      opens/updates an issue when a workflow fails
docs/
  architecture.md       pipeline design and failure handling
  deployment.md         hosting options, target setup, publish workflow
  limitations.md        what GitHub Actions cannot do + legal/source constraints
  operations.md         runbook: local run, CI run, troubleshooting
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

# 4. Generate HLS for a bounded window (e.g. 60 seconds)
MAX_RUN_SECONDS=60 bash scripts/run_channel.sh
bash scripts/validate_hls.sh out/nature

# 5. Publish (requires SSH access to your own host)
DRY_RUN=1 bash scripts/publish.sh out/nature
bash scripts/publish.sh out/nature
```

Run without `MAX_RUN_SECONDS` (or set `MAX_RUN_SECONDS=0`) for continuous
operation under a real process supervisor such as systemd or a container
restart policy.

## Watermark

`assets/watermark.svg` and `assets/watermark.png` are generated from the same
vector definition by `node scripts/make_watermark.mjs`:

- Text-only: "KaFi TV" with "NATURE" subtitle, no icons or graphics.
- Transparent background, white text, clean rounded geometric typography.
- Regenerate with `node scripts/make_watermark.mjs`; CI fails if committed
  assets drift from the generator (`--check`).

## Architecture (short version)

```
authorized HLS source
        │  ffmpeg (reconnect, rw_timeout)
        ▼
[overlay top-right PNG] ──> libx264 (crf 18, veryfast, keyframes per segment) + audio copy/aac
        │
        ▼
HLS muxer ── atomic playlist writes (temp_file) ──> out/nature/index.m3u8 + seg_*.ts
        │                 ▲ append_list + EXT-X-DISCONTINUITY on reconnect
        │                 └ sequence numbers continue via media sequence + start_number
        ▼
validate_hls.sh ──> publish.sh (segments first, playlist last via atomic rename)
```

See [docs/architecture.md](docs/architecture.md) for details.

## Limitations and honest constraints

- **GitHub Actions is not a 24/7 streaming host.** Workflows are bounded to a
  few minutes by default and are subject to job time limits and usage quotas.
  Continuous output needs a persistent compute host running `scripts/run_channel.sh`
  under a supervisor. No workflow claims otherwise.
- **The sample stream is third-party.** The Stingray/Naturescape test URL in
  `config/channel.env.example` is provided only as a configured test source;
  do not assume permission to redistribute or modify it. Actual processing
  must use a source you are authorized to use.
- **Deployment target is external infrastructure.** DNS CNAME for
  `cnd.kafi-tv.xyz.ci` exists, but enabling the GitHub Pages site, setting
  its custom domain/HTTPS, and SSH credentials (for the alternative rsync
  method) are repository/account operations this repo cannot perform by
  itself. GitHub Pages also publishes snapshots per deploy (soft limits:
  1 GB site, 100 GB/month bandwidth, ~10 builds/hour), so it is suitable for
  short/bounded publishes, not continuous 24/7 streaming.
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

CI runs all three on every push/PR. ffmpeg-dependent tests need ffmpeg
installed locally; they are not skipped silently in CI.

## Deployment

See [docs/deployment.md](docs/deployment.md) for host requirements, GitHub
secrets/variables, and the publish workflow; [docs/operations.md](docs/operations.md)
for the runbook.
