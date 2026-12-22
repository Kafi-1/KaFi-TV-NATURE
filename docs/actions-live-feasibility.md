# Can GitHub Actions run a continuous live channel? (investigation)

Short answer: **no.** GitHub Actions cannot serve the continuous live HLS
channel required for `https://cnd.kafi-tv.xyz.ci/nature/index.m3u8`, and this
repository deliberately does not try to pretend otherwise with a scheduled or
looping workflow. The technically valid solution is a persistent compute host
running `scripts/run_channel.sh` with `MAX_RUN_SECONDS=0` (see
[deployment.md](deployment.md)).

## Why the current deployment behaves like a short clip

1. `HLS Test Run (bounded - not live)` is a manual, bounded batch job:
   `MAX_RUN_SECONDS = duration_minutes * 60` (1–60 minutes) and `-t` makes
   ffmpeg stop. It uploads the output directory as a static artifact and the
   runner is destroyed.
2. `Deploy HLS Snapshot Preview (not live)` downloads that artifact once and
   publishes it as files. A deploy replaces the whole site atomically.
3. GitHub Pages is **static file hosting only**: there is no process that could
   keep writing `index.m3u8` or new `seg_*.ts`. After deployment the playlist
   is frozen at the last window (`HLS_LIST_SIZE` × `SEGMENT_DURATION`, 24s by
   default). A player reads those segments and stalls because the media
   sequence never advances and no new segments exist.
4. The Pages preview workflow now stages under `/preview/` and refuses
   `PAGES_SUBDIR=nature`; the production path `/nature/` is never written by
   GitHub Pages so a stale snapshot is not served as the live channel.

## Runner lifecycle

- Each job runs on a fresh, ephemeral VM. Nothing from the previous job's
  filesystem survives; the workspace is deleted when the job ends.
- GitHub-hosted jobs have a hard limit of 6 hours. This repo's bounded workflow
  timeout is 75 minutes and caps `duration_minutes` at 60.
- Runners have no stable public inbound endpoint, so they cannot act as the
  HLS origin players connect to.
- Long-running jobs count against Actions usage quotas (private repos are
  billed; public repos are subject to fair-use policy). Continuous server-like
  workloads are not an intended use of Actions.

## If scheduled runs (`schedule:` cron) were attempted

- **Minimum interval:** GitHub cron runs at best every 5 minutes, and scheduled
  runs are frequently delayed or dropped during high load. A live HLS player
  needs a new playlist every target duration (4s here).
- **Gaps are unavoidable:** each run encodes for a bounded time, exits, then
  a deploy must finish before the next run starts. There is dead time between
  runs; the channel is not live during it.
- **Overlap:** a concurrency group can serialize runs, but then later runs
  queue (delayed further), or with cancel-in-progress an in-flight encode is
  killed, leaving a partial window.
- **Persistent sequence state:** none. A new runner has no output directory.
  Sequence continuity would require downloading the previous artifact or
  committing state to the repo every cycle, handling races and retention
  (artifacts expire after 3 days by default).
- **No consistent playlist updates:** committing/artifacting new segments and
  publishing to Pages takes minutes per deploy. Pages soft-limits include
  roughly 10 builds per hour and 1 GB per site; a 4-second playlist cadence is
  ~900 updates per hour — far beyond that. Between deploys the playlist points
  at a snapshot; there is no continuous update.
- **Repository pollution:** storing segments and a rewritten playlist in git
  would bloat history and leak live content into VCS.
- **Usage restrictions:** running an infinite loop inside a job, or chaining
  back-to-back scheduled jobs to emulate 24/7 server compute, bypasses Actions
  runtime limits and fair-use rules. This repo does not implement either.

Consequently, even a carefully engineered cron pipeline can at best produce a
sequence of short snapshots with gaps and unverifiable continuity — not the
required "original LIVE stream must continue playing continuously". It is not
implemented.

## What is implemented instead

- **Production live path:** persistent host + `scripts/run_channel.sh`
  (`MAX_RUN_SECONDS=0`) + web server serving the output directory directly.
  See [deployment.md](deployment.md). This is the only architecture here that
  satisfies continuous playlist updates, sequence continuity and reconnects.
- **GitHub Actions remains for:** CI tests (synthetic, offline), the manual
  bounded test run, and the snapshot preview deploy. These are explicitly
  named "not live" and never claim to be the continuous channel.
