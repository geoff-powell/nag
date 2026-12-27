# shellcheck shell=bash
# shellcheck disable=SC2034 # xcode_auth is used by the scripts that source this file
# Shared helpers for the release scripts. Sourced, not run.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root" || exit 1

xcconfig_value() {
    awk -F' *= *' -v key="$1" '$1 == key { print $2 }' Config/Signing.xcconfig Config/Base.xcconfig | head -1
}

team_id() {
    local team
    team="$(xcconfig_value DEVELOPMENT_TEAM)"
    if [[ -z "$team" ]]; then
        echo "Set DEVELOPMENT_TEAM in Config/Signing.xcconfig first." >&2
        exit 1
    fi
    echo "$team"
}

marketing_version() {
    xcconfig_value MARKETING_VERSION
}

# Leave room above the old date-based CI numbers and reserve 99 attempts per run.
deploy_build_number() {
    local run="$1" attempt="$2"
    if [[ ! "$run" =~ ^[1-9][0-9]{0,7}$ || ! "$attempt" =~ ^[1-9][0-9]?$ ]]; then
        echo "Invalid Actions run number or attempt: $run / $attempt" >&2
        return 1
    fi
    local build=$((4000000 + 100 * run + attempt))
    if (( build > 2100000000 )); then
        echo "Deploy build number exceeds the Android versionCode limit: $build" >&2
        return 1
    fi
    echo "$build"
}

# Local fallback is minutes since 2020 UTC. Use NAG_BUILD_NUMBER for uploads after a CI deploy.
# CI passes its build number to both Apple build scripts through NAG_BUILD_NUMBER.
next_build_number() {
    if [[ -n "${NAG_BUILD_NUMBER:-}" ]]; then
        echo "$NAG_BUILD_NUMBER"
        return
    fi
    echo $(( ($(date -u +%s) - 1577836800) / 60 ))
}

# Writes an export options plist. Usage: write_export_options <file> <method> <destination>
write_export_options() {
    local file="$1" method="$2" destination="$3"
    plutil -create xml1 "$file"
    plutil -insert method -string "$method" "$file"
    plutil -insert destination -string "$destination" "$file"
    plutil -insert teamID -string "$(team_id)" "$file"
    plutil -insert signingStyle -string automatic "$file"
    if [[ "$method" == "app-store-connect" ]]; then
        plutil -insert uploadSymbols -bool true "$file"
        plutil -insert manageAppVersionAndBuildNumber -bool false "$file"
    fi
}

# Runs xcodebuild, keeping the full log and printing only errors, warnings and the result.
run_xcodebuild() {
    local log="$1"
    shift
    echo "  xcodebuild $*" | cut -c1-160
    xcodebuild "$@" > "$log" 2>&1 || {
        grep -E "error:|\*\* .* FAILED \*\*" "$log" | sort -u | head -30 >&2
        echo "Failed. Full log: $log" >&2
        return 1
    }
    grep -E "warning: |\*\* .* SUCCEEDED \*\*" "$log" | grep -v appintents | sort -u | head -20 || true
}

require_clean_tree() {
    if [[ -n "$(git status --porcelain)" ]]; then
        echo "Commit or stash your changes first, so the release matches a commit." >&2
        exit 1
    fi
}

# On CI there's no Apple ID signed in to Xcode, so xcodebuild and notarytool authenticate with an
# App Store Connect API key instead. Set all three to use it:
#   ASC_KEY_PATH (the .p8 file), ASC_KEY_ID, ASC_ISSUER_ID
xcode_auth=()
if [[ -n "${ASC_KEY_PATH:-}" ]]; then
    : "${ASC_KEY_ID:?ASC_KEY_ID is required with ASC_KEY_PATH}" "${ASC_ISSUER_ID:?ASC_ISSUER_ID is required with ASC_KEY_PATH}"
    xcode_auth=(
        -authenticationKeyPath "$ASC_KEY_PATH"
        -authenticationKeyID "$ASC_KEY_ID"
        -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    )
fi
