#!/bin/bash
set +x
set -euo pipefail
umask 077

signing_value="${ALCOVE_UPDATE_SIGNING_KEY:?Configure Alcove’s release signing key before publishing this tag.}"
unset ALCOVE_UPDATE_SIGNING_KEY
cd "$(dirname "$0")/.."
tag="$1"
commit="$2"
dist="$3"
output="$4"
update_product="${5:-dev.openbrowser.mac}"
expected_tag=$(/usr/libexec/PlistBuddy -c 'Print AlcoveReleaseTag' scripts/Info.plist)
public_key=$(/usr/libexec/PlistBuddy -c 'Print AlcoveUpdateSigningPublicKey' scripts/Info.plist)
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' scripts/Info.plist)
test -n "$public_key"
case "$update_product" in
    dev.openbrowser.mac) stem="$dist/Alcove-$version-universal-unsigned-preview" ;;
    dev.openbrowser.chromium-preview) stem="$dist/AlcoveChromium-$version-arm64-preview" ;;
    dev.openbrowser.chromium-derived-preview)
        number='(0|[1-9][0-9]*)'
        source_tag_pattern="^v${number}\.${number}\.${number}-preview\.${number}$"
        preview_number="${expected_tag##*.}"
        if [[ ! "$expected_tag" =~ $source_tag_pattern || "$expected_tag" != "v$version-preview.$preview_number" ]]; then
            printf 'Invalid source preview version or tag\n' >&2
            exit 1
        fi
        expected_tag="v$version-chromium-derived-preview.$preview_number"
        stem="$dist/AlcoveChromiumDerived-$version-arm64-preview"
        ;;
    *) printf 'Unsupported update product\n' >&2; exit 1 ;;
esac
test "$tag" = "$expected_tag"
test -s "$stem.dmg"
test -s "$stem.zip"
(cd "$dist" && shasum -a 256 -c SHA256SUMS.txt)

scratch=$(mktemp -d "${TMPDIR:-/tmp}/alcove-release-key.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
printf '%s' "$signing_value" | /usr/bin/base64 -D > "$scratch/key"
unset signing_value
ALCOVE_EXPECTED_UPDATE_SIGNING_PUBLIC_KEY="$public_key" ./scripts/sign-update-manifest.sh \
    --product "$update_product" "$tag" "$commit" "$scratch/key" "$output" "$stem.dmg" "$stem.zip"
