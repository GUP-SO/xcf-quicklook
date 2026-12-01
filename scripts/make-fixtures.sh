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

SCRIPT="${XCF_FIXTURE_SCRIPT:-$ROOT/scripts/make_fixtures.py}"
TIMEOUT="${XCF_FIXTURE_TIMEOUT:-900}"
WORK="$(mktemp -d)"
LOGFILE="$WORK/gimp.log"
GEN="$WORK/out"
mkdir -p "$GEN"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# Generate into a temp dir so stale files in $OUT can never satisfy the check.
# perl's alarm + exec makes GIMP itself the process that gets SIGALRM after
# $TIMEOUT seconds, so no watchdog process exists that could outlive this script.
# --quit exits once the batch finished (also when it failed).
export XCF_FIXTURE_DIR="$GEN"
export PYTHONHASHSEED=0
set +e
perl -e 'alarm shift; exec @ARGV' "$TIMEOUT" \
  "$BIN" -i --quit --batch-interpreter=python-fu-eval \
  -b "exec(open('$SCRIPT').read())" \
  > "$LOGFILE" 2>&1 < /dev/null
STATUS=$?
set -e
grep -a 'FIXTURE' "$LOGFILE" || true
if [ "$STATUS" -ne 0 ]; then echo "GIMP exited with status $STATUS" >&2; exit 1; fi
if grep -aq 'FIXTURE-ERROR' "$LOGFILE"; then echo "Generation failed" >&2; exit 1; fi
grep -aq '^FIXTURE: done' "$LOGFILE" || { echo "Generator did not report completion" >&2; exit 1; }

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
    [ -s "$GEN/$n.$ext" ] || { echo "missing: $n.$ext" >&2; missing=1; }
  done
done
[ -s "$GEN/large.xcf" ] || { echo "missing: large.xcf" >&2; missing=1; }
[ "$missing" = 0 ] || exit 1
cp -f "$GEN"/*.xcf "$GEN"/*.png "$OUT"/
echo "All fixtures present in $OUT"
