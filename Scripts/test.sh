#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
sources=()
for source in "$project"/Sources/*.swift; do
    [[ "$(basename "$source")" == Launcher.swift ]] || sources+=("$source")
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${sources[@]}" "$project"/Tests/*.swift -o "$stage/checks"
"$stage/checks"
