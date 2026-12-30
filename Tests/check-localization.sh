#!/bin/bash
# SwiftParser and SwiftSyntax ship with Xcode's Swift toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
host="$(swiftc -print-target-info | plutil -extract paths.runtimeResourcePath raw -)/host"
swiftc -swift-version 5 -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" \
    Tests/Localization/main.swift -o "$out/localization"
"$out/localization" Sources/*.swift
