#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Keep compiler caches and all build products inside this directory.
export CLANG_MODULE_CACHE_PATH="$PWD/IPBar/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/IPBar/.build/ModuleCache"
SWIFT_OPTIONS=(--package-path IPBar --cache-path "$PWD/IPBar/.build/cache" --config-path "$PWD/IPBar/.build/config" --security-path "$PWD/IPBar/.build/security" --manifest-cache local --disable-sandbox)
swift build "${SWIFT_OPTIONS[@]}" --configuration release
BIN_DIR="$(swift build "${SWIFT_OPTIONS[@]}" --configuration release --show-bin-path)"
mkdir -p IPBar.app/Contents/MacOS IPBar.app/Contents/Resources
cp icon/AppIcon.icns IPBar.app/Contents/Resources/AppIcon.icns
cp "$BIN_DIR/IPBar" IPBar.app/Contents/MacOS/IPBar
cat > IPBar.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>IPBar</string>
    <key>CFBundleDisplayName</key><string>IPBar</string>
    <key>CFBundleIdentifier</key><string>local.ipbar</string>
    <key>CFBundleExecutable</key><string>IPBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>NSAppTransportSecurity</key><dict>
        <key>NSExceptionDomains</key><dict>
            <key>ip-api.com</key><dict>
                <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
            </dict>
            <key>bash.ws</key><dict>
                <key>NSIncludesSubdomains</key><true/>
                <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
            </dict>
        </dict>
    </dict>
</dict></plist>
PLIST
codesign -s - --force --deep IPBar.app
codesign --verify --deep --strict IPBar.app
printf '\n构建完成：%s/IPBar.app\n' "$PWD"
