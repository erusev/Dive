#!/usr/bin/env bash
# Builds build/Dive.app and signs it with a stable identity.
#
# macOS keys Accessibility, Screen Recording and Microphone grants to the app's code signature.
# An ad-hoc signature changes on every build, so the grants would reset each time; signing with the
# same certificate every time keeps them.
#
# Usage: scripts/build_app.sh [--debug]
# Env:   DIVE_SIGN_IDENTITY  signing identity (name or SHA-1); default: the first "Apple Development" one

set -o errexit
set -o nounset
set -o pipefail
if [[ "${TRACE-0}" == "1" ]]; then set -o xtrace; fi

if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

cd "$(dirname "$0")/.."

configuration="release"
if [[ "${1-}" == "--debug" ]]; then configuration="debug"; fi

identity="${DIVE_SIGN_IDENTITY-}"
if [[ -z "${identity}" ]]; then
    # e.g. `  1) FAFE7A... "Apple Development: Name (TEAMID)"` -> the SHA-1
    identity="$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')"
fi
if [[ -z "${identity}" ]]; then
    echo "No signing identity found. Set DIVE_SIGN_IDENTITY to a code-signing certificate (an Apple Development one, or a self-signed one made in Keychain Access)." >&2
    exit 1
fi

swift build --configuration "${configuration}" --product Dive

app="build/Dive.app"
rm -rf "${app}"
mkdir -p "${app}/Contents/MacOS"
cp "$(swift build --configuration "${configuration}" --show-bin-path)/Dive" "${app}/Contents/MacOS/Dive"
cp Resources/Info.plist "${app}/Contents/Info.plist"
# The app icon and the menu-bar mark.
mkdir -p "${app}/Contents/Resources"
cp Resources/AppIcon.icns "${app}/Contents/Resources/AppIcon.icns"
cp Resources/dive-mark.svg "${app}/Contents/Resources/MenuBarIcon.svg"

codesign --force --sign "${identity}" --timestamp=none "${app}"
codesign --verify --strict "${app}"

echo "Built ${app}"
codesign --display --requirements - "${app}" 2>&1 | grep '^designated'
