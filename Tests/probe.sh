#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -O -swift-version 5 -import-objc-header Sources/Bridge.h \
    Sources/{SamplingDemand,Sampler,Samples,Probes,Processes,ProcessGuard,Sensors,SMC,IOReport}.swift \
    Tests/Probe/main.swift -lIOReport -o "$OUT/probe"
"$OUT/probe" "$@"
