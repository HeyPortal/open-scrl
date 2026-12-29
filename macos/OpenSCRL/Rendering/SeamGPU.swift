import CoreGraphics
import CoreImage
import Foundation
import Metal

/// A reusable Metal-backed context. Geometry and decoded pixels stay cached while the
/// slider changes only shader parameters; exports and playback use the same kernel.
final class SeamGPU {
    static let shared = SeamGPU()
    let deviceName: String
    private let context: CIContext
    private let kernel: CIKernel
    private let prepareKernel: CIKernel
    private let differenceKernel: CIColorKernel
    private let compositeKernel: CIKernel
    private let glowKernel: CIKernel
    private let guideKernel: CIColorKernel
    private let leakKernel: CIKernel
    private let exposureKernel: CIKernel

    private struct SourceKey: Hashable {
        var source: SeamSource
        var imageID: ObjectIdentifier
        var width: Int
        var height: Int
    }
    private struct CoverageKey: Hashable {
        var foreground: SeamSource
        var target: SeamSource
        var opacity: Double
        var dx: Double
        var dy: Double
        var imageID: ObjectIdentifier?
        var width: Int
        var height: Int
    }
    private struct PartnerKey: Hashable {
        var foreground: SeamSource
        var target: Layer
        var dx: Double
        var dy: Double
        var imageID: ObjectIdentifier
        var width: Int
        var height: Int
    }
    private final class Key<Value: Hashable>: NSObject {
        let value: Value
        // Keeping the input alive prevents recycled CGImage identities from hitting the cache.
        let image: CGImage?
        init(_ value: Value, image: CGImage? = nil) { self.value = value; self.image = image }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key<Value>)?.value == value }
    }
    private final class Raster {
        let image: CIImage
        let bounds: CGRect
        init(_ image: CGImage, bounds: CGRect) {
            self.image = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
            self.bounds = bounds
        }
    }
    /// Supplies the partner's current frame when rasterizing it like the scene renderer does.
    private final class SingleImage: ImageProviding {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
        func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? { image }
    }
    private let sources = NSCache<Key<SourceKey>, Raster>()
    private let coverages = NSCache<Key<CoverageKey>, Raster>()
    private let partners = NSCache<Key<PartnerKey>, Raster>()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsDynamicLibraries else { return nil }
        // The override is used by command-line checks linked against the app's real renderer.
        let override = ProcessInfo.processInfo.environment["OPENSCRL_METALLIB"].map { URL(fileURLWithPath: $0) }
        guard let url = override ?? Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url),
              let kernel = try? CIKernel(functionName: "seamBlend", fromMetalLibraryData: data),
              let prepare = try? CIKernel(functionName: "seamPrepare", fromMetalLibraryData: data),
              let difference = try? CIColorKernel(functionName: "seamDifference", fromMetalLibraryData: data),
              let composite = try? CIKernel(functionName: "seamComposite", fromMetalLibraryData: data),
              let glow = try? CIKernel(functionName: "seamGlow", fromMetalLibraryData: data),
              let leak = try? CIKernel(functionName: "seamLeak", fromMetalLibraryData: data),
              let exposure = try? CIKernel(functionName: "seamExposure", fromMetalLibraryData: data),
              let guide = try? CIColorKernel(functionName: "seamGuide", fromMetalLibraryData: data) else { return nil }
        self.kernel = kernel
        prepareKernel = prepare; differenceKernel = difference; compositeKernel = composite; glowKernel = glow
        guideKernel = guide; leakKernel = leak; exposureKernel = exposure
        deviceName = device.name
        // The shader explicitly matches the CPU renderer's sRGB/linear-light conversion.
        context = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                                       .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])
        sources.totalCostLimit = 64 * 1024 * 1024
        coverages.totalCostLimit = 64 * 1024 * 1024
        partners.totalCostLimit = 64 * 1024 * 1024
    }

    private func source(_ image: CGImage, asset: MediaAsset, foreground: SceneItem, width: Int, height: Int) -> Raster? {
        let layer = foreground.layer, props = layer.image ?? ImageProperties()
        let key = Key(SourceKey(source: SeamSource(layer), imageID: ObjectIdentifier(image), width: width, height: height), image: image)
        if let cached = sources.object(forKey: key) { return cached }
        guard let pixels = SeamRenderer.Pixels(width: width, height: height, draw: { cg in
            cg.scaleBy(x: Double(width) / layer.width, y: Double(height) / layer.height)
            cg.addPath(MaskGeometry.path(props.mask, size: layer.frame.size, cornerRadius: props.cornerRadius)); cg.clip()
            Renderer.drawImageFlipped(image, in: Geometry.mediaRect(mediaSize: asset.pixelSize, box: layer.frame.size, image: props), cg: cg)
        }), let cgImage = pixels.image() else { return nil }
        let result = Raster(cgImage, bounds: CGRect(x: 0, y: 0, width: width, height: height))
        sources.setObject(result, forKey: key, cost: width * height * 4 + image.bytesPerRow * image.height)
        return result
    }

    private func coverage(_ target: SceneItem, foreground: SceneItem, width: Int, height: Int,
                          assets: [String: MediaAsset], targetImage: CGImage) -> Raster? {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(targetImage.alphaInfo)
        let coverageImage = opaque ? nil : targetImage
        let key = Key(CoverageKey(foreground: SeamSource(foreground.layer), target: SeamSource(target.layer),
                                  opacity: target.layer.opacity, dx: target.origin.x - foreground.origin.x,
                                  dy: target.origin.y - foreground.origin.y,
                                  imageID: coverageImage.map(ObjectIdentifier.init), width: width, height: height), image: coverageImage)
        if let cached = coverages.object(forKey: key) { return cached }
        guard let pixels = SeamRenderer.raster(target, relativeTo: foreground, width: width, height: height, assets: assets,
                                               images: nil, coverageOnly: true, coverageImage: coverageImage),
              let bounds = pixels.overlapBounds(), let cgImage = pixels.image() else { return nil }
        let result = Raster(cgImage, bounds: bounds)
        coverages.setObject(result, forKey: key, cost: width * height * 4 + (coverageImage.map { $0.bytesPerRow * $0.height } ?? 0))
        return result
    }

    /// The partner as drawn beneath the foreground, with crop, mask, border and opacity,
    /// in the foreground's local pixels. The refined blend mixes these colors directly.
    private func partner(_ target: SceneItem, foreground: SceneItem, width: Int, height: Int,
                         assets: [String: MediaAsset], targetImage: CGImage, preparedImage: CGImage? = nil) -> Raster? {
        let input = preparedImage ?? targetImage
        let key = Key(PartnerKey(foreground: SeamSource(foreground.layer), target: target.layer,
                                 dx: target.origin.x - foreground.origin.x, dy: target.origin.y - foreground.origin.y,
                                 imageID: ObjectIdentifier(input), width: width, height: height), image: input)
        if let cached = partners.object(forKey: key) { return cached }
        let raster: SeamRenderer.Pixels?
        if let preparedImage {
            raster = SeamRenderer.Pixels(width: width, height: height) { cg in
                let layer = foreground.layer, partner = target.layer
                cg.scaleBy(x: Double(width) / layer.width, y: Double(height) / layer.height)
                cg.translateBy(x: layer.width / 2, y: layer.height / 2)
                cg.rotate(by: -Geometry.radians(layer.rotation))
                cg.translateBy(x: -foreground.origin.x - layer.width / 2, y: -foreground.origin.y - layer.height / 2)
                cg.translateBy(x: target.origin.x + partner.width / 2, y: target.origin.y + partner.height / 2)
                cg.rotate(by: Geometry.radians(partner.rotation))
                cg.translateBy(x: -partner.width / 2, y: -partner.height / 2)
                Renderer.drawImageFlipped(preparedImage, in: CGRect(origin: .zero, size: partner.frame.size), cg: cg)
            }
        } else {
            raster = SeamRenderer.raster(target, relativeTo: foreground, width: width, height: height, assets: assets,
                                         images: SingleImage(targetImage))
        }
        guard var pixels = raster else { return nil }
        let opacity = clamp(target.layer.opacity, 0, 1)
        if opacity < 0.999 {
            for i in pixels.bytes.indices { pixels.bytes[i] = UInt8((Double(pixels.bytes[i]) * opacity).rounded()) }
        }
        guard let bounds = pixels.overlapBounds(), let cgImage = pixels.image() else { return nil }
        let result = Raster(cgImage, bounds: bounds)
        partners.setObject(result, forKey: key, cost: width * height * 4 + input.bytesPerRow * input.height)
        return result
    }

    func image(_ image: CGImage, asset: MediaAsset, foreground: SceneItem, target: SceneItem,
               blend: SeamBlend, pixelScale: Double, assets: [String: MediaAsset], targetImage: CGImage,
               preparedTargetImage: CGImage? = nil) -> CGImage? {
        let layer = foreground.layer
        let wantedScale = max(0.02, pixelScale)
        let scale = wantedScale * min(1, 8192 / max(layer.width * wantedScale, layer.height * wantedScale))
        let w = max(1, Int(ceil(layer.width * scale))), h = max(1, Int(ceil(layer.height * scale)))
        guard let source = source(image, asset: asset, foreground: foreground, width: w, height: h),
              let partner = blend.isRefined
                ? partner(target, foreground: foreground, width: w, height: h, assets: assets, targetImage: targetImage, preparedImage: preparedTargetImage)
                : coverage(target, foreground: foreground, width: w, height: h, assets: assets, targetImage: targetImage) else { return nil }
        guard let output = graph(source.image, coverage: partner.image, bounds: partner.bounds,
                                 foreground: foreground, target: target, blend: blend,
                                 extent: CGRect(x: 0, y: 0, width: w, height: h)) else { return nil }
        return context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: HexColor.srgb, deferred: false)
    }

    /// Produces the same seam as `image`, retaining the entire graph on the GPU. Both inputs
    /// are already cropped/masked in the foreground's local y-up pixel coordinates. Bounds
    /// keep the analysis model's y-down convention. `coverage` is the partner as drawn
    /// (premultiplied, with opacity): the original look uses only its alpha.
    func graph(_ source: CIImage, coverage: CIImage, bounds: CGRect, foreground: SceneItem,
               target: SceneItem, blend: SeamBlend, extent: CGRect, extendedRange: Bool = false,
               referenceSource: CIImage? = nil, referencePartner: CIImage? = nil) -> CIImage? {
        if blend.isExposure {
            return exposureGraph(source, partner: coverage, bounds: bounds, foreground: foreground,
                                 target: target, blend: blend, extent: extent, extendedRange: extendedRange)
        }
        if blend.isRefined {
            return refinedGraph(source, partner: coverage, bounds: bounds, foreground: foreground,
                                target: target, blend: blend, extent: extent, extendedRange: extendedRange,
                                referenceSource: referenceSource, referencePartner: referencePartner)
        }
        let layer = foreground.layer
        let w = extent.width, h = extent.height
        let analysis = blend.analysis.flatMap { $0.matches(layer, target.layer, edge: blend.edge) ? $0 : nil }
        let savedPath = blend.followsDetail ? analysis?.path ?? [] : []
        let path = (savedPath.isEmpty ? [0.5] : savedPath).map { Float($0) }
        let pathImage = CIImage(bitmapData: path.withUnsafeBytes { Data($0) }, bytesPerRow: path.count * 4,
                                size: CGSize(width: path.count, height: 1), format: .Rf, colorSpace: nil)
        let horizontal = blend.edge.isHorizontal
        let crossSize = horizontal ? bounds.width : bounds.height
        let feather = max(1, min(blend.width * (horizontal ? Double(w) / layer.width : Double(h) / layer.height), crossSize * 0.9))
        let shiftX = ((analysis?.shiftX ?? 0) * blend.alignment + blend.offsetX) * Double(w) / layer.width
        let shiftY = ((analysis?.shiftY ?? 0) * blend.alignment + blend.offsetY) * Double(h) / layer.height
        let gain = analysis?.gain ?? [1, 1, 1], bias = analysis?.bias ?? [0, 0, 0]
        let arguments: [Any] = [source, coverage, pathImage,
                                CIVector(x: Double(w), y: Double(h), z: horizontal ? 1 : 0, w: blend.edge.isReversed ? -1 : 1),
                                CIVector(cgRect: bounds),
                                CIVector(x: feather, y: blend.position, z: Double(path.count), w: analysis == nil ? 0 : blend.colorMatch),
                                CIVector(x: shiftX, y: shiftY), CIVector(x: gain[0], y: gain[1], z: gain[2]),
                                CIVector(x: bias[0], y: bias[1], z: bias[2]), extendedRange ? 1.0 : 0.0]
        guard let output = kernel.apply(extent: extent, roiCallback: { index, rect in
            if index == 2 { return pathImage.extent }
            if index == 0 { return rect.insetBy(dx: -abs(shiftX) - 1, dy: -abs(shiftY) - 1).intersection(extent) }
            return rect
        }, arguments: arguments) else { return nil }
        return output
    }

    /// Both photos show through each other across the whole overlap. With other artwork between
    /// them their pixels can't be mixed, so the foreground is simply translucent.
    private func exposureGraph(_ source: CIImage, partner: CIImage, bounds: CGRect, foreground: SceneItem,
                               target: SceneItem, blend: SeamBlend, extent: CGRect, extendedRange: Bool) -> CIImage? {
        guard blend.isRefined else {
            // The filter works on colors before their alpha is multiplied in.
            return source.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: blend.exposureStandIn)])
        }
        var subjects: CIImage?
        if blend.exposureArea != .everywhere, let analysis = blend.analysis,
           let placed = analysis.partnerSubjectPlacement(foreground.layer, target.layer) {
            let cell = max(extent.width / Double(analysis.subjectWidth), extent.height / Double(analysis.subjectHeight))
            subjects = Self.subjectImage(analysis.partnerSubjects, width: analysis.subjectWidth, height: analysis.subjectHeight,
                                         extent: extent, sigma: cell * 0.6, placed: placed)
        }
        // Without a subject to go by, the foreground shows everywhere.
        let area: Double = subjects == nil ? 0 : blend.exposureArea == .subject ? 1 : 2
        return exposureKernel.apply(extent: extent, roiCallback: { _, rect in rect }, arguments: [
            source, partner, subjects ?? partner, CIVector(x: extent.width, y: extent.height, z: 0, w: 0), CIVector(cgRect: bounds),
            CIVector(x: blend.exposureMode.index, y: blend.exposureMix, z: blend.exposureContrast, w: blend.exposureColor),
            CIVector(x: blend.exposureFade, y: area, z: 0, w: 0), extendedRange ? 1.0 : 0.0])
    }

    /// The refined look: regional alignment and color matching, a detail cut along the
    /// saved path, an optional multi-band soft blend, the seam's shape, its edge texture,
    /// and the photo-aware subject and brightness terms.
    private func refinedGraph(_ source: CIImage, partner: CIImage, bounds: CGRect, foreground: SceneItem,
                              target: SceneItem, blend: SeamBlend, extent: CGRect, extendedRange: Bool,
                              referenceSource: CIImage?, referencePartner: CIImage?) -> CIImage? {
        let layer = foreground.layer
        let w = extent.width, h = extent.height
        let unitX = w / layer.width, unitY = h / layer.height
        let horizontal = blend.edge.isHorizontal
        let crossUnit = horizontal ? unitX : unitY
        let crossSize = horizontal ? bounds.width : bounds.height
        let analysis = blend.analysis.flatMap { $0.matches(layer, target.layer, edge: blend.edge) ? $0 : nil }
        let style = blend.resolvedStyle
        let soft = style == .soft

        let saved = blend.followsDetail ? (soft && analysis?.softPath.isEmpty == false ? analysis?.softPath : analysis?.path) ?? [] : []
        let pathImage = Self.pathImage(saved, widths: blend.adaptiveWidth ? analysis?.widthProfile ?? [] : [])
        let pathCount = Double(pathImage.extent.width)

        // Gain, bias and shift (in output pixels) per region along the seam. Matches from the
        // original renderer have one global model, used as a single region. Core Image puts the
        // first bitmap row at the top, so the kernel's y = 0.5 gain row is stored last.
        let gainRow = 2, biasRow = 1, shiftRow = 0
        let regions = max(1, analysis?.regionCount ?? 1)
        var profile = [Float](repeating: 0, count: regions * 3 * 4)
        var maxShift = CGPoint.zero
        for region in 0..<regions {
            let regional = (analysis?.regionCount ?? 0) > 0
            for c in 0..<3 {
                let color = analysis?.color(region: region, channel: c, soft: soft) ?? (gain: 1, bias: 0)
                profile[(gainRow * regions + region) * 4 + c] = Float(color.gain)
                profile[(biasRow * regions + region) * 4 + c] = Float(color.bias)
            }
            let sx = regional ? analysis!.regionShift[region * 2] : analysis?.shiftX ?? 0
            let sy = regional ? analysis!.regionShift[region * 2 + 1] : analysis?.shiftY ?? 0
            let shift = CGPoint(x: (sx * blend.alignment + blend.offsetX) * unitX, y: (sy * blend.alignment + blend.offsetY) * unitY)
            profile[(shiftRow * regions + region) * 4] = Float(shift.x)
            profile[(shiftRow * regions + region) * 4 + 1] = Float(shift.y)
            maxShift = CGPoint(x: max(maxShift.x, abs(shift.x)), y: max(maxShift.y, abs(shift.y)))
        }
        let profileImage = CIImage(bitmapData: profile.withUnsafeBytes { Data($0) }, bytesPerRow: regions * 16,
                                   size: CGSize(width: regions, height: 3), format: .RGBAf, colorSpace: nil)

        let size = CIVector(x: w, y: h, z: horizontal ? 1 : 0, w: blend.edge.isReversed ? -1 : 1)
        let overlap = CIVector(cgRect: bounds)
        // The shape, in the kernel's layer-space terms. A positive curve bulges the foreground
        // into its partner on every side. Variation also moves the wave.
        let forward: Double = blend.edge.isReversed ? -1 : 1
        let shape = CIVector(x: blend.tilt * 0.9, y: -blend.curve * forward, z: blend.wave, w: blend.waveCount)
        let phase = (blend.seed * 0.618034).truncatingRemainder(dividingBy: 1) * 2 * .pi
        let shapeExtra = CIVector(x: blend.taper, y: phase)
        // Corrections fade over half the photo; Whole Photo keeps the color match everywhere.
        let reach = 0.5 * (horizontal ? w : h)
        let colorMatch = analysis == nil ? 0 : soft ? blend.toneMatch : blend.colorMatch
        guard let prepared = prepareKernel.apply(extent: extent, roiCallback: { index, rect in
            if index == 1 { return pathImage.extent }
            if index == 2 { return profileImage.extent }
            return rect.insetBy(dx: -maxShift.x - 1, dy: -maxShift.y - 1).intersection(extent)
        }, arguments: [source, pathImage, profileImage, size, overlap,
                       CIVector(x: blend.position, y: pathCount, z: Double(regions), w: reach),
                       CIVector(x: colorMatch, y: blend.colorReach == .wholePhoto ? 0 : reach, z: soft ? 1 : 0, w: 0),
                       shape, shapeExtra, extendedRange ? 1.0 : 0.0]) else { return nil }

        let width = max(1, min(blend.width * crossUnit, crossSize * 0.9))
        let edge = blend.edgeStyle
        let texture = SeamTexture(blend, width: width, soft: soft)

        // Soft blends give every frequency band its own transition width, coarsest over the
        // whole overlap. Blurring the weighted difference keeps the work inside the overlap.
        var levels: [CIImage] = []
        let coarsest = max(1, crossSize / 8)
        let firstSigma = coarsest / 32
        if soft {
            let region = CGRect(x: bounds.minX, y: h - bounds.maxY, width: bounds.width, height: bounds.height)
                .insetBy(dx: -1, dy: -1).intersection(extent)
            guard let difference = differenceKernel.apply(extent: region, arguments: [prepared, partner, extendedRange ? 1.0 : 0.0]) else { return nil }
            levels = (0..<6).map { level in
                let sigma = firstSigma * pow(2, Double(level))
                return sigma < 0.3 ? difference : difference.applyingGaussianBlur(sigma: sigma)
            }
        }
        let levelCount = levels.count
        while levels.count < 6 { levels.append(partner) }

        // Photo awareness compares brightness across the seam and reads the subjects found
        // by Update Match. Neither runs unless the join uses it.
        let protect = blend.protectSubjects && analysis?.hasSubjects == true
        var guide: CIImage?
        if blend.luminosity != 0 || protect {
            let blank = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: extent)
            var subjects = [blank, blank]
            if protect, let analysis {
                let cell = max(extent.width / Double(analysis.subjectWidth), extent.height / Double(analysis.subjectHeight))
                for (index, data) in [analysis.foregroundSubjects, analysis.partnerSubjects].enumerated() {
                    if let image = Self.subjectImage(data, width: analysis.subjectWidth, height: analysis.subjectHeight,
                                                     extent: extent, sigma: cell * 0.6) { subjects[index] = image }
                }
            }
            let guideSource: CIImage
            if let referenceSource {
                guard let corrected = prepareKernel.apply(extent: extent, roiCallback: { index, rect in
                    if index == 1 { return pathImage.extent }
                    if index == 2 { return profileImage.extent }
                    return rect.insetBy(dx: -maxShift.x - 1, dy: -maxShift.y - 1).intersection(extent)
                }, arguments: [referenceSource, pathImage, profileImage, size, overlap,
                               CIVector(x: blend.position, y: pathCount, z: Double(regions), w: reach),
                               CIVector(x: colorMatch, y: blend.colorReach == .wholePhoto ? 0 : reach, z: soft ? 1 : 0, w: 0),
                               shape, shapeExtra, 0.0]) else { return nil }
                guideSource = corrected
            } else { guideSource = prepared }
            if let raw = guideKernel.apply(extent: extent, arguments: [guideSource, referencePartner ?? partner, subjects[0], subjects[1]]) {
                guide = raw.clampedToExtent().applyingGaussianBlur(sigma: max(1, 1.5 * min(unitX, unitY))).cropped(to: extent)
            }
        }

        let images: [Any] = [prepared, partner, pathImage] + levels + [guide ?? partner]
        let settings: [Any] = [size, overlap,
                               CIVector(x: blend.position, y: pathCount, z: texture.detail, w: soft ? 1 : 0),
                               CIVector(x: firstSigma, y: Double(levelCount), z: texture.softness, w: 0),
                               CIVector(x: texture.kind, y: texture.amplitude, z: texture.scale, w: blend.seed),
                               CIVector(x: unitX, y: unitY),
                               shape, CIVector(x: blend.taper, y: phase, z: 0, w: 0),
                               CIVector(x: blend.luminosity, y: protect ? 1 : 0, z: guide == nil ? 0 : 1, w: width), extendedRange ? 1.0 : 0.0]
        guard var output = compositeKernel.apply(extent: extent, roiCallback: { index, rect in
            index == 2 ? pathImage.extent : rect
        }, arguments: images + settings) else { return nil }

        if edge == .glow {
            let bloom = output.clampedToExtent().applyingGaussianBlur(sigma: max(2, width * 0.5)).cropped(to: extent)
            guard let glowing = glowKernel.apply(extent: extent, roiCallback: { index, rect in
                index == 2 ? pathImage.extent : rect
            }, arguments: [output, bloom, pathImage, size, overlap,
                           CIVector(x: blend.position, y: pathCount, z: 0, w: 0),
                           CIVector(x: 0.55, y: max(24 * crossUnit, width * 0.9), z: 1.25,
                                    w: blend.version >= SeamBlend.currentVersion ? 1 : 0),
                           shape, shapeExtra, extendedRange ? 1.0 : 0.0]) else { return nil }
            output = glowing
        }
        if edge == .leak {
            guard let lit = leakKernel.apply(extent: extent, roiCallback: { index, rect in
                index == 1 ? pathImage.extent : rect
            }, arguments: [output, pathImage, size, overlap,
                           CIVector(x: blend.position, y: pathCount, z: 0, w: 0),
                           CIVector(x: 0.6, y: max(36 * crossUnit, width * 1.1), z: 0, w: 0),
                           CIVector(x: texture.kind, y: texture.amplitude, z: texture.scale, w: blend.seed),
                           CIVector(x: unitX, y: unitY), shape, shapeExtra, extendedRange ? 1.0 : 0.0]) else { return nil }
            output = lit
        }
        return output
    }

    /// The seam's detail-cut offsets (r) and adaptive width multipliers (g), resampled to one
    /// length. A seam with neither is a single neutral sample.
    static func pathImage(_ path: [Double], widths: [Double]) -> CIImage {
        let count = max(1, path.count, widths.count)
        func sample(_ values: [Double], _ index: Int, _ fallback: Double) -> Double {
            guard let first = values.first else { return fallback }
            guard values.count > 1, count > 1 else { return first }
            let x = Double(index) / Double(count - 1) * Double(values.count - 1)
            let i = min(values.count - 2, Int(x)), f = x - Double(i)
            return values[i] * (1 - f) + values[i + 1] * f
        }
        var pixels = [Float](repeating: 0, count: count * 4)
        for index in 0..<count {
            pixels[index * 4] = Float(sample(path, index, 0.5))
            pixels[index * 4 + 1] = Float(sample(widths, index, 1))
            pixels[index * 4 + 3] = 1
        }
        return CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: count * 16,
                       size: CGSize(width: count, height: 1), format: .RGBAf, colorSpace: nil)
    }

    /// A saved subject mask (top row first, in normalized foreground layer space) as a gray
    /// image covering the foreground's local extent, softened to hide its low resolution. When
    /// the photos moved since, `placed` maps where it was in that space to where it is now.
    static func subjectImage(_ data: Data?, width: Int, height: Int, extent: CGRect, sigma: Double,
                             placed: CGAffineTransform = .identity) -> CIImage? {
        guard let data, width > 0, height > 0, data.count == width * height else { return nil }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for (index, value) in data.enumerated() {
            rgba[index * 4] = value; rgba[index * 4 + 1] = value; rgba[index * 4 + 2] = value
        }
        let image = CIImage(bitmapData: Data(rgba), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
                            format: .RGBA8, colorSpace: nil)
        // Core Image's origin is at the bottom left.
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        let toExtent = CGAffineTransform(scaleX: 1 / Double(width), y: 1 / Double(height))
            .concatenating(placed.isIdentity ? .identity : flip.concatenating(placed).concatenating(flip))
            .concatenating(CGAffineTransform(scaleX: extent.width, y: extent.height))
        let scaled = image.clampedToExtent()
            .transformed(by: toExtent)
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return (sigma > 0.3 ? scaled.applyingGaussianBlur(sigma: sigma) : scaled).cropped(to: extent)
    }
}
