#!/bin/zsh
# Signs dist/Louppe.zip and regenerates the signed Sparkle feed for a release.
# Run only after VERSION and CHANGELOG.md are final for the release.
# The feed's enclosure is dist/Louppe-update.zip, a byte-identical copy (so
# the same EdDSA signature): GitHub then counts update downloads separately
# from website and Homebrew downloads of Louppe.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION_FILE="$PWD/VERSION"
# Installed apps read the feed at the repository root of main; it never moves.
APPCAST="${PWD:h}/appcast.xml"
ARCHIVE="$PWD/dist/Louppe.zip"
UPDATE_ARCHIVE="$PWD/dist/Louppe-update.zip"
MARKETING_VERSION="$(awk -F= '$1 == "MARKETING_VERSION" { print $2 }' "$VERSION_FILE")"
BUILD_NUMBER="$(awk -F= '$1 == "BUILD_NUMBER" { print $2 }' "$VERSION_FILE")"
TAG="v$MARKETING_VERSION"
ACCOUNT="com.alexandermarkin.louppe"
RELEASE_URL="https://github.com/murlexander/louppe-media-culler/releases/tag/$TAG"
DOWNLOAD_PREFIX="https://github.com/murlexander/louppe-media-culler/releases/download/$TAG/"

if [[ ! -f "$ARCHIVE" ]]; then
    echo "Missing dist/Louppe.zip. Run ./build_app.sh first." >&2
    exit 1
fi

# Check before replacing the prior feed; tags remain an independent baseline
# when this command or the publishing verifier is run again.
python3 -I Scripts/check_release_build_order.py "$APPCAST" "$MARKETING_VERSION" "$BUILD_NUMBER"

# Use build_app.sh's scratch path: LOUPPE_SCRATCH_PATH when set, otherwise the
# per-checkout release default (.build in CI).
RELEASE_SCRATCH_OVERRIDE="${LOUPPE_SCRATCH_PATH:-}"
# CI selects its own Xcode (not /Applications/Xcode.app); locally, pin full Xcode.
[[ -n "${CI:-}" ]] || source "$PWD/Scripts/lib/xcode_env.sh"
RELEASE_SCRATCH_PATH="${RELEASE_SCRATCH_OVERRIDE:-${LOUPPE_RELEASE_SCRATCH_PATH:-.build}}"
SPARKLE_TOOLS="$(find "$RELEASE_SCRATCH_PATH/artifacts" -type d \
    -path '*/Sparkle/bin' -print -quit 2>/dev/null || true)"
if [[ -z "$SPARKLE_TOOLS" || ! -x "$SPARKLE_TOOLS/generate_appcast" ]]; then
    echo "Sparkle's release tools are missing from $RELEASE_SCRATCH_PATH. Restore them without touching dist/:" >&2
    echo "  swift package --disable-keychain --scratch-path \"$RELEASE_SCRATCH_PATH\" resolve" >&2
    exit 1
fi

WORK_DIR="$(mktemp -d /private/tmp/Louppe-update.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT
cp "$ARCHIVE" "$WORK_DIR/Louppe-update.zip"

# Give Sparkle just the current release's notes. Embedding them keeps the
# update window independent from a separate web page and signs the text as
# part of the feed.
awk -v heading="## $MARKETING_VERSION ($BUILD_NUMBER)" '
    index($0, heading) == 1 { copying = 1; next }
    copying && /^## / { exit }
    copying { print }
' CHANGELOG.md > "$WORK_DIR/Louppe-update.md"

if [[ ! -s "$WORK_DIR/Louppe-update.md" ]]; then
    echo "CHANGELOG.md has no notes for $MARKETING_VERSION ($BUILD_NUMBER)." >&2
    exit 1
fi

"$SPARKLE_TOOLS/generate_appcast" \
    --account "$ACCOUNT" \
    --download-url-prefix "$DOWNLOAD_PREFIX" \
    --embed-release-notes \
    --link "$RELEASE_URL" \
    --maximum-versions 1 \
    --maximum-deltas 0 \
    -o "$APPCAST" \
    "$WORK_DIR"

"$SPARKLE_TOOLS/sign_update" \
    --account "$ACCOUNT" \
    --verify "$APPCAST"

cp "$ARCHIVE" "$UPDATE_ARCHIVE"
cmp -s "$ARCHIVE" "$UPDATE_ARCHIVE" || { echo "Could not copy the update archive." >&2; exit 1; }

echo ""
echo "Prepared signed update feed for Louppe $MARKETING_VERSION ($BUILD_NUMBER)."
echo "Upload both exact archives to GitHub release $TAG:"
echo "  $ARCHIVE"
echo "  $UPDATE_ARCHIVE"
echo "Then commit and push:"
echo "  $APPCAST"
