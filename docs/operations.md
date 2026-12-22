# Operations Runbook

## Prerequisites

- `bash` 4+, `ffmpeg` + `ffprobe` with `libx264` and the `hls` muxer
- `node` 18+ (watermark generation; not needed to run an existing PNG)
- Optional for publishing: `rsync`, `ssh`, `curl`
- On Termux/Android `/storage` is mounted noexec, so always invoke scripts as
  `bash scripts/name.sh` rather than `./scripts/name.sh` (both forms work on
  normal Linux runners).

## Local checklist

```bash
# 1. Configure an authorized source (never commit channel.env)
cp config/channel.env.example config/channel.env
# edit SOURCE_URL=...

# 2. Check config + tools
bash scripts/check_env.sh

# 3. Run offline tests
bash tests/run_tests.sh        # unit tests
bash scripts/brand_test.sh     # synthetic branding + overlay visibility
bash tests/integration_hls.sh  # full HLS pipeline on local synthetic source

# 4. Bounded generation
MAX_RUN_SECONDS=60 bash scripts/run_channel.sh
bash scripts/validate_hls.sh out/nature
bash scripts/cleanup.sh out/nature 300

# 5. Publish (dry-run first, then for real)
#    GitHub Pages staging (target URL /nature/index.m3u8):
CONFIG_FILE=none bash scripts/stage_pages.sh out/nature _site
#    Or own server via rsync-over-SSH:
DRY_RUN=1 bash scripts/publish.sh out/nature
bash scripts/publish.sh out/nature
```

Set `CONFIG_FILE=none` to ignore `config/channel.env` and rely purely on
environment variables (used by CI).

## Reading the output

- `out/nature/index.m3u8` — live playlist (`EXT-X-MEDIA-SEQUENCE` is the
  first segment's sequence; no `EXT-X-ENDLIST`).
- `out/nature/seg_NNNNNN.ts` — MPEG-TS segments, numbered continuously.
- `scripts/validate_hls.sh <dir>` — prints the valid sequence range or the
  exact failure reason.

Play it locally with any HLS player or:
`ffplay -i out/nature/index.m3u8` (while a bounded run is active).

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `SOURCE_URL is required` | Missing config/secret | Set `SOURCE_URL` in `config/channel.env` or environment/GitHub secret |
| `no ffmpeg run completed successfully` | Source unreachable, HTTP 403/404, or timeout; ffmpeg errors are printed above the message | Check source authorization/URL, network; try `ffprobe "$SOURCE_URL"` |
| `validate_hls.sh` says "sequence gap" | Files manually deleted or mixed from another encoder | Clear `OUTPUT_DIR` and restart; inspect `-start_number` log line |
| `generated HLS failed validation` after a bounded run | Run was too short to emit a segment, or ffmpeg failed mid-encode | Increase `MAX_RUN_SECONDS` (>= 2x `SEGMENT_DURATION`), check ffmpeg log lines |
| Watermark too large/small | `OVERLAY_WIDTH` | Adjust in config; `assets/watermark.png` is 603x288 |
| Watermark invisible | Wrong `LOGO_PATH` or white logo on bright scene | Confirm path; overlay is always top-right, white text by design |
| `publish without credentials` / missing secrets | `DEPLOY_HOST/USER/PATH` not set | Configure deployment secrets/variables (docs/deployment.md) |
| Publish verify step fails | `PUBLIC_URL` not reachable, wrong path, wrong content | Check DNS/TLS/web root mapping; `curl -I "$PUBLIC_URL"` |
| Pages URL returns 404 | Pages not enabled, wrong custom domain, or no deploy yet | Run `deploy.yml` (method `github-pages`); confirm Settings → Pages source = GitHub Actions and custom domain = `cnd.kafi-tv.xyz.ci` |
| Pages HTTPS certificate mismatch | Cert not provisioned yet after setting custom domain | Wait for GitHub Pages certificate provisioning, then enable Enforce HTTPS |
| `gh run download` fails in deploy | Artifact expired (3 days) or wrong run ID | Re-run `HLS Run (bounded)`, then deploy with the new run ID |
| Playlist contains old segments | Normal sliding window; cleanup only removes unreferenced files older than `STALE_SEGMENT_AGE` | Tune `HLS_LIST_SIZE` / `SEGMENT_DURATION`; run `cleanup.sh` |
| `watermark generator --check` fails in CI | `assets/` modified without regenerating | Run `node scripts/make_watermark.mjs` and commit both files |

## Error reporting

- Workflows write a short summary to the Actions job summary.
- `Error Report` workflow opens/updates a GitHub issue on failure with a link
  to the failed run; it never contains logs or secrets.
- For local/continuous hosts, capture stdout/stderr via your process
  supervisor (`journalctl -u kafi-tv-nature` for systemd). `run_channel.sh`
  logs timestamped supervisor events and ffmpeg warnings to stderr.

## Updating configuration safely

- Changes to `VIDEO_CRF`, `VIDEO_PRESET`, `SEGMENT_DURATION`, `HLS_LIST_SIZE`
  do not require clearing the output directory; they take effect on the next
  ffmpeg start and sequence numbering continues.
- Changing the watermark PNG takes effect on the next ffmpeg start.
- Changing `OUTPUT_DIR` starts a new output location with sequence 0.
- If you change anything about segment naming, wipe the output dir first.
