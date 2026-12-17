#!/bin/sh
set -eu
cd "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
umask 022
[ "$(uname -s)" = Darwin ] || { echo "xbm: native monitor requires macOS" >&2; exit 1; }
build="$PWD/.build/native"
mkdir -p native/bin "$build"
sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)

for arch in arm64 x86_64; do
  mkdir -p "$build/ModuleCache/$arch"
  /usr/bin/xcrun --sdk macosx swiftc \
    -sdk "$sdk" -target "$arch-apple-macosx14.0" \
    -swift-version 6 -O -parse-as-library \
    -module-cache-path "$build/ModuleCache/$arch" \
    -D XBM_READ_ONLY ../Sources/Core/*.swift native/xbm-snapshot.swift \
    -o "$build/xbm-snapshot.$arch"
done

/usr/bin/xcrun lipo -create "$build/xbm-snapshot.arm64" "$build/xbm-snapshot.x86_64" \
  -output "$build/xbm-snapshot"
case "$(/usr/bin/xcrun lipo -archs "$build/xbm-snapshot")" in
  "arm64 x86_64"|"x86_64 arm64") ;;
  *) echo "xbm: expected arm64 and x86_64 slices" >&2; exit 1 ;;
esac
/usr/bin/codesign --force --sign - "$build/xbm-snapshot"
/usr/bin/codesign --verify --strict "$build/xbm-snapshot"
mv -f "$build/xbm-snapshot" native/bin/xbm-snapshot
