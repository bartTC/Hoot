#!/bin/bash
# Builds build/JustReview.app (release build).
#
#   VERSION=1.2.0 BUILD=57   version and build number (default: the latest release tag,
#                            commit count)
#   SIGN_IDENTITY="Developer ID Application: …"
#                            sign for distribution (hardened runtime, secure timestamp);
#                            without it the app is signed ad hoc, for local use
set -euo pipefail
cd "$(dirname "$0")"

# Without VERSION, the version of the latest release this commit builds on (tag v1.2.0 → 1.2.0).
if [ -z "${VERSION:-}" ]; then
    VERSION="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || true)"
    VERSION="${VERSION:-0.0.0}"
fi
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"

# Keep the deployment target separate from the SDK version. AppKit uses the latter
# to select the native toolbar and scroll edge appearance on macOS 26 and later.
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
swift build -c release --product JustReview \
    -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$sdk_version"
# Only the embedded executable needs the extension entry point, not the XCTest bundle.
swift build -c release --product JustReviewQuickLook -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -application_extension
BIN="$(swift build -c release --show-bin-path)"

APP=build/JustReview.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/JustReview" "$APP/Contents/MacOS/JustReview"
cp jrev "$APP/Contents/Resources/jrev"   # shell launcher, linked by "Install Command Line Tool…"
cp -R Resources/queries "$APP/Contents/Resources/queries"   # tree-sitter highlight queries
cp -R Resources/themes "$APP/Contents/Resources/themes"     # Helix syntax themes
# The icon: Assets.car is the Icon Composer file compiled (`just icon`), which macOS 26 and
# later render themselves; the .icns is for macOS 15. (With only an .icns, macOS 26 shrinks the
# icon onto a tile of its own.)
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Assets.car "$APP/Contents/Resources/Assets.car"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>JustReview</string>
    <key>CFBundleDisplayName</key><string>JustReview</string>
    <key>CFBundleIdentifier</key><string>house.elephant.justreview</string>
    <key>CFBundleExecutable</key><string>JustReview</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <!-- Accept Finder and Dock opens without taking over as the default viewer. -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>None</string>
            <key>LSItemContentTypes</key><array><string>public.folder</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Document</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.text</string>
                <string>public.source-code</string>
                <string>net.daringfireball.markdown</string>
                <string>public.image</string>
                <string>com.adobe.pdf</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

PREVIEW="$APP/Contents/PlugIns/JustReviewQuickLook.appex"
mkdir -p "$PREVIEW/Contents/MacOS" "$PREVIEW/Contents/Resources"
cp "$BIN/JustReviewQuickLook" "$PREVIEW/Contents/MacOS/"
cp -R Resources/queries Resources/themes "$PREVIEW/Contents/Resources/"
cat > "$PREVIEW/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>JustReview Quick Look</string>
    <key>CFBundleDisplayName</key><string>JustReview</string>
    <key>CFBundleIdentifier</key><string>house.elephant.justreview.QuickLook</string>
    <key>CFBundleExecutable</key><string>JustReviewQuickLook</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key><string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key><string>JustReviewPreviewController</string>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLIsDataBasedPreview</key><false/>
            <key>QLSupportsSearchableItems</key><false/>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>net.daringfireball.markdown</string>
                <string>public.markdown</string>
                <string>public.patch-file</string>
            </array>
        </dict>
    </dict>
</dict>
</plist>
PLIST

sign=(--force --sign -)
if [ -n "${SIGN_IDENTITY:-}" ]; then
    sign=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
fi
codesign "${sign[@]}" --entitlements QuickLook/Preview.entitlements "$PREVIEW"
codesign "${sign[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP ($VERSION, build $BUILD)"
