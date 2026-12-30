#!/bin/bash
# Keep the running app and any existing build intact. Test a clean build,
# including icon generation, and validate exactly the ZIP that CI will keep.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
read -r version build < VERSION
name="HWMonitor-$version-arm64.zip"
cp -R Sources VERSION MakeIcon.swift PackIcon.swift build.sh "$work/"
"$work/build.sh"
app="$work/HWMonitor.app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --keepParent "$app" "$work/$name"
python3 Tests/verify-package.py "$work/$name"

# Regression: a different .app under the correct archive name must fail.
mkdir "$work/wrong"
mv "$app" "$work/ClipShot.app"
ditto -c -k --norsrc --keepParent "$work/ClipShot.app" "$work/wrong/$name"
if python3 Tests/verify-package.py "$work/wrong/$name" >"$work/rejection" 2>&1; then
    echo "Unexpectedly accepted another app" >&2
    exit 1
fi
grep -F 'unexpected bundle: ClipShot.app' "$work/rejection" >/dev/null || { cat "$work/rejection" >&2; exit 1; }
echo "OK: rejected a different app in a renamed ZIP"

# Export only on request, into a new directory. Never replace an existing ZIP.
if [[ -n "${1:-}" ]]; then
    mkdir "$1"
    cp "$work/$name" "$1/"
    (cd "$1" && shasum -a 256 "$name" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
fi
