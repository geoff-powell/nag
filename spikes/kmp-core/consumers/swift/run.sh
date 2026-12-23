#!/bin/sh
# Builds the prototype's XCFramework, copies it into this package and runs the Swift consumer.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
(cd "$here/../.." && ./gradlew --quiet assembleNagRulesReleaseXCFramework)
rm -rf "$here/NagRules.xcframework"
cp -R "$here/../../build/XCFrameworks/release/NagRules.xcframework" "$here/"
swift run --package-path "$here" -c release NagRulesConsumer
