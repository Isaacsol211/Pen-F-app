#!/bin/sh
# Runs the free trial and unlock rule tests (no Xcode project, no simulator).
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/shutterlink-unlock-tests"
xcrun swiftc -o "$out" Shutterlink/Camera/UnlockState.swift tests/unlock/main.swift
"$out"
