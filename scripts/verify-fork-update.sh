#!/bin/bash
# Headless, pointer-free Sparkle acceptance for the fork update channel.
# Usage: scripts/verify-fork-update.sh [bundle] [feed-override-url]
# Exit 0 on RESULT=UPTODATE or RESULT=UPDATE_FOUND; non-zero on error/timeout.
set -euo pipefail

BUNDLE="${1:-/Applications/Atoll.app}"
FEED_OVERRIDE="${2:-}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DERIVED="${FORK_DERIVED_DATA:-/tmp/Atoll-Prod-V5}"

# Sparkle.framework inside the installed app has no headers. Find a build-products
# copy (headers + modulemap) produced by xcodebuild; fall back to Xcode DerivedData.
FW=""
for root in "$DERIVED/Build/Products" "$HOME/Library/Developer/Xcode/DerivedData"; do
  [ -d "$root" ] || continue
  candidate="$(find "$root" -type d -path '*/Sparkle.framework' -maxdepth 6 2>/dev/null | while read -r f; do [ -f "$f/Headers/Sparkle.h" ] && { echo "$f"; break; }; done)"
  if [ -n "$candidate" ]; then FW="$candidate"; break; fi
done
if [ -z "$FW" ]; then
  echo "verify-fork-update: no Sparkle.framework with headers found under $DERIVED/Build/Products or DerivedData; run an xcodebuild build first or set FORK_DERIVED_DATA" >&2
  exit 2
fi
[ -d "$BUNDLE/Contents/Frameworks/Sparkle.framework" ] || { echo "missing app bundle: $BUNDLE" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/atoll-update-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
clang -fobjc-arc -framework Cocoa -F "$(dirname "$FW")" -framework Sparkle \
  -Wl,-rpath,"$BUNDLE/Contents/Frameworks" "$SCRIPT_DIR/check-fork-update.m" -o "$WORK/check-fork-update"
set +e
if [ -n "$FEED_OVERRIDE" ]; then
  OUT="$(DYLD_FRAMEWORK_PATH="$BUNDLE/Contents/Frameworks" "$WORK/check-fork-update" "$BUNDLE" "$FEED_OVERRIDE" 2>&1)"
else
  OUT="$(DYLD_FRAMEWORK_PATH="$BUNDLE/Contents/Frameworks" "$WORK/check-fork-update" "$BUNDLE" 2>&1)"
fi
RC=$?
set -e
printf '%s\n' "$OUT"
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -Eq '^RESULT=(UPTODATE|UPDATE_FOUND)'; then
  exit 0
fi
exit "${RC:-2}"
