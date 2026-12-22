#!/bin/sh
# Runs the lost-contact rule tests (no Xcode project, no simulator).
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/shutterlink-link-tests"
xcrun swiftc -o "$out" Shutterlink/Camera/LinkState.swift tests/link/main.swift
"$out"
