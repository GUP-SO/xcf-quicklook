#!/bin/bash
# Regenerates the XCF test fixtures with GIMP 3 (headless).
# Usage: scripts/make-fixtures.sh   (run from anywhere)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Packages/XCFKit/Tests/XCFKitTests/Fixtures"
mkdir -p "$OUT"

BIN=""
for app in /Applications/GIMP*.app; do
  d="$app/Contents/MacOS"
  [ -d "$d" ] || continue
  cand="$(ls "$d"/gimp-console 2>/dev/null | head -1 || true)"
  [ -z "$cand" ] && cand="$(ls "$d"/gimp-console-* 2>/dev/null | head -1 || true)"
  if [ -n "$cand" ]; then BIN="$cand"; break; fi
done
if [ -z "$BIN" ]; then
  for app in /Applications/GIMP*.app; do
    cand="$(ls "$app"/Contents/MacOS/gimp 2>/dev/null | head -1 || true)"
    if [ -n "$cand" ]; then BIN="$cand"; break; fi
  done
fi
[ -n "$BIN" ] || { echo "GIMP not found in /Applications" >&2; exit 1; }
echo "Using $BIN"

LOGFILE="$(mktemp)"
trap 'rm -f "$LOGFILE"' EXIT
# --quit exits once the batch finished (also when it failed); the timeout is a safety net.
export XCF_FIXTURE_DIR="$OUT"
export PYTHONHASHSEED=0
( "$BIN" -i --quit --batch-interpreter=python-fu-eval \
    -b "exec(open('$ROOT/scripts/make_fixtures.py').read())" \
    > "$LOGFILE" 2>&1 < /dev/null ) &
PID=$!
( sleep 900; kill "$PID" 2>/dev/null ) &
WATCHDOG=$!
wait "$PID" || true
kill "$WATCHDOG" 2>/dev/null || true
wait "$WATCHDOG" 2>/dev/null || true
grep -a 'FIXTURE' "$LOGFILE" || true
if grep -aq 'FIXTURE-ERROR' "$LOGFILE"; then echo "Generation failed" >&2; exit 1; fi

# Verify every expected file exists.
NAMES="rgb8-opaque rgb8-two-layers rgb8-hidden rgb8-mask rgb8-mask-disabled gray8 indexed
rgb16-linear rgb16-gamma rgb32int-linear half-linear float-linear float-gamma double-linear
mode-multiply-60 mode-unsupported group-basic group-nested group-mask group-passthrough
group-bottom-multiply"
for m in normal multiply screen overlay softlight hardlight darken lighten addition subtract difference; do
  NAMES="$NAMES mode-$m mode-$m-legacy"
done
missing=0
for n in $NAMES; do
  for ext in xcf png; do
    [ -s "$OUT/$n.$ext" ] || { echo "missing: $n.$ext" >&2; missing=1; }
  done
done
[ -s "$OUT/large.xcf" ] || { echo "missing: large.xcf" >&2; missing=1; }
[ "$missing" = 0 ] || exit 1
echo "All fixtures present in $OUT"
