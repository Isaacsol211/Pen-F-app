#!/bin/sh
# Runs the demo camera's settings and picture tests (no Xcode project, no simulator).
# scripts/test-demo.sh [folder]: also writes the test pictures to that folder.
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/shutterlink-demo-tests"
xcrun swiftc -O -o "$out" Shutterlink/Camera/PropertyFormat.swift Shutterlink/Camera/DemoSettings.swift \
    Shutterlink/Camera/DemoScene.swift tests/demo/main.swift
"$out" "$@"
