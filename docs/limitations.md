# Limitations and Honest Constraints

## GitHub Actions cannot host the continuous live channel

- Hosted runners are ephemeral and jobs have a hard time limit (6 hours max
  per job; this repo caps `HLS Test Run (bounded - not live)` at 60 minutes
  and `timeout-minutes: 75`).
- Runners have no stable public inbound endpoint, so they cannot act as the
  HLS origin players connect to. A runner's filesystem is discarded when the
  job ends.
- The repository is subject to GitHub Actions usage quotas and billing for
  private repositories, and shared-runner abuse/fair-use policies. Running an
  infinite loop or chaining scheduled jobs to emulate a 24/7 server is not an
  intended use of Actions and is not implemented here.
- GitHub Pages is static file hosting: it cannot keep rewriting `index.m3u8`
  or add segments. A deploy replaces the whole site atomically, and Pages
  soft limits (1 GB site, 100 GB/month bandwidth, ~10 builds/hour) are far
  below a live playlist cadence (a new playlist every ~4s = ~900/hour).
- Therefore the Actions workflows are explicitly named **not live**:
  `HLS Test Run (bounded - not live)` runs a bounded test and uploads a
  static artifact; `Deploy HLS Snapshot Preview (not live)` publishes a
  frozen snapshot preview under `/preview/` on Pages (or via rsync).
- Continuous output requires a persistent compute host (VM, server, container,
  home server...) running `scripts/run_channel.sh` with
  `MAX_RUN_SECONDS=0` under a supervisor, with `OUTPUT_DIR` served directly
  over HTTPS. That host is external infrastructure not provisioned by this
  repo. See [deployment.md](deployment.md) and
  [actions-live-feasibility.md](actions-live-feasibility.md).

## Source stream rights and legality

- The configured example source
  `https://lotus.stingray.com/manifest/naturescape-a003-montreal/samsungtvplus/master.m3u8`
  is a third-party stream. It is included only as an example/test
  configuration. **Do not assume permission to redistribute, rebrand, or
  modify it.** You are responsible for using a source you are authorized to
  process.
- All workflow runs and the integration/branding tests use **locally
  generated synthetic sources** (ffmpeg `lavfi` testsrc2/color/sine) or a
  local HTTP server serving a synthetic HLS stream; they never touch the
  third-party URL.
- Before any real run, set `SOURCE_URL` to a source you are authorized to
  process and redistribute, and comply with the source provider's terms.

## Deployment target

- `https://cnd.kafi-tv.xyz.ci/nature/index.m3u8` is the configured target for
  the continuous live channel. It requires:
  1. a persistent host running `scripts/run_channel.sh` (`MAX_RUN_SECONDS=0`),
  2. a web server serving `OUTPUT_DIR` at `/nature/` over HTTPS with no-cache
     playlists, CORS and correct content types (templates in `deploy/`),
  3. DNS for `cnd.kafi-tv.xyz.ci` pointing at that host instead of
     `kafi-1.github.io`, and a TLS certificate for the domain.
- Those host/DNS/TLS steps are external operations outside this repo's
  control. Until they are done, the production URL is not served by this
  repository's CI, and the workflows never claim otherwise.
- The GitHub Pages site (if enabled) serves a preview snapshot at
  `/preview/index.m3u8` only. `stage_pages.sh` refuses `PAGES_SUBDIR=nature`,
  so Pages never serves a frozen playlist at the production path.
- No Cloudflare dependency and no VPS assumption: generation only needs a
  writable directory and a process supervisor; any static web server that
  implements the serving rules works.

## Watermark/typography

- Watermark assets are produced by a self-contained vector stroke font in
  `scripts/make_watermark.mjs` (text-only, no icons). This avoids installing
  fonts or SVG rasterizers on CI runners and keeps SVG/PNG pixel-identical in
  shape, but it is a custom geometric typeface, not a licensed brand font.
  If brand guidelines require a specific typeface, swap in licensed font
  rendering (e.g. librsvg + the font in a controlled build image) and update
  both assets together.
- Overlay size/position are fixed by `OVERLAY_WIDTH` and `OVERLAY_MARGIN`
  (top-right). On very small source resolutions a 300px watermark can be
  large; lower `OVERLAY_WIDTH` in config.
- The watermark is static (no per-frame animation or timestamp).

## HLS behavior

- Output is live-style HLS (`omit_endlist`, sliding window of
  `HLS_LIST_SIZE` segments). It is not a VOD package and has no
  `#EXT-X-ENDLIST`.
- On reconnect, ffmpeg appends with `#EXT-X-DISCONTINUITY`. Players will see
  a timeline discontinuity (expected for a source restart); the old segments
  slide out of the window. Audio is copied by default, so source audio codec
  must be compatible with MPEG-TS (AAC); use `AUDIO_MODE=aac` otherwise.
- Sequence numbers are preserved via `-start_number` derived from the
  existing playlist. If the output directory is wiped externally between
  runs, numbering restarts from 0 (a fresh stream).
- `temp_file` makes playlist/segment writes atomic on the local filesystem.
  Cross-host snapshot delivery atomicity depends on `publish.sh`'s upload
  order (segments first, playlist last via atomic rename). If a remote
  filesystem does not support atomic same-directory rename, that guarantee
  does not hold. `publish.sh` never deletes old remote segments.
- Initial startup latency: an HLS player needs a couple of segments before
  playback begins, and the playlist appears once ffmpeg emits its first
  segments. Source-side input buffering (low-latency sources) can add a few
  seconds of glass-to-glass delay.

## Security

- No credentials are stored in the repository. Secrets are supplied through
  GitHub Secrets or environment variables; `config/channel.env` is gitignored.
- Source URLs are passed through environment variables and never echoed by
  the scripts; GitHub masks secret values in logs. On the live host, keep
  `/etc/kafi-tv-nature/channel.env` mode 600 and restrict journal access,
  since ffmpeg may print input URLs on errors.
- SSH keys are written only inside deploy steps and removed in an `always()`
  step. Use a dedicated key restricted to the publish directory and host.
- GitHub Actions are pinned to major action versions (`@v4`, `@v7`). For
  stricter supply-chain hardening, pin them to full commit SHAs.

## Not implemented (on purpose / future work)

- No GitHub Actions scheduled/infinite live loop (not viable, see
  [actions-live-feasibility.md](actions-live-feasibility.md)).
- No VOD/archive packaging, no multi-bitrate ladder (single source quality is
  re-encoded at CRF 18; no ABR renditions are generated).
- No built-in CDN cache purging, no health-check daemon, no metrics exporter.
- No automated host provisioning, TLS issuance, or DNS changes — the
  `deploy/` files are templates to install on a host you control.
- No automatic retry of failed snapshot deploys beyond re-running the
  workflow.
