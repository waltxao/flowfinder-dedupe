#!/usr/bin/env bash
# Build the SMB 查重工具 as a double-clickable .app bundle.
# Usage: ./build-app.sh
set -e

cd "$(dirname "$0")"

APP_NAME="FlowFinder Dedupe"
PRODUCT="SMBDedup"            # executable name inside the bundle
# Output to a visible directory (NOT .build, which Finder hides by default).
BUILD_DIR="dist"
APP="$BUILD_DIR/$APP_NAME.app"

echo "==> Building release binary (product: $PRODUCT)"
swift build -c release --product "$PRODUCT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"

echo "==> Assembling .app bundle"
cp ".build/release/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT"
cp "Sources/SMBDedupApp/Info.plist" "$APP/Contents/Info.plist"

# Copy app icon.
if [ -f "AppIcon.icns" ]; then
    cp "AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Copy the vendored BLAKE3 license note (good practice; optional).
if [ -f "Sources/cblake3/README.md" ]; then
    cp "Sources/cblake3/README.md" "$APP/Contents/Resources/BLAKE3_README.md" 2>/dev/null || true
fi

# Ad-hoc code signature so macOS allows it to launch on the user's own Mac.
# (For distribution beyond your own machine, sign with a Developer ID instead.)
echo "==> Code-signing (ad-hoc)"
codesign --force --deep --sign - "$APP"

echo "==> Verifying signature"
codesign -vvv "$APP"

echo
echo "✅ Built: $APP"
echo "   Double-click it in Finder, or: open \"$APP\""
