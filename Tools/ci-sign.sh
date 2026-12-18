#!/bin/bash
# Only the hosted release runner may create or remove this temporary keychain.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted ]]
[[ ${GITHUB_REPOSITORY_ID:-} == 1495987929 && -n ${RUNNER_TEMP:-} ]]
keychain="$RUNNER_TEMP/croptack-signing.keychain-db"
if [[ ${1:-} == cleanup ]]; then
    if [[ -f "$keychain" ]]; then security delete-keychain "$keychain"; fi
    exit 0
fi
[[ ! -e "$keychain" ]]
: "${APPLE_CERTIFICATE_BASE64:?}" "${APPLE_CERTIFICATE_PASSWORD:?}" "${APPLE_TEAM_ID:?}"
: "${APPLE_ID:?}" "${APPLE_APP_SPECIFIC_PASSWORD:?}" "${NOTARY_PROFILE:?}"
[[ $APPLE_TEAM_ID =~ ^[A-Z0-9]{10}$ ]]
umask 077
p12=$(mktemp "$RUNNER_TEMP/croptack.XXXXXX")
trap 'unlink "$p12"' EXIT
password=$(openssl rand -hex 32)
printf '%s' "$APPLE_CERTIFICATE_BASE64" | base64 -D > "$p12"
unset APPLE_CERTIFICATE_BASE64
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$password" "$keychain"
# mktemp supplies a random suffix, so security cannot infer the file format.
security import "$p12" -f pkcs12 -k "$keychain" -P "$APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
unset APPLE_CERTIFICATE_PASSWORD
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"
identity=$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application:/ {print $2}')
[[ $identity =~ ^[A-Fa-f0-9]{40}$ ]]
security find-identity -v -p codesigning "$keychain" | grep -F "($APPLE_TEAM_ID)" >/dev/null
xcrun notarytool store-credentials "$NOTARY_PROFILE" --keychain "$keychain" \
    --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --validate
printf 'NOTARY_KEYCHAIN=%s\nSIGN_IDENTITY=%s\n' "$keychain" "$identity" >> "$GITHUB_ENV"
