#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
cargo build --locked --release
out=target/release/native
app="target/release/Open-SCRL GPUI.app"
rm -rf "$app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp target/release/scrl-studio "$app/Contents/MacOS/scrl-studio"
mkdir -p "$app/Contents/Frameworks"
cp "$out/libStudioNative.dylib" "$app/Contents/Frameworks/"
cp "$out/default.metallib" "$app/Contents/Resources/"
codesign --force --sign - "$app/Contents/Frameworks/libStudioNative.dylib"
# The app's own icon and accent color.
xcrun actool ../macos/OpenSCRL/Assets.xcassets --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 27.0 --app-icon AppIcon --accent-color AccentColor \
    --output-partial-info-plist target/assets.plist >/dev/null
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Open-SCRL GPUI</string>
<key>CFBundleIdentifier</key><string>com.heyportal.openscrl.gpui-prototype</string>
<key>CFBundleExecutable</key><string>scrl-studio</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>NSAccentColorName</key><string>AccentColor</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSPhotoLibraryUsageDescription</key><string>Open-SCRL reloads photos and videos you linked from your Photos library.</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Open-SCRL Project</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSItemContentTypes</key><array><string>com.heyportal.openscrl.project</string></array>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSTypeIsPackage</key><true/>
</dict><dict>
<key>CFBundleTypeName</key><string>Photo or Video</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSItemContentTypes</key><array><string>public.image</string><string>public.movie</string></array>
<key>LSHandlerRank</key><string>Alternate</string>
</dict></array>
<key>UTImportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>com.heyportal.openscrl.project</string>
<key>UTTypeDescription</key><string>Open-SCRL Project</string>
<key>UTTypeConformsTo</key><array><string>com.apple.package</string><string>public.composite-content</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>openscrl</string></array></dict>
</dict></array>
<key>UTExportedTypeDeclarations</key><array>
<dict>
<key>UTTypeIdentifier</key><string>com.heyportal.openscrl.media-reference</string>
<key>UTTypeDescription</key><string>Open-SCRL Media Reference</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict>
<dict>
<key>UTTypeIdentifier</key><string>com.heyportal.openscrl.slide</string>
<key>UTTypeDescription</key><string>Open-SCRL Slide</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict>
</array>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
