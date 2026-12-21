set -eu
out=$1
arch=${2:-arm64}
src=../macos/OpenSCRL
mkdir -p "$out"
xcrun metal -mmacosx-version-min=27.0 -c "$src/Rendering/SeamBlend.metal" -o "$out/scene.air"
xcrun metal -mmacosx-version-min=27.0 -c "native/LiveSeam.metal" -o "$out/live.air"
xcrun metal "$out/scene.air" "$out/live.air" -framework CoreImage -o "$out/default.metallib"
xcrun swiftc -O -suppress-warnings -target "$arch-apple-macosx27.0" -emit-library -module-name StudioNative -Xlinker -install_name -Xlinker @rpath/libStudioNative.dylib \
 "$src"/Model/{Project,ProjectFile,Geometry,Grids,SeamBlend,Snapping}.swift \
 "$src"/Rendering/{HexColor,Masks,Fonts,TextLayout,Renderer,SeamRenderer,SeamRegions,SeamSubjects,SeamGPU,GPUImageProviding,GPUSceneRenderer,ImageDecoding,VideoImageBridge}.swift \
 "$src"/Export/{CarouselExporter,ExportActivity,ExportCompositing,ExportImageSource,ExportProgressLedger,HDRStillExporter,VideoSlideRenderer}.swift \
 "$src"/Document/{MediaStore,PhotosLibraryFetcher}.swift \
 "$src"/App/{Preferences,SettingsView}.swift \
 "$src"/Editor/Sidebar/MediaLibraryOrder.swift \
 native/*.swift -o "$out/libStudioNative.dylib"
