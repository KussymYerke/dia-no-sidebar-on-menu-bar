#!/bin/sh
# Checks NoSidebarOnMenuBar.m against the Dia on this Mac, without launching it: builds tests/FindSite.m and runs it.
# Usage: tests/check.sh [path to Dia.app]   (default: DiaTweaks' untouched copy, else /Applications/Dia.app)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
pristine="$HOME/Library/Application Support/DiaPatches/pristine/Dia.app"
app=${1:-}
if [ -z "$app" ]; then [ -d "$pristine" ] && app=$pristine || app=/Applications/Dia.app; fi
exe="$app/Contents/MacOS/Dia"
[ -f "$exe" ] || { echo "No Dia at $app" >&2; exit 2; }
version=$(defaults read "$app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "?")
build="${TMPDIR:-/tmp}/nosidebaronmenubar-check.$$"
trap 'rm -f "$build"' EXIT
xcrun clang -arch arm64 -fobjc-arc -O2 -Wall -Wno-unused-function -I "$here/include" -framework Foundation \
    "$here/FindSite.m" -o "$build"
echo "Dia $version at $app"
"$build" "$exe"
