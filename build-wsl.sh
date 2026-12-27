#!/usr/bin/env bash
set -eo pipefail
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
version="$(tr -d '\r\n' < "$src/VERSION")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9]+([.-][A-Za-z0-9]+)*)?$ ]]; then
    echo "Invalid VERSION: $version" >&2
    exit 1
fi
exec > >(tee "$src/build-wsl.log") 2>&1
source "$HOME/.local/share/swiftly/env.sh"
dest_dir="${YTMIRROR_OUTPUT_DIR:-$HOME/Downloads}"
dest="${dest_dir%/}/YTMirror_${version}.dylib"
if [[ -e "$dest" ]]; then
    echo "Output already exists: $dest"
    echo "Move the existing file before rebuilding."
    exit 1
fi
tmp="$(mktemp -d)"
echo "Working directory: $tmp"
cd "$tmp"
swift --version
mkdir -p Sources/MirrorObjC/include Sources/YTMirrorMemory
cp "$src/YTMirror.m" "$src"/*.inc Sources/MirrorObjC/
cp "$src/MemoryLibrary.swift" Sources/YTMirrorMemory/
printf '/* No public Objective-C interface is required. */\n' > Sources/MirrorObjC/include/MirrorObjC.h
cat > Package.swift <<'EOF'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "YTMirror",
    platforms: [.iOS(.v17)],
    products: [.library(name: "YTMirror", type: .dynamic, targets: ["MirrorObjC", "YTMirrorMemory"])],
    targets: [
        .target(name: "MirrorObjC", cSettings: [.unsafeFlags(["-fobjc-arc", "-fblocks"])],
            linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("UIKit"),
                             .linkedFramework("QuartzCore"), .linkedFramework("CoreGraphics")]),
        .target(name: "YTMirrorMemory", dependencies: ["MirrorObjC"],
            linkerSettings: [.linkedFramework("SwiftUI"), .linkedFramework("UIKit"),
                             .linkedFramework("Foundation"), .linkedFramework("ImageIO")])
    ],
    swiftLanguageVersions: [.v5]
)
EOF
echo "=== Build YTMirror $version ==="
set +e
swift build --build-system native -c release --swift-sdk arm64-apple-ios -v > "$tmp/build.log" 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]]; then
    grep -E 'error:|Error:|fatal error:' "$tmp/build.log" | head -n 45 || true
    tail -n 25 "$tmp/build.log"
    exit "$status"
fi
artifact="$(find "$tmp/.build" -type f -name 'libYTMirror.dylib' | head -n 1)"
if [[ -z "$artifact" ]]; then
    echo 'Build succeeded but no dylib found.' >&2
    exit 1
fi
tools="$HOME/theos/toolchain/linux/iphone/bin"
"$tools/ldid" -S "$artifact"
file "$artifact"
if [[ -x "$tools/otool" ]]; then "$tools/otool" -L "$artifact"; fi
mkdir -p "$(dirname "$dest")"
cp -n "$artifact" "$dest"
cmp "$artifact" "$dest"
sha256sum "$dest"
echo "Exported: $dest"
