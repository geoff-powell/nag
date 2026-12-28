#!/usr/bin/env bash
# Writes the Sparkle appcast that installed copies of the Mac app read to find updates.
#
#   scripts/make-appcast.sh <zip> <version> <build> <download-url> <release-url> <output>
#
# Needs Sparkle's sign_update (the Sparkle release tarball's bin folder) and the update signing key:
#   SPARKLE_BIN              folder that holds sign_update
#   SPARKLE_ED_PRIVATE_KEY   the private key's text, from `generate_keys -x` (CI keeps it in a secret)
#   SPARKLE_KEY_FILE         the same key as a file, instead of SPARKLE_ED_PRIVATE_KEY
#
# The appcast lists only the latest build. Sparkle checks the zip against
# the public key (SUPublicEDKey) in the app's Info.plist, so a download that isn't signed with this key
# is rejected.
set -euo pipefail

if [[ $# -ne 6 ]]; then
    sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 1
fi
zip="$1" version="$2" build="$3" url="$4" notes="$5" output="$6"
: "${SPARKLE_BIN:?Set SPARKLE_BIN to the folder that holds sign_update}"

key_file="${SPARKLE_KEY_FILE:-}"
if [[ -z "$key_file" ]]; then
    : "${SPARKLE_ED_PRIVATE_KEY:?Set SPARKLE_ED_PRIVATE_KEY or SPARKLE_KEY_FILE}"
    key_file="$(mktemp)"
    trap 'rm -f "$key_file"' EXIT
    (umask 077 && printf '%s' "$SPARKLE_ED_PRIVATE_KEY" > "$key_file")
fi

# Prints: sparkle:edSignature="…" length="…"
signature="$("$SPARKLE_BIN/sign_update" --ed-key-file "$key_file" "$zip")"
minimum="$(awk -F' *= *' '$1 == "MACOSX_DEPLOYMENT_TARGET" { print $2 }' "$(dirname "$0")/../Config/Base.xcconfig")"
published="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

cat > "$output" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Nag for Mac</title>
        <item>
            <title>Nag $version</title>
            <link>$notes</link>
            <sparkle:version>$build</sparkle:version>
            <sparkle:shortVersionString>$version</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
            <pubDate>$published</pubDate>
            <enclosure url="$url" $signature type="application/octet-stream"/>
        </item>
    </channel>
</rss>
XML
echo "Wrote $output for Nag $version ($build)."
