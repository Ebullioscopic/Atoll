#!/bin/bash
# Publish a signed release of our Atoll fork and update its own Sparkle feed.
#
# Usage:
#   scripts/publish-fork-update.sh v3.2.0-fork.2 [numeric-build]
#
# Requirements:
#   - local "Apple Development: ..." codesigning identity (override via FORK_SIGN_IDENTITY)
#   - Sparkle EdDSA private key (new format, base64 seed) at
#     ~/.config/atoll-fork/sparkle_ed_private.key (override via SPARKLE_ED_KEY_FILE)
#   - gh authenticated with permission to iuin8/Atoll
#
# This fork does NOT use the upstream release workflow/secrets. It publishes
# prereleases and the appcast to the fork-owned "update-channel" branch.
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "usage: $0 <tag e.g. v3.2.0-fork.2> [numeric-build]" >&2
  exit 2
fi

REPO="iuin8/Atoll"
TAG="$1"
VERSION="${TAG#v}"
BUILD="${2:-$(date -u +%Y%m%d%H%M%S)}"
FEED_BRANCH="update-channel"
IDENTITY="${FORK_SIGN_IDENTITY:-Apple Development: 183461750@qq.com (TFXJ66P5N7)}"
ED_KEY="${SPARKLE_ED_KEY_FILE:-$HOME/.config/atoll-fork/sparkle_ed_private.key}"
SPARKLE_BIN="${SPARKLE_BIN:-$HOME/Library/Developer/Xcode/DerivedData}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${FORK_DERIVED_DATA:-/tmp/Atoll-Prod-V5}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/atoll-fork-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

[ -f "$ED_KEY" ] || { echo "missing Sparkle EdDSA key: $ED_KEY" >&2; exit 1; }
chmod 600 "$ED_KEY"
cd "$PROJECT_DIR"

echo "==> Building $VERSION (build $BUILD)"
xcodebuild -project DynamicIsland.xcodeproj -scheme DynamicIsland -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$DERIVED" \
  PRODUCT_BUNDLE_IDENTIFIER=com.Ebullioscopic.Atoll CODE_SIGNING_ALLOWED=NO \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" build >/tmp/atoll-fork-release-build.log 2>&1
APP_SRC="$DERIVED/Build/Products/Release/Atoll.app"
[ -d "$APP_SRC" ] || { echo "missing built app: $APP_SRC" >&2; exit 1; }

mkdir -p "$WORK/stage" "$WORK/feed"
ditto "$APP_SRC" "$WORK/Atoll.app"
codesign --force --deep --sign "$IDENTITY" --entitlements DynamicIsland/DynamicIsland.entitlements \
  --options runtime "$WORK/Atoll.app"
codesign --verify --deep --strict "$WORK/Atoll.app"
ZIP="$WORK/Atoll-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$WORK/Atoll.app" "$ZIP"

GEN_APPCAST="$(find "$DERIVED" "$SPARKLE_BIN" -type f -name generate_appcast 2>/dev/null | head -1)"
[ -n "$GEN_APPCAST" ] || { echo "generate_appcast not found; build the project once or set SPARKLE_BIN" >&2; exit 1; }
cp "$ZIP" "$WORK/stage/"
"$GEN_APPCAST" --ed-key-file "$ED_KEY" \
  --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
  --link "https://github.com/$REPO" "$WORK/stage" > "$WORK/appcast.log" 2>&1
[ -f "$WORK/stage/appcast.xml" ] || { echo "appcast generation failed" >&2; cat "$WORK/appcast.log"; exit 1; }

echo "==> Publishing GitHub release $TAG"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  gh release upload "$TAG" "$ZIP" "$WORK/stage/appcast.xml" --repo "$REPO" --clobber
else
  gh release create "$TAG" "$ZIP" "$WORK/stage/appcast.xml" --repo "$REPO" --prerelease \
    --title "Atoll $VERSION (iuin8 fork)" --notes "Fork release $VERSION (build $BUILD) from iuin8/Atoll. Published on the fork update channel."
fi

echo "==> Updating $REPO branch $FEED_BRANCH"
cd "$WORK/feed"
git init -q
git remote add origin "https://github.com/$REPO.git"
if git fetch -q --depth 1 origin "$FEED_BRANCH"; then
  git checkout -q -B "$FEED_BRANCH" FETCH_HEAD
else
  git checkout -q --orphan "$FEED_BRANCH"
fi
mkdir -p Updates
cp "$WORK/stage/appcast.xml" Updates/appcast.xml
git add Updates/appcast.xml
git -c user.name="Fa" -c user.email="iuin8@users.noreply.github.com" commit -q -m "ci: update fork appcast for $VERSION" || echo "appcast unchanged"
git push -q origin "HEAD:$FEED_BRANCH"
echo "==> Done: $VERSION -> https://raw.githubusercontent.com/$REPO/$FEED_BRANCH/Updates/appcast.xml"
