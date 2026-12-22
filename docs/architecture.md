# Architecture

## Data flow

```
authorized source (HLS URL)
        │  ffmpeg input: -reconnect 1 -reconnect_streamed 1 -rw_timeout 20s
        ▼
[0:v] ──┐
        ├─ overlay (top-right, eof_action=repeat, format=auto) ──> [v]
[1:v] ──┘  logo = assets/watermark.png scaled to OVERLAY_WIDTH
        │
        ├─ video: libx264, preset/CRF from config, yuv420p, high profile
        │         -sc_threshold 0, forced keyframes every SEGMENT_DURATION
        └─ audio: stream copy (AUDIO_MODE=copy) or aac 128k (AUDIO_MODE=aac)
        │
        ▼
HLS muxer (mpegts)
  -hls_time SEGMENT_DURATION          (playlist target duration)
  -hls_list_size HLS_LIST_SIZE        (sliding live window)
  -hls_segment_filename out/nature/seg_%06d.ts
  flags: independent_segments + temp_file + delete_segments + omit_endlist
         (+ append_list + discont_start on every run after the first)
        │
        ▼
out/nature/index.m3u8 + seg_*.ts
        │
        ├─ scripts/validate_hls.sh   (structure, files, sequence continuity)
        ├─ scripts/cleanup.sh        (belt-and-braces stale file cleanup)
        └─ scripts/publish.sh        (segments first, playlist last, atomic rename)
```

## Aspect ratio and audio

- The main video stream is never scaled or cropped; only the overlay filter is
  applied, so dimensions, SAR and aspect ratio are preserved. `format=auto`
  lets ffmpeg pick a compatible overlay pixel format.
- Audio is stream-copied by default (no quality loss, no extra CPU). If the
  source audio codec is not MPEG-TS/HLS compatible, set `AUDIO_MODE=aac`.
- If the source has no audio track, `-map 0:a?` simply omits audio and the run
  still succeeds.

## Quality

`VIDEO_CRF=18`, `VIDEO_PRESET=veryfast`, `-profile:v high`, `-pix_fmt yuv420p`
is a good live-transcode quality/CPU tradeoff. Lower CRF = higher quality and
more CPU/bitrate. `-sc_threshold 0` plus forced keyframes aligned to
`SEGMENT_DURATION` keeps segments independent and seekable.

## Reconnect and supervisor loop (`scripts/run_channel.sh`)

1. `ffmpeg`'s own HTTP reconnect options handle short network glitches without
   leaving the process.
2. If ffmpeg still exits, the supervisor restarts it after an exponential
   backoff (`RECONNECT_DELAY_INITIAL` doubling up to `RECONNECT_DELAY_MAX`,
   reset after a healthy session of 30s or more).
3. `MAX_RUN_SECONDS=0` runs until SIGINT/SIGTERM (for a real process
   supervisor). A positive value bounds the run; ffmpeg receives `-t` for the
   remaining time so it finalizes cleanly, and the loop stops at the deadline.
4. On SIGINT/SIGTERM the script stops ffmpeg, then validates the playlist.
5. The script fails (non-zero exit) when no ffmpeg run completed successfully
   in that invocation, even if an older playlist exists from a previous run.

## Sequence continuity and playlist atomicity

- Before each ffmpeg start, `hls_last_sequence` reads `index.m3u8`:
  `last = EXT-X-MEDIA-SEQUENCE + count(EXTINF) - 1` (logged as `next_segment`).
- If no playlist exists, ffmpeg runs with `-start_number 0` and segment names
  start at `seg_000000.ts`.
- If a playlist already exists, ffmpeg runs with
  `append_list+discont_start`: new segments are appended to the existing
  playlist, old entries slide out of the window, and
  `#EXT-X-DISCONTINUITY` marks the restart boundary so players reset their
  decoder/timeline. With `append_list`, ffmpeg numbers appended segments after
  the entries it loaded from the existing playlist, so the script passes the
  playlist's current `EXT-X-MEDIA-SEQUENCE` as `-start_number`. That makes the
  new segment names continue exactly at `last + 1` while keeping
  `EXT-X-MEDIA-SEQUENCE` and segment filenames aligned (verified by
  `tests/integration_hls.sh` and `scripts/validate_hls.sh`).
- `temp_file` makes ffmpeg write each segment (and the playlist) to a temp
  name and rename it only when complete, so readers never see a truncated
  segment or a playlist pointing at an incomplete file. The playlist is
  replaced via rename, never partially rewritten.
- `omit_endlist` keeps the playlist a live (event-less) playlist; no
  `#EXT-X-ENDLIST` is written by design.

## Segment cleanup

Two layers:

1. ffmpeg `delete_segments` removes segments that fall out of the sliding
   window during a run.
2. `scripts/cleanup.sh` runs after each ffmpeg exit and removes only
   `seg_*.ts` / `seg_*.tmp` files that are **not referenced** by the current
   playlist and are older than `STALE_SEGMENT_AGE`. It never touches
   `index.m3u8` or unknown files. This catches orphans from crashes or
   restarts.

## Validation before publishing

`scripts/validate_hls.sh` fails on: missing/empty playlist, missing `#EXTM3U`,
missing `TARGETDURATION`/`MEDIA-SEQUENCE`, zero segments, EXTINF/URI count
mismatch, non-relative or unsafe URIs, `.tmp` references, missing/empty
segments, or sequence gaps. `scripts/publish.sh` always runs it before any
upload.

## Publishing (provider-neutral)

Two publishing paths share the same rule — validate first, never expose a
playlist pointing at missing segments:

- **GitHub Pages** (`scripts/stage_pages.sh`): copies only the referenced
  segments plus `index.m3u8` into `_site/nature/`, writes `_site/CNAME`
  (`cnd.kafi-tv.xyz.ci`) and `.nojekyll`, then the deploy workflow uploads
  the directory with `actions/upload-pages-artifact` and
  `actions/deploy-pages`. Each deploy is an atomic snapshot replacement of
  the site.
- **rsync over SSH** (`scripts/publish.sh`) to a host you control:

1. `mkdir -p` the remote directory (operator-provided absolute path).
2. Upload `seg_*.ts` (new unique names; nothing references them yet).
3. Upload `index.m3u8` as `index.m3u8.upload`, then atomically `mv` it over
   `index.m3u8` on the remote host.
4. Optionally verify `PUBLIC_URL` returns a playlist starting with `#EXTM3U`.

Because rsync uses temp names and the playlist swap is a same-directory
rename, viewers never observe a partially uploaded playlist. To target a
different hosting provider, implement another branch in `publish.sh` that
keeps the same ordering guarantee (segments first, playlist last, atomically)
— nothing above depends on the transport.

## Watermark assets

`scripts/make_watermark.mjs` is the single source of truth for both
`assets/watermark.svg` and `assets/watermark.png`. It defines a small rounded
geometric stroke font for the characters in "KaFi TV" and "NATURE", emits an
SVG with round-capped strokes, and rasterizes the same strokes to a
transparent RGBA PNG with 4x4 supersampling and a built-in zlib PNG encoder.
No system font, ImageMagick, librsvg or Python is needed on runners. CI runs
`--check` to guarantee the committed files match the generator. Text-only:
there are no icons, shapes or decorative elements — only letter strokes.
