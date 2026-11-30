#!/bin/bash
# Тесты управления процессами: ./Tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 Sources/ProcessGuard.swift Tests/main.swift -o "$OUT/tests"
"$OUT/tests"
