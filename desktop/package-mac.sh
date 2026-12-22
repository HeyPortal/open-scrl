#!/bin/bash
# Builds Open-SCRL for Mac.
#
#   ./package-mac.sh        target/release/Open-SCRL.app, the app that's released
#   ./package-mac.sh dev    target/release/Open-SCRL Dev.app, which keeps its settings, recent
#                           projects and unsaved projects apart from an installed Open-SCRL
#
# The version and build number are in Cargo.toml.
set -euo pipefail
cd "$(dirname "$0")"
name="Open-SCRL" id="com.heyportal.OpenSCRL" rank="Owner"
case "${1:-}" in
    "") ;;
    dev) name="Open-SCRL Dev" id="com.heyportal.OpenSCRL.dev" rank="Alternate" ;;
    *) echo "usage: $0 [dev]" >&2; exit 2 ;;
esac
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)
build=$(sed -n 's/^build = \([0-9]*\)$/\1/p' Cargo.toml)
[ -n "$version" ] && [ -n "$build" ] || { echo "No version or build number in Cargo.toml" >&2; exit 1; }

app="target/release/$name.app"
built="target/release"
if [ "$name" = "Open-SCRL" ]; then
    # Rust and Metal write the folders they build from into the app, and those name this Mac's
    # account. A release is built from scratch in a neutral folder, with the rest left out.
    export CARGO_TARGET_DIR
    CARGO_TARGET_DIR=$(mktemp -d /private/tmp/open-scrl.XXXXXX)
    trap 'rm -rf "$CARGO_TARGET_DIR"' EXIT
    built="$CARGO_TARGET_DIR/release"
    map="--remap-path-prefix"
    export CARGO_ENCODED_RUSTFLAGS="$map=$PWD=desktop"$'\x1f'"$map=${CARGO_HOME:-$HOME/.cargo}=cargo"$'\x1f'"$map=$HOME=home"
fi
cargo build --locked --release
rm -rf "$app"
mkdir -p "$app/Contents/"{MacOS,Resources,Frameworks}
cp "$built/scrl-studio" "$app/Contents/MacOS/$name"
cp "$built/native/libStudioNative.dylib" "$app/Contents/Frameworks/"
cp "$built/native/default.metallib" "$app/Contents/Resources/"
python3 -I licenses.py "$app/Contents/Resources/Third-Party Licenses.txt"
# The app's own icon and accent color.
xcrun actool ../macos/OpenSCRL/Assets.xcassets --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 27.0 --app-icon AppIcon --accent-color AccentColor \
    --output-partial-info-plist target/assets.plist >/dev/null
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>NSAccentColorName</key><string>AccentColor</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build</string>
<key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
<key>NSHumanReadableCopyright</key><string>Open-SCRL contributors · MIT License</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSPhotoLibraryUsageDescription</key><string>Open-SCRL reloads photos and videos you linked from your Photos library.</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Open-SCRL Project</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSItemContentTypes</key><array><string>com.heyportal.openscrl.project</string></array>
<key>LSHandlerRank</key><string>$rank</string>
<key>LSTypeIsPackage</key><true/>
</dict><dict>
<key>CFBundleTypeName</key><string>Photo or Video</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSItemContentTypes</key><array><string>public.image</string><string>public.movie</string></array>
<key>LSHandlerRank</key><string>Alternate</string>
</dict></array>
<key>UTExportedTypeDeclarations</key><array>
<dict>
<key>UTTypeIdentifier</key><string>com.heyportal.openscrl.project</string>
<key>UTTypeDescription</key><string>Open-SCRL Project</string>
<key>UTTypeConformsTo</key><array><string>com.apple.package</string><string>public.composite-content</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>openscrl</string></array></dict>
</dict>
<dict>
<key>UTTypeIdentifier</key><string>com.heyportal.openscrl.media-reference</string>
<key>UTTypeDescription</key><string>Open-SCRL Media Reference</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict>
<dict>
<key>UTTypeIdentifier</key><string>com.heyportal.openscrl.layer</string>
<key>UTTypeDescription</key><string>Open-SCRL Layer</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict>
</array>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
# Ad-hoc signatures carry no team, so the hardened runtime needs Mac.entitlements to let the app
# load its own library.
codesign --force --options runtime --sign - "$app/Contents/Frameworks/libStudioNative.dylib"
codesign --force --options runtime --entitlements Mac.entitlements --sign - "$app"
codesign --verify --strict --deep "$app"
if [ "$name" = "Open-SCRL" ] && grep -rqaF "$HOME" "$app"; then
    echo "$app still names $HOME" >&2
    exit 1
fi
echo "$app"
