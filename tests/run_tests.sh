#!/usr/bin/env bash
# Unit tests for config loading, playlist handling, validation, cleanup and
# the publish dry-run interface. No ffmpeg or network required.
# Usage: tests/run_tests.sh
# shellcheck shell=bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kafi-unit-tests.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }

expect_success() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok; else bad "$desc"; fi
}
expect_failure() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then bad "$desc (expected failure)"; else ok; fi
}

make_hls_fixture() {
  local dir="$1" seq="${2:-7}" count="${3:-3}" i n name
  mkdir -p "$dir"
  {
    echo "#EXTM3U"
    echo "#EXT-X-VERSION:3"
    echo "#EXT-X-TARGETDURATION:4"
    echo "#EXT-X-MEDIA-SEQUENCE:$seq"
    for (( i = 0; i < count; i++ )); do
      n=$((seq + i))
      name="$(printf 'seg_%06d.ts' "$n")"
      echo "#EXTINF:4.000,"
      echo "$name"
      printf 'segment-%s' "$name" > "$dir/$name"
    done
  } > "$dir/index.m3u8"
}

# --- watermark asset check ---
expect_success "watermark generator --check" node "$ROOT/scripts/make_watermark.mjs" --check
if head -c 8 "$ROOT/assets/watermark.png" | od -An -tx1 | tr -d ' \n' | grep -q '^89504e470d0a1a0a$'; then ok; else bad "PNG signature"; fi
if grep -q '<path' "$ROOT/assets/watermark.svg" && ! grep -qE '<(image|circle|rect|use|polygon|ellipse)\b' "$ROOT/assets/watermark.svg"; then ok; else bad "SVG should contain text strokes only"; fi

# --- env file loading ---
cat > "$WORK/test.env" <<'EOF'
# comment
FOO=from_file
BAR="quoted value"
BAZ=1
EOF
expect_success "env file loading with quotes" bash -c "
  source '$ROOT/scripts/lib/common.sh'
  unset FOO BAR BAZ
  load_env_file '$WORK/test.env'
  [[ \"\$FOO\" == from_file && \"\$BAR\" == 'quoted value' && \"\$BAZ\" == 1 ]]
"
expect_success "environment overrides env file" bash -c "
  source '$ROOT/scripts/lib/common.sh'
  unset FOO BAR; FOO=from_env
  load_env_file '$WORK/test.env'
  [[ \"\$FOO\" == from_env && \"\$BAR\" == 'quoted value' ]]
"

# --- config validation ---
(
  set -e
  unset SOURCE_URL
  load_config
  validate_config_common
) >/dev/null 2>&1 && ok || bad "default config should validate without SOURCE_URL"
expect_failure "validate_config requires SOURCE_URL" bash -c "
  export CONFIG_FILE=none
  source '$ROOT/scripts/lib/common.sh'
  unset SOURCE_URL
  load_config; validate_config
"
expect_success "validate_config accepts https source" bash -c "
  export CONFIG_FILE=none SOURCE_URL=https://example.com/live/master.m3u8
  source '$ROOT/scripts/lib/common.sh'
  load_config; validate_config
"
expect_failure "validate_config rejects non-http source" bash -c "
  export CONFIG_FILE=none SOURCE_URL=file:///etc/passwd
  source '$ROOT/scripts/lib/common.sh'
  load_config; validate_config
"
expect_success "check_env --config-only" bash -c "
  export CONFIG_FILE=none SOURCE_URL=https://example.com/x.m3u8
  bash '$ROOT/scripts/check_env.sh' --config-only
"

# --- playlist sequence helpers ---
[[ "$(hls_last_sequence "$WORK/missing/index.m3u8")" == "-1" ]]; ok || bad "missing playlist last sequence"
make_hls_fixture "$WORK/fixture" 7 3
[[ "$(hls_last_sequence "$WORK/fixture/index.m3u8")" == "9" ]]; ok || bad "last sequence 9"
[[ "$(hls_media_sequence "$WORK/fixture/index.m3u8")" == "7" ]]; ok || bad "media sequence 7"
[[ "$(hls_media_sequence "$WORK/missing/index.m3u8")" == "0" ]]; ok || bad "missing playlist media sequence 0"

# --- HLS validation ---
expect_success "validate good fixture" bash "$ROOT/scripts/validate_hls.sh" "$WORK/fixture"

cp -r "$WORK/fixture" "$WORK/bad-missing"
rm "$WORK/bad-missing/seg_000007.ts"
expect_failure "validate rejects missing segment" bash "$ROOT/scripts/validate_hls.sh" "$WORK/bad-missing"

cp -r "$WORK/fixture" "$WORK/bad-gap"
sed -i 's/seg_000007\.ts/seg_000099.ts/' "$WORK/bad-gap/index.m3u8"
mv "$WORK/bad-gap/seg_000007.ts" "$WORK/bad-gap/seg_000099.ts"
expect_failure "validate rejects sequence gap" bash "$ROOT/scripts/validate_hls.sh" "$WORK/bad-gap"

cp -r "$WORK/fixture" "$WORK/bad-tmp"
sed -i 's/seg_000007\.ts/seg_000007.ts.tmp/' "$WORK/bad-tmp/index.m3u8"
mv "$WORK/bad-tmp/seg_000007.ts" "$WORK/bad-tmp/seg_000007.ts.tmp"
expect_failure "validate rejects temp file reference" bash "$ROOT/scripts/validate_hls.sh" "$WORK/bad-tmp"

cp -r "$WORK/fixture" "$WORK/bad-uri"
sed -i 's#seg_000007\.ts#../seg_000007.ts#' "$WORK/bad-uri/index.m3u8"
expect_failure "validate rejects path traversal URI" bash "$ROOT/scripts/validate_hls.sh" "$WORK/bad-uri"

# --- cleanup ---
make_hls_fixture "$WORK/clean" 1 2
touch -t 202001010000 "$WORK/clean/seg_000001.ts"              # referenced, old -> kept
printf x > "$WORK/clean/seg_000003.ts"; touch -t 202001010000 "$WORK/clean/seg_000003.ts"   # stale -> removed
printf x > "$WORK/clean/seg_000004.ts"                         # fresh -> kept
printf x > "$WORK/clean/seg_000005.ts.tmp"; touch -t 202001010000 "$WORK/clean/seg_000005.ts.tmp" # stale tmp -> removed
printf keep > "$WORK/clean/notes.txt"; touch -t 202001010000 "$WORK/clean/notes.txt" # unknown -> kept
bash "$ROOT/scripts/cleanup.sh" "$WORK/clean" 60 >/dev/null 2>&1
[[ -f "$WORK/clean/seg_000001.ts" ]] && ok || bad "cleanup kept referenced segment"
[[ ! -f "$WORK/clean/seg_000003.ts" ]] && ok || bad "cleanup removed stale unreferenced segment"
[[ -f "$WORK/clean/seg_000004.ts" ]] && ok || bad "cleanup kept fresh segment"
[[ ! -f "$WORK/clean/seg_000005.ts.tmp" ]] && ok || bad "cleanup removed stale tmp file"
[[ -f "$WORK/clean/notes.txt" && -f "$WORK/clean/index.m3u8" ]] && ok || bad "cleanup kept playlist and unknown files"

# --- publish interface ---
expect_success "publish dry-run on valid HLS" bash -c "
  export CONFIG_FILE=none DRY_RUN=1
  bash '$ROOT/scripts/publish.sh' '$WORK/fixture' >/dev/null
"
expect_failure "publish dry-run still rejects invalid HLS" bash -c "
  export CONFIG_FILE=none DRY_RUN=1
  bash '$ROOT/scripts/publish.sh' '$WORK/bad-missing' >/dev/null
"
expect_failure "publish without credentials fails clearly" bash -c "
  export CONFIG_FILE=none DRY_RUN=0 DEPLOY_HOST= DEPLOY_USER= DEPLOY_PATH=
  bash '$ROOT/scripts/publish.sh' '$WORK/fixture' >/dev/null
"
expect_failure "publish rejects unsafe remote path" bash -c "
  export CONFIG_FILE=none DRY_RUN=0 DEPLOY_HOST=example.com DEPLOY_USER=u DEPLOY_PATH='/srv/x;rm -rf /'
  bash '$ROOT/scripts/publish.sh' '$WORK/fixture' >/dev/null
"

# --- GitHub Pages staging ---
make_hls_fixture "$WORK/pages-src" 7 3
printf stale > "$WORK/pages-src/seg_000099.ts"
printf note > "$WORK/pages-src/notes.txt"
expect_success "stage_pages stages valid HLS" bash -c "
  export CONFIG_FILE=none
  bash '$ROOT/scripts/stage_pages.sh' '$WORK/pages-src' '$WORK/site' >/dev/null
"
[[ "$(cat "$WORK/site/CNAME")" == "cnd.kafi-tv.xyz.ci" ]] && ok || bad "staged CNAME content"
[[ -f "$WORK/site/.nojekyll" ]] && ok || bad "staged .nojekyll"
[[ -f "$WORK/site/preview/index.m3u8" ]] && ok || bad "staged playlist under /preview/"
[[ -f "$WORK/site/preview/seg_000007.ts" && -f "$WORK/site/preview/seg_000009.ts" ]] && ok || bad "staged referenced segments"
[[ ! -f "$WORK/site/preview/seg_000099.ts" && ! -f "$WORK/site/preview/notes.txt" ]] && ok || bad "stage_pages must copy only referenced segments"
expect_failure "stage_pages rejects invalid HLS" bash -c "
  export CONFIG_FILE=none
  bash '$ROOT/scripts/stage_pages.sh' '$WORK/bad-missing' '$WORK/site-bad' >/dev/null
"
expect_failure "stage_pages rejects invalid custom domain" bash -c "
  export CONFIG_FILE=none PAGES_CUSTOM_DOMAIN='https://evil.example/'
  bash '$ROOT/scripts/stage_pages.sh' '$WORK/pages-src' '$WORK/site-bad' >/dev/null
"
expect_failure "stage_pages rejects unsafe subdir" bash -c "
  export CONFIG_FILE=none PAGES_SUBDIR='../x'
  bash '$ROOT/scripts/stage_pages.sh' '$WORK/pages-src' '$WORK/site-bad' >/dev/null
"

printf '\nunit tests: %s passed, %s failed\n' "$pass" "$fail"
(( fail == 0 ))
