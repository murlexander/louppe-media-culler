#!/bin/zsh
# archive.sh [--check] [output folder]: the App Store build, under the Mac app's bundle ID. Never uploads.
# --check builds unsigned and looks at what App Review looks at. Without it, Xcode signs and writes an .ipa.
set -eu
cd ${0:A:h:h}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
check=0; [[ ${1:-} == --check ]] && { check=1; shift }
out=${1:-$TMPDIR/louppe-ios-archive}; id=com.alexandermarkin.louppe; team=P6F95J4ZPA
[[ ! -e $out ]] || { print -u2 "$out exists already. Name another folder."; exit 1 }
(( check )) || [[ -z $(git status --porcelain) ]] || { print -u2 "Commit first, so that the build can be told apart."; exit 1 }
mkdir -p $out
common=(-project Pocket.xcodeproj -scheme Pocket -configuration Release -destination 'generic/platform=iOS'
        -derivedDataPath $out/build PRODUCT_BUNDLE_IDENTIFIER=$id
        CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD))   # Apple wants a higher number for every upload
if (( check )); then
  xcodebuild archive $common -archivePath $out/Louppe.xcarchive CODE_SIGNING_ALLOWED=NO > $out/build.log 2>&1 || { tail -40 $out/build.log; exit 1 }
else
  xcodebuild archive $common -archivePath $out/Louppe.xcarchive DEVELOPMENT_TEAM=$team -allowProvisioningUpdates > $out/build.log 2>&1 || { tail -40 $out/build.log; exit 1 }
fi

app=$out/Louppe.xcarchive/Products/Applications/Pocket.app; info=$app/Info.plist; failed=0
fact() { plutil -extract $1 raw $info 2>/dev/null || print missing }
want() { [[ $2 == $3 ]] && print "ok      $1: $2" || { print "WRONG   $1: $2, not $3"; failed=1 } }
want "bundle ID" "$(fact CFBundleIdentifier)" $id
want "name" "$(fact CFBundleDisplayName)" Louppe
want "export question answered" "$(fact ITSAppUsesNonExemptEncryption)" false
want "tips stay in the history" "$(fact SKIncludeConsumableInAppPurchaseHistory)" true
print "        version $(fact CFBundleShortVersionString) ($(fact CFBundleVersion)), iOS $(fact MinimumOSVersion) or later"
for key in NSPhotoLibraryUsageDescription NSCameraUsageDescription; do
  text=$(fact $key); [[ $text == Louppe\ * ]] && print "ok      $key" || { print "WRONG   $key: $text"; failed=1 }
done
[[ -f $app/PrivacyInfo.xcprivacy ]] && print "ok      privacy manifest" || { print "WRONG   no privacy manifest"; failed=1 }
[[ -f $app/Assets.car && $(fact CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName) == AppIcon ]] && print "ok      icon" || { print "WRONG   no icon"; failed=1 }
[[ -d $out/Louppe.xcarchive/dSYMs/Pocket.app.dSYM ]] && print "ok      crash symbols" || { print "WRONG   no crash symbols"; failed=1 }
# Read once, because grep -q would end strings early and pipefail would then hide what it found.
words=$(strings -a $app/Pocket)
[[ $words == *POCKET_* ]] && { print "WRONG   test switches are in the app"; failed=1 } || print "ok      no test switches"
[[ $words == *"Louppe Pocket"* ]] && { print "WRONG   the old name is in the app"; failed=1 } || print "ok      no old name"
(( failed )) && exit 1

if (( ! check )); then
  plist=$out/export.plist
  plutil -create xml1 $plist
  plutil -insert method -string app-store-connect $plist
  plutil -insert destination -string export $plist
  plutil -insert teamID -string $team $plist
  xcodebuild -exportArchive -archivePath $out/Louppe.xcarchive -exportPath $out/ipa -exportOptionsPlist $plist -allowProvisioningUpdates
fi
print "done: $out"
