#!/bin/zsh
# test.sh <simulator udid> <card folder> [xcodebuild test arguments…]
# Builds the app and its tests, runs them, and says how long each one took. It fails when a test fails,
# when nothing ran, and when a test was skipped that Tools/test-skips.txt does not name for this device.
#   Tools/test.sh <udid> card                                         everything, or on an iPad what Tools/pad-tests.txt names
#   Tools/test.sh <udid> card -only-testing:LouppeUITests/FlowTests   one suite
# OUT        folder for the build, the logs and the times (local.nosync/tests)
# NAME       name of this run (the simulator's udid)
# NOBUILD=1  runs what was built last
# SHOTS      folder for pictures of the screens. Without it none are taken.
setopt pipe_fail
[[ $# -ge 2 && -d $2 ]] || { print -u2 "usage: Tools/test.sh <simulator udid> <card folder> [xcodebuild test arguments…]\nTools/make-card.swift makes the card folder."; exit 64 }
sim=$1; card=${2:A}; shift 2
tools=${0:A:h}; root=${tools:h}; out=${OUT:-$root/local.nosync/tests}; mkdir -p $out; out=${out:A}; run=$out/${NAME:-$sim}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
export TEST_RUNNER_POCKET_CARD_FOLDER=$card
[[ -n ${SHOTS:-} ]] && export TEST_RUNNER_POCKET_SHOTS=${SHOTS:a}
xcode=(-project $root/Louppe.xcodeproj -scheme Louppe -destination "id=$sim" -derivedDataPath $out/build)

app=$out/build/Build/Products/Testing-iphonesimulator/Louppe.app
if [[ -z ${NOBUILD:-} ]]; then
  # Without the old app, NOBUILD=1 can't pass on it after a build that failed.
  xcodebuild build-for-testing $xcode > $run-build.log 2>&1 || { rm -rf $app; grep -E "error:" $run-build.log | sort -u | head -20; print "BUILD FAILED, see $run-build.log"; exit 1 }
fi

# Full access to the photos of the simulator, for the app and for the tests that add some. AccessTests asks afresh.
xcrun simctl bootstatus $sim -b > /dev/null || exit 1
# Most screens run the same code on both, so an iPad repeats only what can differ there.
if (( ! $# )) && [[ $(xcrun simctl getenv $sim SIMULATOR_MODEL_IDENTIFIER) == iPad* ]]; then set -- -only-testing:${(f)^"$(grep -v '^#' $tools/pad-tests.txt | cut -d' ' -f1)"}; fi
xcrun simctl install $sim $app || exit 1
for id in com.alexandermarkin.louppe com.alexandermarkin.louppe.uitests.xctrunner; do xcrun simctl privacy $sim grant photos $id || exit 1; done

rm -rf $run.xcresult
xcodebuild test-without-building $xcode -resultBundlePath $run.xcresult -test-timeouts-enabled YES -default-test-execution-time-allowance 600 "$@" > $run.log 2>&1
code=$?
xcrun simctl list devices -j > $run-devices.json
xcrun xcresulttool get test-results tests --path $run.xcresult > $run.json 2>> $run.log || print '{}' > $run.json
python3 - $run $sim $tools/test-skips.txt $code "$@" <<'P'
import json, pathlib, sys
run, sim, listed, code, *arguments = sys.argv[1:]
devices = json.load(open(run + "-devices.json"))["devices"]
device = "pad" if any(d["udid"] == sim and "iPad" in d["deviceTypeIdentifier"] for ds in devices.values() for d in ds) else "phone"
tests = []
def walk(node, bundle):
    if node["nodeType"].endswith("test bundle"): bundle = node["name"]
    if node["nodeType"] == "Test Case": tests.append((f"{bundle}/{node['nodeIdentifier'].removesuffix('()')}", node.get("result", "Unknown"), node.get("durationInSeconds", 0)))
    for child in node.get("children", []): walk(child, bundle)
for node in json.load(open(run + ".json")).get("testNodes", []): walk(node, "")
pathlib.Path(run + ".tsv").write_text("".join(f"{name}\t{result}\t{seconds:.1f}\n" for name, result, seconds in tests))

may = {line.split()[1] for line in open(listed) if line.strip() and line[0] != "#" and line.split()[0] in ("any", device)}
faults = [f"{result.upper()}  {name}" for name, result, _ in tests if result not in ("Passed", "Skipped")]
faults += [f"SKIPPED, and not in test-skips.txt for a {device}  {name}" for name, result, _ in tests if result == "Skipped" and name not in may]
ran = [test for test in tests if test[1] != "Skipped"]
if not ran: faults.append("NO TEST RAN")
for name in (a.removeprefix("-only-testing:") for a in arguments if a.startswith("-only-testing:")):
    if not any(test == name or test.startswith(name + "/") for test, *_ in tests): faults.append(f"NO SUCH TEST  {name}")
if code != "0" and not faults: faults.append(f"xcodebuild ended with {code}, see {run}.log")
for fault in faults: print(fault)
print(f"{len(ran)} ran on a {device} in {sum(t[2] for t in ran) / 60:.1f} min, {len(tests) - len(ran)} skipped, {len(faults)} faults. Times: {run}.tsv")
sys.exit(1 if faults else 0)
P
code=$?
rm -f $run-devices.json $run.json
exit $code
