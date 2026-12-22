#!/bin/sh
# Runs the link (shutterlink://) tests (no Xcode project, no simulator).
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/shutterlink-deep-link-tests"
xcrun swiftc -o "$out" Shutterlink/Camera/DeepLink.swift tests/deep-link/main.swift
"$out"
