#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
for script in build.sh package_dmg.sh Scripts/beta.sh; do
    bash -n "$script"
done
swiftc -swift-version 6 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/modules" \
    -warnings-as-errors -typecheck Scripts/InstallBeta.swift
swiftc -swift-version 6 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/modules" \
    -warnings-as-errors -typecheck Sources/*.swift
swiftc -swift-version 6 -O -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/modules" \
    -warnings-as-errors Sources/[A-Z]*.swift Tests/*.swift -o .build/regression
.build/regression "$@"
