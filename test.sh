#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/airmenubar-tests.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT
for script in build.sh package_dmg.sh Scripts/beta.sh Scripts/verify_icon.sh Tests/native_icon.sh test.sh; do
    bash -n "$script"
done
if [[ " $* " == *" --ui "* ]]; then
    ./Tests/native_icon.sh
fi
swiftc -swift-version 6 -target arm64-apple-macos26.0 \
    -warnings-as-errors -typecheck Scripts/InstallBeta.swift
swiftc -swift-version 6 -target arm64-apple-macos26.0 \
    -warnings-as-errors -typecheck Sources/*.swift
swiftc -swift-version 6 -O -target arm64-apple-macos26.0 \
    -warnings-as-errors Sources/[A-Z]*.swift Tests/*.swift -o "$TEST_DIR/regression"
"$TEST_DIR/regression" "$@"
