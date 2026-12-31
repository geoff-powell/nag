#!/usr/bin/env bash
# Checks the iPhone and Mac snapshot tests against the committed goldens, or records new goldens.
#
# Usage: scripts/snapshot-tests.sh [ios|mac|all] [--record]
#
# Environment:
#   DERIVED_DATA  derived data path (default: build/snapshot-dd)
#   RESULTS       result bundles and failure images (default: build/snapshots)
#
# Goldens depend on the Xcode, simulator runtime and macOS versions. Record with the Xcode the Tests
# workflow uses (see SNAPSHOT_XCODE below). When a check fails, the reference, failure and difference
# images for each failing snapshot are in $RESULTS/<platform>-failures.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

SNAPSHOT_XCODE="27.2"
SIMULATOR_NAME="iPhone 18 Pro"
SIMULATOR_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
SIMULATOR_RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-2"

platform="all"
record=false
for arg in "$@"; do
    case "$arg" in
        ios | mac | all) platform="$arg" ;;
        --record) record=true ;;
        *) echo "Usage: scripts/snapshot-tests.sh [ios|mac|all] [--record]" >&2; exit 2 ;;
    esac
done

derived="${DERIVED_DATA:-build/snapshot-dd}"
results="${RESULTS:-build/snapshots}"
mkdir -p "$results"
results="$(cd "$results" && pwd)"

xcode="$(xcodebuild -version | awk 'NR == 1 { print $2 }')"
if [[ "$xcode" != "$SNAPSHOT_XCODE" ]]; then
    echo "warning: the goldens were recorded with Xcode $SNAPSHOT_XCODE, but this is Xcode $xcode. Expect differences." >&2
fi

if $record; then
    export TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all
fi

# The general iOS 27.2 runtime (24B8117), not the iPhone Duo one. Created if it doesn't exist yet.
simulator_udid() {
    local udid
    udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name, runtime = sys.argv[1:]
for d in json.load(sys.stdin)["devices"].get(runtime, []):
    if d["name"] == name:
        print(d["udid"]); break
' "$SIMULATOR_NAME" "$SIMULATOR_RUNTIME")"
    if [[ -z "$udid" ]]; then
        udid="$(xcrun simctl create "$SIMULATOR_NAME" "$SIMULATOR_TYPE" "$SIMULATOR_RUNTIME")"
    fi
    echo "$udid"
}

# Liquid Glass adds noise that changes from frame to frame. Reduce Transparency draws it opaque, so
# renders repeat exactly. The setting is read at boot, so the simulator restarts if it changes.
reduce_transparency() {
    local udid="$1"
    if [[ "$(xcrun simctl spawn "$udid" defaults read com.apple.Accessibility EnhancedBackgroundContrastEnabled 2>/dev/null)" != 1 ]]; then
        xcrun simctl boot "$udid" 2>/dev/null || true
        xcrun simctl bootstatus "$udid" -b >/dev/null
        xcrun simctl spawn "$udid" defaults write com.apple.Accessibility EnhancedBackgroundContrastEnabled -bool true
        xcrun simctl shutdown "$udid"
    fi
}

# Runs one platform's suite. Returns non-zero if the tests failed (always the case when recording).
run() {
    local name="$1" scheme="$2" destination="$3"
    shift 3
    local bundle="$results/$name.xcresult"
    rm -rf "$bundle" "$results/$name-failures"

    echo "Building ${scheme}…"
    xcodebuild build-for-testing -project Nag.xcodeproj -scheme "$scheme" -destination "$destination" \
        -derivedDataPath "$derived" "$@" -quiet

    echo "Running ${scheme}…"
    local status=0
    xcodebuild test-without-building -project Nag.xcodeproj -scheme "$scheme" -destination "$destination" \
        -derivedDataPath "$derived" -resultBundlePath "$bundle" "$@" -quiet || status=$?

    if $record; then
        echo "Recorded $name goldens. Review them with git status and git diff before committing."
    elif [[ $status -ne 0 ]]; then
        export_failures "$bundle" "$results/$name-failures"
        echo "$name snapshots differ. Reference, failure and difference images: $results/$name-failures" >&2
    fi
    return $status
}

# Copies each failing snapshot's reference, failure and difference images out of the result bundle, named
# after the test and variant, e.g. LocksSnapshotTests-testUnlock-dark-difference.png.
export_failures() {
    local bundle="$1" out="$2" raw
    raw="$(mktemp -d)"
    mkdir -p "$out"
    xcrun xcresulttool export attachments --path "$bundle" --output-path "$raw" >/dev/null || return 0
    xcrun xcresulttool get test-results tests --path "$bundle" >"$raw/tests.json" || return 0
    python3 - "$raw" "$out" <<'EOF'
import json, os, re, shutil, sys
raw, out = sys.argv[1:]

# Each test's failing variants, in the order the test checked them.
variants = {}
def collect(node):
    if node.get("nodeType") == "Test Case":
        messages = [child.get("name", "") for child in node.get("children", []) if child.get("nodeType") == "Failure Message"]
        variants[node["nodeIdentifier"]] = [m.group(1) for m in map(re.compile(r'Snapshot "([^"]+)" does not match').search, messages) if m]
    for child in node.get("children", []):
        collect(child)
for node in json.load(open(os.path.join(raw, "tests.json")))["testNodes"]:
    collect(node)

for test in json.load(open(os.path.join(raw, "manifest.json"))):
    groups = {}
    for attachment in test["attachments"]:
        image = re.match(r"(reference|failure|difference)_\d+_(.+)\.png$", attachment["suggestedHumanReadableName"])
        if image:
            group = groups.setdefault(image.group(2), {"time": attachment.get("timestamp", 0), "images": []})
            group["images"].append((image.group(1), os.path.join(raw, attachment["exportedFileName"])))
    ordered = sorted(groups.values(), key=lambda group: group["time"])
    names = variants.get(test["testIdentifier"], [])
    prefix = re.sub(r"[^A-Za-z0-9]+", "-", test["testIdentifier"]).strip("-")
    for index, group in enumerate(ordered):
        variant = names[index] if len(names) == len(ordered) else str(index + 1)
        for kind, path in group["images"]:
            shutil.copy(path, os.path.join(out, f"{prefix}-{variant}-{kind}.png"))
EOF
    rm -rf "$raw"
}

failed=0
if [[ "$platform" == ios || "$platform" == all ]]; then
    udid="$(simulator_udid)"
    reduce_transparency "$udid"
    run ios NagSnapshotTests "id=$udid" CODE_SIGNING_ALLOWED=NO || failed=1
fi
if [[ "$platform" == mac || "$platform" == all ]]; then
    # Signed ad hoc, like the Mac UI tests: no team needed, and the tests stay off iCloud.
    run mac NagMacSnapshotTests "platform=macOS,arch=arm64" \
        NAG_MAC_SIGN_IDENTITY=- NAG_MAC_CODE_SIGN_STYLE=Manual \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= || failed=1
fi

if $record; then exit 0; fi
exit $failed
