#!/bin/bash
set -euo pipefail

APP_NAME="ConvertToKindle Lite"
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
MODULE_CACHE="/tmp/converttokindle-lite-module-cache"

# Stop any stale running instance so the updated binary is always used
pkill -x "$APP_NAME" >/dev/null 2>&1 || true
pkill -x "KindleConvert" >/dev/null 2>&1 || true

rm -rf "$APP_BUNDLE" "$BUILD_DIR/ModuleCache" "$MODULE_CACHE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$MODULE_CACHE"

cat > "$CONTENTS_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ConvertToKindle Lite</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.converttokindle-lite</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ConvertToKindle Lite</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "Compiling $APP_NAME for arm64..."
swiftc \
    -Osize \
    -whole-module-optimization \
    -module-cache-path "$MODULE_CACHE" \
    -target arm64-apple-macosx13.0 \
    -framework SwiftUI \
    -framework AppKit \
    -framework PDFKit \
    -framework UniformTypeIdentifiers \
    "$ROOT_DIR/src/Models.swift" \
    "$ROOT_DIR/src/NativePdfOptimizer.swift" \
    "$ROOT_DIR/src/PdfToEpubConverter.swift" \
    "$ROOT_DIR/src/ToolRunner.swift" \
    "$ROOT_DIR/src/KindleDeviceManager.swift" \
    "$ROOT_DIR/src/ContentView.swift" \
    "$ROOT_DIR/src/KindleConvertApp.swift" \
    -o "$MACOS_DIR/$APP_NAME"

strip -x "$MACOS_DIR/$APP_NAME" >/dev/null 2>&1 || true
rm -rf "$MODULE_CACHE"

if [ -d "$ROOT_DIR/bin" ]; then
    mkdir -p "$RESOURCES_DIR/bin"
    for tool in epub3-kindle k2pdfopt; do
        if [ -f "$ROOT_DIR/bin/$tool" ]; then
            cp "$ROOT_DIR/bin/$tool" "$RESOURCES_DIR/bin/$tool"
            chmod 755 "$RESOURCES_DIR/bin/$tool"
            xattr -d com.apple.quarantine "$RESOURCES_DIR/bin/$tool" >/dev/null 2>&1 || true
            echo "Bundled: $tool"
        fi
    done
fi

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built: $APP_BUNDLE"
du -sh "$APP_BUNDLE"
