#!/bin/zsh
set -euo pipefail
MAC_ROOT=${0:A:h:h}
BUILD=$MAC_ROOT/build
PRODUCTS=$BUILD/Build/Products/Debug
CONTENTS=$PRODUCTS/Open-SCRL.app/Contents
OUTPUT=$BUILD/hdr-export-checks
xcodebuild -project "$MAC_ROOT/OpenSCRL.xcodeproj" -scheme OpenSCRL -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$BUILD" build -quiet
mkdir -p "$OUTPUT"
xcrun swiftc -parse-as-library -I "$PRODUCTS" "$MAC_ROOT/Tests/HDRExportChecks.swift" \
  "$CONTENTS/MacOS/Open-SCRL.debug.dylib" -Xlinker -rpath -Xlinker "$CONTENTS/MacOS" -o "$OUTPUT/check"
OPENSCRL_METALLIB="$CONTENTS/Resources/default.metallib" "$OUTPUT/check" "$OUTPUT"
