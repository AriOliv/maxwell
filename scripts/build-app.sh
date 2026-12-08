#!/usr/bin/env bash
# Builds Maxwell.app into ./build. Needs only the Xcode Command Line Tools.
#   scripts/build-app.sh            # release build
#   scripts/build-app.sh --zip      # also create build/Maxwell.zip
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.1.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

# Universal binary: build each architecture, then merge.
BINARIES=()
for ARCH in arm64 x86_64; do
  if swift build -c release --arch "$ARCH" --product Maxwell; then
    BINARIES+=("$(swift build -c release --arch "$ARCH" --show-bin-path)/Maxwell")
  else
    echo "warning: $ARCH build failed, skipping" >&2
  fi
done
[ ${#BINARIES[@]} -gt 0 ] || { echo "build failed" >&2; exit 1; }

APP=build/Maxwell.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/Maxwell"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
for lproj in Resources/*.lproj; do [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"; done

# Ad-hoc signature with an identifier-based requirement, so macOS keeps the Bluetooth and
# System Audio Recording permissions across rebuilds (a plain ad-hoc signature is tied to the binary hash).
codesign --force --sign - --requirements '=designated => identifier "dev.maxwell.app"' "$APP"
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--zip" ]]; then
  (cd build && rm -f Maxwell.zip && ditto -c -k --keepParent Maxwell.app Maxwell.zip)
  echo "Zipped build/Maxwell.zip"
fi
