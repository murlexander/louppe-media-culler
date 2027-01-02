#!/bin/zsh
# Prepare metadata, or verify metadata and localization catalogs, of the
# SwiftPM resource bundle (macOS layout: Contents/Info.plist, Contents/Resources)
# before app signing.
set -euo pipefail
source "$(dirname "$0")/lib/release.sh"
if [[ $# -ne 2 || ( "$1" != "--prepare" && "$1" != "--verify" ) ]]; then
    echo "Usage: $0 [--prepare|--verify] resource-bundle" >&2
    exit 2
fi
MODE="$1"
RESOURCE_PLIST="$2/Contents/Info.plist"
RESOURCES="$2/Contents/Resources"
EXPECTED_IDENTIFIER="com.alexandermarkin.louppe.resources"
fail() {
    echo "Resource bundle metadata failed: $1" >&2
    exit 1
}
[[ -f "$RESOURCE_PLIST" && ! -L "$RESOURCE_PLIST" ]] \
    || fail "The resource bundle has no regular Contents/Info.plist."
plutil -lint "$RESOURCE_PLIST" >/dev/null \
    || fail "The resource bundle Info.plist is malformed."
if [[ "$MODE" == "--prepare" ]]; then
    # SwiftPM derives the identifier from the checkout folder name. Change only
    # this key; retain the generated development region and other metadata.
    plutil -replace CFBundleIdentifier -string "$EXPECTED_IDENTIFIER" "$RESOURCE_PLIST"
fi
IDENTIFIER="$(plutil -extract CFBundleIdentifier raw -expect string "$RESOURCE_PLIST" 2>/dev/null)" \
    || fail "The resource bundle is missing a string CFBundleIdentifier."
[[ "$IDENTIFIER" == "$EXPECTED_IDENTIFIER" ]] \
    || fail "The resource bundle identifier must be $EXPECTED_IDENTIFIER."

if [[ "$MODE" == "--verify" ]]; then
    PACKAGE_TYPE="$(plutil -extract CFBundlePackageType raw -expect string "$RESOURCE_PLIST" 2>/dev/null)" \
        || fail "The resource bundle is missing a string CFBundlePackageType."
    [[ "$PACKAGE_TYPE" == "BNDL" ]] \
        || fail "The resource bundle package type must be BNDL."
    if plutil -extract CFBundleExecutable raw "$RESOURCE_PLIST" >/dev/null 2>&1; then
        fail "The resource bundle must not declare an executable."
    fi
    # The app's signature seals this codeless bundle; a signature of its own
    # would be stale after --prepare edits Info.plist.
    [[ ! -e "$2/Contents/_CodeSignature" ]] \
        || fail "The resource bundle must not carry its own code signature."
    [[ -d "$RESOURCES" && ! -L "$RESOURCES" ]] \
        || fail "The resource bundle has no Contents/Resources folder."
    SOURCE_RESOURCES="$(cd "$(dirname "$0")/../Sources/Louppe/Resources" && pwd)"
    # The build may re-encode catalogs (UTF-8, UTF-16 or binary), so compare
    # parsed content: every key, value, type and plural rule.
    PARSED_EQUAL='import json, subprocess, sys
def parsed(path):
    output = subprocess.run(["plutil", "-convert", "json", "-o", "-", path],
                            check=True, capture_output=True).stdout
    return json.dumps(json.loads(output), sort_keys=True, ensure_ascii=False)
sys.exit(0 if parsed(sys.argv[1]) == parsed(sys.argv[2]) else 1)'
    # Exact folder spelling: case-insensitive APFS would also open zh-hans.lproj.
    LOCALE_FOLDERS="$(ls -1 "$RESOURCES")"
    for locale in "${LOUPPE_LANGUAGES[@]}"; do
        grep -Fxq "$locale.lproj" <<< "$LOCALE_FOLDERS" \
            || fail "$locale.lproj is missing or misspelled."
        for catalog_name in Localizable.strings Localizable.stringsdict; do
            catalog="$RESOURCES/$locale.lproj/$catalog_name"
            [[ -f "$catalog" && ! -L "$catalog" ]] \
                || fail "$locale $catalog_name is missing."
            plutil -lint "$catalog" >/dev/null \
                || fail "$locale $catalog_name is malformed."
            if ! python3 -I -c "$PARSED_EQUAL" \
                "$SOURCE_RESOURCES/$locale.lproj/$catalog_name" "$catalog"; then
                fail "$locale $catalog_name differs from source."
            fi
        done
    done
fi
