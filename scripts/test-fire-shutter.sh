#!/bin/sh
# Runs the Fire Shutter state tests (no Xcode project, no simulator).
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/shutterlink-fire-shutter-tests"
xcrun swiftc -o "$out" Shared/FireShutterState.swift tests/fire-shutter/main.swift
"$out"
