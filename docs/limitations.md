# Limitations and Honest Constraints

## GitHub Actions is not a 24/7 streaming platform

- Hosted runners are ephemeral and jobs have a hard time limit (6 hours max
  per job; this repo caps `HLS Run` at 60 minutes and `timeout-minutes: 75`).
- The repository is subject to GitHub Actions usage quotas and billing for
  private repositories, and shared-runner abuse/fair-use policies. Running a
  continuous live transcode there would be both unreliable (jobs get
  cancelled/requeued, runners are not reachable as stable origins) and against
  the intended use of the service.
- Therefore `HLS Run (bounded)` is a **bounded batch job** for testing and
  short generations. It does not claim uninterrupted 24/7 streaming.
- Continuous output requires a persistent compute host (VM, server, container)
  running `scripts/run_channel.sh` under a supervisor. That host is external
  infrastructure not provisioned by this repo. See `docs/deployment.md`.
- Continuous publishing from GitHub Actions is intentionally not attempted
  (a cron-based publish loop would race and is bounded by quota).

## Source stream rights and legality

- The configured test source
  `https://lotus.stingray.com/manifest/naturescape-a003-montreal/samsungtvplus/master.m3u8`
  is a third-party stream. It is included only as an example/test
  configuration. **Do not assume permission to redistribute, rebrand, or
  modify it.**
- All workflow runs and the integration/branding tests use **locally
  generated synthetic sources** (ffmpeg `lavfi` testsrc2/color/sine) or a
  local HTTP server serving a synthetic HLS stream; they never touch the
  third-party URL.
- Before any real run, set `SOURCE_URL` to a source you are authorized to
  process and redistribute. You are responsible for those rights and for
  compliance with the source provider's terms.

## Deployment target

- `https://cnd.kafi-tv.xyz.ci/nature/index.m3u8` is the configured target.
  DNS already has `cnd.kafi-tv.xyz.ci CNAME kafi-1.github.io`, but enabling
  the GitHub Pages site, setting its custom domain/HTTPS, and providing any
  SSH credentials are repository/account operations outside this repo's
  control. Publishing fails clearly if required configuration is missing.
- GitHub Pages hosting is snapshot-based and subject to GitHub Pages soft
  limits (1 GB published site, 100 GB/month bandwidth, ~10 builds/hour).
  Every deploy replaces the previous snapshot and old segments disappear;
  Pages is suitable for short bounded publishes/testing, not continuous
  live HLS. Continuous output needs a persistent host running
  `scripts/run_channel.sh`.
- No Cloudflare dependency and no VPS assumption: generation only needs a
  writable directory, and the alternative publish interface is
  provider-neutral rsync-over-SSH.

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
  Cross-host publishing atomicity depends on `publish.sh`'s upload order
  (segments first, playlist last via atomic rename). If a remote filesystem
  does not support atomic same-directory rename, that guarantee does not hold.
- Old remote segments are never deleted by `publish.sh`; clean them up on the
  host with your own retention policy (e.g. `find ... -mtime +2 -name
  'seg_*.ts' -delete`) while keeping the playlist's referenced window intact.

## Security

- No credentials are stored in the repository. Secrets are supplied through
  GitHub Secrets or environment variables; `config/channel.env` is gitignored.
- Source URLs are passed through environment variables and never echoed by
  the scripts; GitHub masks secret values in logs. ffmpeg may print input
  URLs in its own error output if a run fails — because `SOURCE_URL` is
  stored as a GitHub secret it is masked in Actions logs. For local runs,
  avoid sharing verbose logs publicly.
- The SSH key is written to `~/.ssh/deploy_key` (mode 600) only inside deploy
  steps and removed in an `always()` step. Use a dedicated key restricted to
  the publish directory and host.
- GitHub Actions are pinned to major action versions (`@v4`, `@v7`). For
  stricter supply-chain hardening, pin them to full commit SHAs.

## Not implemented (on purpose / future work)

- No VOD/archive packaging, no multi-bitrate ladder (single source quality is
  re-encoded at CRF 18; no ABR renditions are generated).
- No built-in CDN cache purging, no health-check daemon, no metrics exporter.
- No automatic HTTPS/serving setup on the target host.
- No automatic retry of failed deploys beyond re-running the workflow.
