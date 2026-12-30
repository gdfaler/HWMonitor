#!/bin/bash
# Тесты управления процессами: ./Tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 Sources/ProcessGuard.swift Tests/main.swift -o "$OUT/tests"
"$OUT/tests"
swiftc -swift-version 5 Sources/{Diagnostics,Processes,ProcessGuard,ProcessHistory,SamplingDemand,Cooling,History,PowerSettings,Probes,Samples,Sensors,Settings,SMC}.swift \
    Tests/Analytics/main.swift -lsqlite3 -o "$OUT/analytics"
"$OUT/analytics"
