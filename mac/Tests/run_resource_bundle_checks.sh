#!/bin/zsh
# Disposable regression for the SwiftPM resource bundle's metadata and catalogs.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/lib/release.sh
HELPER="$PWD/Scripts/resource_bundle_metadata.sh"
CHECK_ROOT="$(mktemp -d /private/tmp/Louppe-resource-bundle-tests.XXXXXX)"
trap 'rm -rf "$CHECK_ROOT"' EXIT
SOURCE_RESOURCES="Sources/Louppe/Resources"
RESOURCE_BUNDLE="$CHECK_ROOT/Louppe_Louppe.bundle"
RESOURCES="$RESOURCE_BUNDLE/Contents/Resources"
RESOURCE_PLIST="$RESOURCE_BUNDLE/Contents/Info.plist"
mkdir -p "$RESOURCES"
# What SwiftPM's default backend generates in a checkout folder named "app".
cat > "$RESOURCE_PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleIdentifier</key><string>app.Louppe.resources</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>Louppe_Louppe</string>
<key>CFBundlePackageType</key><string>BNDL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
for locale in "${LOUPPE_LANGUAGES[@]}"; do
    mkdir -p "$RESOURCES/$locale.lproj"
    cp "$SOURCE_RESOURCES/$locale.lproj/Localizable.strings" \
        "$SOURCE_RESOURCES/$locale.lproj/Localizable.stringsdict" "$RESOURCES/$locale.lproj/"
done
restore_catalog() {
    cp "$SOURCE_RESOURCES/$1.lproj/$2" "$RESOURCES/$1.lproj/$2"
}
expect_rejection() {
    local label="$1" expected="$2"
    if "$HELPER" --verify "$RESOURCE_BUNDLE" > "$CHECK_ROOT/rejection.log" 2>&1; then
        echo "Unexpectedly accepted $label." >&2
        exit 1
    fi
    grep -Fq "$expected" "$CHECK_ROOT/rejection.log" || {
        cat "$CHECK_ROOT/rejection.log" >&2
        exit 1
    }
    echo "Passed: $label refused"
}
expect_rejection 'folder-derived SwiftPM identifier' 'identifier must be'
cp "$RESOURCE_PLIST" "$CHECK_ROOT/generated.plist"
plutil -remove CFBundleIdentifier "$RESOURCE_PLIST"
expect_rejection 'bundle without identifier' 'missing a string CFBundleIdentifier'
cp "$CHECK_ROOT/generated.plist" "$RESOURCE_PLIST"
cp "$RESOURCES/en.lproj/Localizable.strings" "$CHECK_ROOT/original.strings"
"$HELPER" --prepare "$RESOURCE_BUNDLE"
"$HELPER" --verify "$RESOURCE_BUNDLE"
[[ "$(plutil -extract CFBundleDevelopmentRegion raw "$RESOURCE_PLIST")" == "en" ]]
[[ "$(plutil -extract CFBundleName raw "$RESOURCE_PLIST")" == "Louppe_Louppe" ]]
[[ "$(plutil -extract CFBundlePackageType raw "$RESOURCE_PLIST")" == "BNDL" ]]
cmp -s "$CHECK_ROOT/original.strings" "$RESOURCES/en.lproj/Localizable.strings"
cp "$RESOURCE_PLIST" "$CHECK_ROOT/prepared.plist"
"$HELPER" --prepare "$RESOURCE_BUNDLE"
cmp -s "$CHECK_ROOT/prepared.plist" "$RESOURCE_PLIST"
echo 'Passed: identifier prepared; generated metadata and catalogs preserved; repeat is stable'
plutil -replace CFBundleIdentifier -string 'com.example.wrong' "$RESOURCE_PLIST"
expect_rejection 'wrong resource identifier' 'identifier must be'
plutil -replace CFBundleIdentifier -string '' "$RESOURCE_PLIST"
expect_rejection 'empty resource identifier' 'identifier must be'
plutil -replace CFBundleIdentifier -integer 12 "$RESOURCE_PLIST"
expect_rejection 'non-string resource identifier' 'missing a string CFBundleIdentifier'
cp "$CHECK_ROOT/prepared.plist" "$RESOURCE_PLIST"
plutil -replace CFBundlePackageType -string 'APPL' "$RESOURCE_PLIST"
expect_rejection 'application package type' 'package type must be BNDL'
cp "$CHECK_ROOT/prepared.plist" "$RESOURCE_PLIST"
plutil -insert CFBundleExecutable -string 'Louppe' "$RESOURCE_PLIST"
expect_rejection 'resource bundle with an executable' 'must not declare an executable'
cp "$CHECK_ROOT/prepared.plist" "$RESOURCE_PLIST"
mkdir "$RESOURCE_BUNDLE/Contents/_CodeSignature"
expect_rejection 'resource bundle with its own signature' 'must not carry its own code signature'
rmdir "$RESOURCE_BUNDLE/Contents/_CodeSignature"
mv "$RESOURCES" "$CHECK_ROOT/Resources-moved"
expect_rejection 'bundle without Contents/Resources' 'no Contents/Resources folder'
mv "$CHECK_ROOT/Resources-moved" "$RESOURCES"
print -r -- 'not a plist' > "$RESOURCE_PLIST"
expect_rejection 'malformed resource metadata' 'Info.plist is malformed'
rm "$RESOURCE_PLIST"
expect_rejection 'flat bundle without Contents/Info.plist' 'no regular Contents/Info.plist'
# The release verifier calls this same --verify path for both packaged apps.
cp "$CHECK_ROOT/prepared.plist" "$RESOURCE_PLIST"
"$HELPER" --verify "$RESOURCE_BUNDLE"

rm "$RESOURCES/es.lproj/Localizable.stringsdict"
expect_rejection 'missing Spanish plural catalog' 'es Localizable.stringsdict is missing'
restore_catalog es Localizable.stringsdict
rm "$RESOURCES/hi.lproj/Localizable.strings"
expect_rejection 'missing Hindi strings catalog' 'hi Localizable.strings is missing'
restore_catalog hi Localizable.strings
mv "$RESOURCES/zh-Hans.lproj" "$RESOURCES/zh-hans.lproj"
expect_rejection 'lower-cased Chinese folder' 'zh-Hans.lproj is missing or misspelled'
mv "$RESOURCES/zh-hans.lproj" "$RESOURCES/zh-Hans.lproj"
print -r -- 'not a plist' > "$RESOURCES/ar.lproj/Localizable.stringsdict"
expect_rejection 'malformed Arabic plural catalog' 'ar Localizable.stringsdict is malformed'
restore_catalog ar Localizable.stringsdict
cat > "$RESOURCES/pt.lproj/Localizable.stringsdict" <<'PLURAL'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict/></plist>
PLURAL
expect_rejection 'valid Portuguese plist without plural keys' 'pt Localizable.stringsdict differs from source'
restore_catalog pt Localizable.stringsdict
"$HELPER" --verify "$RESOURCE_BUNDLE"

# Re-encoded catalogs with identical content are accepted.
plutil -convert binary1 "$RESOURCES/es.lproj/Localizable.strings"
plutil -convert binary1 "$RESOURCES/ar.lproj/Localizable.stringsdict"
iconv -f UTF-8 -t UTF-16 "$SOURCE_RESOURCES/hi.lproj/Localizable.strings" \
    > "$RESOURCES/hi.lproj/Localizable.strings"
plutil -convert xml1 "$RESOURCES/zh-Hans.lproj/Localizable.stringsdict"
cmp -s "$SOURCE_RESOURCES/es.lproj/Localizable.strings" "$RESOURCES/es.lproj/Localizable.strings" \
    && { echo 'The Spanish catalog was not re-encoded.' >&2; exit 1; }
cmp -s "$SOURCE_RESOURCES/hi.lproj/Localizable.strings" "$RESOURCES/hi.lproj/Localizable.strings" \
    && { echo 'The Hindi catalog was not re-encoded.' >&2; exit 1; }
"$HELPER" --verify "$RESOURCE_BUNDLE"
echo 'Passed: binary and UTF-16 re-encodings of unchanged catalogs accepted'

# A changed translation or value type is refused, whatever the encoding.
plutil -replace 'Date grouping' -string 'Agrupar por fecha' "$RESOURCES/es.lproj/Localizable.strings"
expect_rejection 'changed Spanish translation' 'es Localizable.strings differs from source'
restore_catalog es Localizable.strings
plutil -replace '%lld minutes.count1.one' -string 'دقيقة' "$RESOURCES/ar.lproj/Localizable.stringsdict"
expect_rejection 'changed Arabic plural form' 'ar Localizable.stringsdict differs from source'
restore_catalog ar Localizable.stringsdict
plutil -remove '%lld minutes.count1.zero' "$RESOURCES/ar.lproj/Localizable.stringsdict"
expect_rejection 'lost Arabic plural rule' 'ar Localizable.stringsdict differs from source'
restore_catalog ar Localizable.stringsdict
plutil -replace '%lld minutes.count1.NSStringFormatValueTypeKey' -integer 1 \
    "$RESOURCES/ar.lproj/Localizable.stringsdict"
expect_rejection 'changed Arabic value type' 'ar Localizable.stringsdict differs from source'
restore_catalog ar Localizable.stringsdict
"$HELPER" --verify "$RESOURCE_BUNDLE"
echo 'Passed: all six locales match source in both catalogs, including keys, types and plural rules'
echo 'All resource-bundle checks passed.'
