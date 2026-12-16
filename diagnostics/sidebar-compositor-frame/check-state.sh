#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=.build/sidebar-compositor-frame-state
mkdir -p "$build"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [ ! -d "$sdk" ]; then sdk=$(xcrun --show-sdk-path); fi
xcrun swiftc -parse-as-library -warnings-as-errors -sdk "$sdk" -target arm64-apple-macosx14.0 -module-cache-path "$build/cache" diagnostics/sidebar-compositor-frame/TransitionState.swift diagnostics/sidebar-compositor-frame/StateChecks.swift -o "$build/checks"
"$build/checks"
