# Shared by the release scripts and the resource bundle checks (zsh). Source it; don't run it.

LOUPPE_TEAM_ID="P6F95J4ZPA"
# Every language the app ships. Adding one starts here; verify_release.sh has its own list.
LOUPPE_LANGUAGES=(en es zh-Hans hi pt ar)

# Sets MARKETING_VERSION and BUILD_NUMBER from VERSION and checks them against CHANGELOG.md.
read_release_version() {
    MARKETING_VERSION="$(awk -F= '$1 == "MARKETING_VERSION" { print $2 }' VERSION)"
    BUILD_NUMBER="$(awk -F= '$1 == "BUILD_NUMBER" { print $2 }' VERSION)"
    if [[ ! "$MARKETING_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
        echo "Invalid MARKETING_VERSION in VERSION: $MARKETING_VERSION" >&2
        return 1
    fi
    if [[ ! "$BUILD_NUMBER" =~ '^[1-9][0-9]*$' ]]; then
        echo "Invalid BUILD_NUMBER in VERSION: $BUILD_NUMBER" >&2
        return 1
    fi
    if ! grep -Fq "## $MARKETING_VERSION ($BUILD_NUMBER) " CHANGELOG.md; then
        echo "CHANGELOG.md has no entry for version $MARKETING_VERSION ($BUILD_NUMBER)" >&2
        return 1
    fi
}

# Pins full Xcode, except in CI, which selects its own, and sets RELEASE_SCRATCH_PATH:
# LOUPPE_SCRATCH_PATH if the caller set it, else this checkout's folder outside iCloud
# (.build in CI). File Provider adds Finder metadata, which breaks SwiftPM's signing.
use_release_toolchain() {
    # Read it first: xcode_env.sh fills in the folder for debug builds.
    local override="${LOUPPE_SCRATCH_PATH:-}"
    [[ -n "${CI:-}" ]] || source Scripts/lib/xcode_env.sh
    RELEASE_SCRATCH_PATH="${override:-${LOUPPE_RELEASE_SCRATCH_PATH:-.build}}"
}

# Sets SPARKLE_TOOLS to the folder with sign_update and generate_appcast.
find_sparkle_tools() {
    SPARKLE_TOOLS="$(find "$RELEASE_SCRATCH_PATH/artifacts" -type d -path '*/Sparkle/bin' -print -quit 2>/dev/null || true)"
    if [[ -z "$SPARKLE_TOOLS" || ! -x "$SPARKLE_TOOLS/sign_update" || ! -x "$SPARKLE_TOOLS/generate_appcast" ]]; then
        echo "Sparkle's release tools are missing from $RELEASE_SCRATCH_PATH. Restore them without touching dist/:" >&2
        echo "  swift package --disable-keychain --scratch-path \"$RELEASE_SCRATCH_PATH\" resolve" >&2
        return 1
    fi
}
