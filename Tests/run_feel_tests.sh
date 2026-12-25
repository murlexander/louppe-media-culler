#!/bin/zsh
# How Louppe feels: input to pixels and main-thread work per frame, in the
# composed window, offscreen. See Docs/SPEED_TESTS.md.
#   run_feel_tests.sh build                    optimized test bundle for this checkout
#   run_feel_tests.sh run [bundle]             one round (builds first without a bundle)
#   run_feel_tests.sh compare A.xctest B.xctest  interleaved rounds, then compare_feel.py
#   run_feel_tests.sh launch [bundle]          the app beside that bundle: start to window, start to Ready
#   run_feel_tests.sh app A.xctest [B.xctest]  input in the whole running app beside each bundle, interleaved
# LOUPPE_FEEL_MODE=quick (17,000 files, no cull or pointer) or full (both folders, every path, more samples)
# LOUPPE_FEEL_PATHS=open,scroll,pointer,step,zoom,mark,cull,filter,view  LOUPPE_FEEL_FOLDERS=small,archive,exports
# LOUPPE_FEEL_ROUNDS=5  LOUPPE_FEEL_OUTPUT=<folder>
set -euo pipefail
cd "$(dirname "$0")/.."
source "$PWD/Scripts/lib/xcode_env.sh"
perf="$HOME/.louppe-perf"
lock="${LOUPPE_FEEL_LOCK:-$perf/measure.lock}"
scratch="${LOUPPE_RELEASE_SCRATCH_PATH}-speed"
bundle="$scratch/out/Products/Release/LouppeTests.xctest"
output="${LOUPPE_FEEL_OUTPUT:-$perf/results/feel-$(date +%Y%m%d-%H%M%S)}"
command="${1:-run}"
export LOUPPE_FEEL_MODE="${LOUPPE_FEEL_MODE:-quick}"
if [[ "$LOUPPE_FEEL_MODE" == full ]]; then
    folders="${LOUPPE_FEEL_FOLDERS:-small,archive}"
else
    folders="${LOUPPE_FEEL_FOLDERS:-archive}"
    [[ "$command" != app ]] || folders="${LOUPPE_FEEL_FOLDERS:-small,archive}"
    export LOUPPE_FEEL_PATHS="${LOUPPE_FEEL_PATHS:-open,scroll,step,zoom,mark,filter,view}"
fi

build() {
    # The same optimized products as run_speed_tests.sh; without its folder the test skips.
    env -u LOUPPE_FEEL_FOLDER swift test --disable-keychain --scratch-path "$scratch" -c release \
        -Xswiftc -DLOUPPE_TEST_SEAMS --filter LouppeSpeedFeelTests
    print "Bundle: $bundle"
}

load() { sysctl -n vm.loadavg | awk '{print $2}'; }

# One process per folder, so neither run's caches or footprint reach the other.
round() {
    local product="$1" results="$2" folder
    local thumbnails="$perf/feel/thumbnails/$(shasum "$product/Contents/MacOS/LouppeTests" | cut -c1-8)"
    mkdir -p "$results"
    for folder in ${(s:,:)folders}; do
        local work="$perf/feel/run-$$" source="$perf/feel/$folder" log="$results/$folder.log" before after
        [[ -d "$source" ]] || { print -u2 "No fixture $source"; return 1; }
        mkdir -p "$work/Library/Preferences"
        before="$(load)"
        ps -Aceo pcpu,comm -r | sed -n 2,6p > "$results/$folder.busy"
        # A private home on top of the test's own cache, settings and journal folders.
        env CFFIXED_USER_HOME="$work" LOUPPE_BACKGROUND_LAUNCH=1 \
            DYLD_FRAMEWORK_PATH="${product:h}" LOUPPE_FEEL_FOLDER="$source" LOUPPE_FEEL_OUTPUT="$results/$folder.json" \
            LOUPPE_FEEL_THUMBNAILS="$thumbnails/$folder" \
            "$DEVELOPER_DIR/usr/bin/xctest" -XCTest LouppeTests.LouppeSpeedFeelTests/testFeel "$product" > "$log" 2>&1 \
            || { grep -E "error:|Fatal|^FEEL" "$log" | head -5 >&2; print -u2 "Failed: $log"; rm -rf "$work"; find "$source" -name ".louppe_session*" -delete; return 1; }
        after="$(load)"
        # The preferences daemon ignores the private home and leaves an empty file per run.
        rm -f "$HOME"/Library/Preferences/LouppeFeel-*.plist(N)
        print "$before $after" > "$results/$folder.load"
        rm -rf "$work"
        find "$source" -name ".louppe_session*" -delete
        unchanged "$folder"
    done
}

# Culling must never touch a photo; the fixture's clones all keep their made-up dates.
unchanged() {
    [[ -z "$(find "$perf/feel/$1" -type f -newer "$perf/feel/$1.version" -print -quit)" ]] \
        || { print -u2 "A fixture file changed in $perf/feel/$1"; return 1; }
}

id="com.alexandermarkin.louppe.feel"

# Puts the built executable in a throwaway bundle with its own identifier. The
# review flag keeps Sparkle off; the private home keeps caches and journals apart.
stage_app() {
    local products="${1:h}" stage="$2"
    local contents="$stage/LouppeFeel.app/Contents"
    mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Resources"
    cp -c "$products/Louppe" "$contents/MacOS/"
    cp -cR "$products/Sparkle.framework" "$contents/Frameworks/"
    cp -cR "$products/Louppe_Louppe.bundle" "$contents/Resources/"
    plutil -create xml1 "$contents/Info.plist"
    plutil -insert CFBundleExecutable -string Louppe "$contents/Info.plist"
    plutil -insert CFBundleIdentifier -string "$id" "$contents/Info.plist"
    plutil -insert CFBundlePackageType -string APPL "$contents/Info.plist"
    plutil -insert LouppeReviewBuild -bool true "$contents/Info.plist"
    # An agent app has no Dock icon and never becomes active by itself.
    [[ -z "${3:-}" ]] || plutil -insert LSUIElement -bool true "$contents/Info.plist"
    codesign --force --deep --sign - "$stage/LouppeFeel.app" 2>/dev/null
}

# The preferences daemon ignores the private home.
forget_preferences() {
    defaults delete "$id" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/Preferences/$id.plist"
}

launch() {
    local results="$2" stage="$perf/feel/launch-$$" folder arguments=() code=0
    mkdir -p "$results"
    stage_app "$1" "$stage"
    xcrun swiftc -O Tests/measure_launch.swift -o "$stage/measure"
    for folder in small archive; do arguments+=("$folder=$perf/feel/$folder"); done
    "$stage/measure" "$stage/LouppeFeel.app" "${LOUPPE_FEEL_LAUNCHES:-5}" "$results/launch.json" $arguments || code=$?
    rm -rf "$stage"
    forget_preferences
    find "$perf/feel/small" "$perf/feel/archive" -name ".louppe_session*" -delete
    return $code
}

# One launch of a staged app on one folder. AppFeelDriver drives it and quits it
# the normal way. Its windows are invisible and the app never becomes active.
drive_app() {
    local stage="$1" folder="$2" plan="$3" results="$4" home="$1/home-$2" pid
    mkdir -p "$results" "$home/Library/Preferences"
    # Caches stay from launch to launch. Settings and the backup of the last decisions don't.
    forget_preferences
    rm -rf "$home/Library/Application Support"
    env CFFIXED_USER_HOME="$home" LOUPPE_BACKGROUND_LAUNCH=1 LOUPPE_APP_DRIVER="$plan" LOUPPE_APP_OUTPUT="$results/$folder.json" \
        "$stage/LouppeFeel.app/Contents/MacOS/Louppe" -AppleLanguages "(en)" -openFolder "$perf/feel/$folder" \
        > "$results/$folder.log" 2>&1 &
    pid=$!
    for (( second = 0; second < 180; second++ )); do kill -0 $pid 2>/dev/null || break; sleep 1; done
    # Never forced: the app may still be saving. Its files stay for a look.
    ! kill -0 $pid 2>/dev/null || { print -u2 "The driven app $pid has not quit after 3 minutes. Quit it and remove ${stage:h}."; return 2; }
    wait $pid || { print -u2 "The driven app failed: $results/$folder.log"; return 1; }
    find "$perf/feel/$folder" -name ".louppe_session*" -delete
    unchanged "$folder"
    [[ -s "$results/$folder.json" ]] || { print -u2 "No results, $folder: $(cat "$results/$folder.json.failure" 2>/dev/null)"; return 1; }
}

app() {
    local stage="$perf/feel/app-$$" sides=(A) side folder order results before code
    [[ -z "${2:-}" ]] || sides=(A B)
    # Not `( … ) || code=$?`, which would switch `set -e` off inside.
    set +e
    (
        set -e
        stage_app "$1" "$stage/A" agent
        [[ -z "${2:-}" ]] || stage_app "$2" "$stage/B" agent
        # Fills each side's thumbnails and metadata index.
        for side in $sides; do
            for folder in ${(s:,:)folders}; do drive_app "$stage/$side" "$folder" open "$output/warm-up/$side"; done
        done
        for (( n = 1; n <= ${LOUPPE_FEEL_ROUNDS:-5}; n++ )); do
            if (( n % 2 )); then order=($sides); else order=(${(Oa)sides}); fi
            for side in $order; do
                print "Round $n, app $side"
                results="$output/$side/$n"
                mkdir -p "$results"
                for folder in ${(s:,:)folders}; do
                    before="$(load)"
                    ps -Aceo pcpu,comm -r | sed -n 2,6p > "$results/$folder.busy"
                    drive_app "$stage/$side" "$folder" feel "$results"
                    print "$before $(load)" > "$results/$folder.load"
                done
            done
        done
    )
    code=$?
    set -e
    if (( code != 2 )); then rm -rf "$stage"; forget_preferences; fi
    for folder in ${(s:,:)folders}; do find "$perf/feel/$folder" -name ".louppe_session*" -delete; done
    return $code
}

[[ "$command" == build ]] && { build; exit; }
[[ "$command" == (run|launch) && -z "${2:-}" ]] && build > /dev/null
[[ "$command" == (run|compare|launch|app) ]] || { print -u2 "Unknown command $command"; exit 1; }
python3 Tests/make_feel_fixture.py
until mkdir "$lock" 2>/dev/null; do print "Waiting for $lock"; sleep 15; done
# The parent only waits and unlocks. zsh runs neither an EXIT trap nor `always`
# when `set -e` ends the script inside a function, so a failed round would keep the lock.
trap : INT TERM HUP
set +e
(
    set -e
    trap - INT TERM HUP
    case "$command" in
        run) round "${2:-$bundle}" "$output" ;;
        launch) launch "${2:-$bundle}" "$output" ;;
        app) app "$2" "${3:-}" ;;
        compare)
            for (( n = 1; n <= ${LOUPPE_FEEL_ROUNDS:-5}; n++ )); do
                # ABBA: a slow drift lands on both builds.
                if (( n % 2 )); then order=(A B); else order=(B A); fi
                for side in $order; do
                    [[ $side == A ]] && product="$2" || product="$3"
                    print "Round $n, build $side"
                    round "$product" "$output/$side/$n"
                done
            done ;;
    esac
)
result=$?
rmdir "$lock"
(( result == 0 )) || exit $result
set -e
if [[ "$command" == compare || ( "$command" == app && -n "${3:-}" ) ]]; then python3 Tests/compare_feel.py "$output/A" "$output/B"; elif [[ "$command" == app ]]; then python3 Tests/compare_feel.py "$output/A"
else python3 Tests/compare_feel.py "$output"; fi
print "Results: $output"
