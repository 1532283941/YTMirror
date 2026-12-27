#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

version="$(tr -d '\r\n' < VERSION)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9]+([.-][A-Za-z0-9]+)*)?$ ]]; then
  echo "Invalid VERSION: $version" >&2
  exit 1
fi
output="YTMirror_${version}.dylib"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
target=arm64-apple-ios17.0
build_dir="$(mktemp -d)"
trap 'rm -f "$build_dir/YTMirror.o"; rmdir "$build_dir"' EXIT
xcrun --sdk iphoneos clang -target "$target" -isysroot "$sdk" -fobjc-arc -fblocks -O2 \
  -c YTMirror.m -o "$build_dir/YTMirror.o"
xcrun --sdk iphoneos swiftc -target "$target" -sdk "$sdk" -emit-library -parse-as-library -O \
  -module-name YTMirrorMemory MemoryLibrary.swift "$build_dir/YTMirror.o" \
  -framework Foundation -framework UIKit -framework SwiftUI -framework QuartzCore -framework CoreGraphics -framework ImageIO \
  -Xlinker -install_name -Xlinker @rpath/YTMirror.dylib -o "$output"
codesign --force --sign - "$output"
codesign --verify "$output"
printf 'Built %s\n' "$output"
