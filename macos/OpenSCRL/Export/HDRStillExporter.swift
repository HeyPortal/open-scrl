import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Zero-based slide indices. Source HDR may be completely covered or dimmed in the result.
struct HDRExportReport: Sendable, Equatable {
    var sourceSlideIndices: [Int] = []
    var hdrSlideIndices: [Int] = []

    var summary: String {
        guard !sourceSlideIndices.isEmpty else { return "No HDR still photos in this export." }
        guard !hdrSlideIndices.isEmpty else { return "HDR photos have no visible highlights; exported as SDR." }
        return "HDR: slide\(hdrSlideIndices.count == 1 ? "" : "s") \(hdrSlideIndices.map { String($0 + 1) }.joined(separator: ", "))."
    }
}

enum HDRExportError: LocalizedError {
    case noHDRContent
    case rendererUnavailable
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .noHDRContent: "The selected slides contain no HDR still photos. Choose SDR export instead."
        case .rendererUnavailable: "HDR export requires the Metal scene renderer. No SDR substitution was made."
        case .encodingFailed: "The image encoder did not preserve an HDR gain map. No SDR substitution was made."
        }
    }
}

/// Caches whether each photo asset carries HDR highlights, keyed by asset ID and the
/// current backing file/package stamp so unchanged originals aren't re-decoded across
/// sheet counts, preflight checks, and exports.
final class HDRInspectionCache: @unchecked Sendable {
    private struct Entry {
        let stamp: MediaStore.HDRSourceStamp
        let hasHDR: Bool
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var inspections = 0

    var inspectionCount: Int { lock.withLock { inspections } }

    func cachedHasHDR(for asset: MediaAsset, media: MediaStore) -> Bool? {
        guard asset.mediaKind == .image, let stamp = media.hdrSourceStamp(for: asset) else { return nil }
        return lock.withLock {
            guard let entry = entries[asset.id], entry.stamp == stamp else { return nil }
            return entry.hasHDR
        }
    }

    func hasHDR(for asset: MediaAsset, media: MediaStore, inspect: () -> Bool) -> Bool {
        guard asset.mediaKind == .image else { return false }
        let stamp = media.hdrSourceStamp(for: asset)
        if let stamp, let cached = lock.withLock({ entries[asset.id]?.stamp == stamp ? entries[asset.id]?.hasHDR : nil }) {
            return cached
        }
        let result = inspect()
        if let stamp {
            lock.withLock {
                inspections += 1
                entries[asset.id] = Entry(stamp: stamp, hasHDR: result)
            }
        }
        return result
    }

    func store(_ hasHDR: Bool, for asset: MediaAsset, media: MediaStore) {
        guard asset.mediaKind == .image, let stamp = media.hdrSourceStamp(for: asset) else { return }
        lock.withLock {
            if entries[asset.id]?.stamp != stamp { inspections += 1 }
            entries[asset.id] = Entry(stamp: stamp, hasHDR: hasHDR)
        }
    }

    func invalidate(_ assetID: String) {
        lock.withLock { entries[assetID] = nil }
    }

    func removeAll() {
        lock.withLock { entries.removeAll() }
    }
}

/// Task-local provider. Editor and normal export continue using their SDR ImageIO decodes.
/// Lazy CIImages retain the original bytes, including gain maps, until encoding finishes.
/// Each HDR original is paired with a full-resolution SDR decode of the same bytes so
/// both passes share identical resolution and resampling, canceling out on SDR regions.
final class HDRExportImageSource: GPUImageProviding {
    private struct Pair {
        let expanded: CIImage
        let reference: CIImage
    }

    private final class ReferenceImageSource: GPUImageProviding {
        private let owner: HDRExportImageSource
        init(owner: HDRExportImageSource) { self.owner = owner }
        func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? {
            owner.sdr.image(for: asset, pixelEdge: pixelEdge)
        }
        func gpuImage(for asset: MediaAsset, pixelEdge: CGFloat) -> CIImage? {
            owner.referenceImage(for: asset) ?? owner.sdr.gpuImage(for: asset, pixelEdge: pixelEdge)
        }
    }

    let sdr: ExportImageSource
    var reference: GPUImageProviding { ReferenceImageSource(owner: self) }
    private let media: MediaStore
    private let cache: HDRInspectionCache
    private var pairs: [String: Pair] = [:]
    private var inspected: Set<String> = []

    init(media: MediaStore, sdr: ExportImageSource, cache: HDRInspectionCache? = nil) {
        self.media = media
        self.sdr = sdr
        self.cache = cache ?? media.hdrInspectionCache
    }

    func hasHDR(for asset: MediaAsset) -> Bool {
        guard asset.mediaKind == .image else { return false }
        if inspected.contains(asset.id) { return pairs[asset.id] != nil }
        return cache.hasHDR(for: asset, media: media) {
            self.loadPair(for: asset) != nil
        }
    }

    func expandedImage(for asset: MediaAsset) -> CIImage? {
        pair(for: asset)?.expanded
    }

    func referenceImage(for asset: MediaAsset) -> CIImage? {
        pair(for: asset)?.reference
    }

    private func pair(for asset: MediaAsset) -> Pair? {
        guard asset.mediaKind == .image else { return nil }
        if inspected.contains(asset.id) { return pairs[asset.id] }
        if let cached = cache.cachedHasHDR(for: asset, media: media), !cached {
            inspected.insert(asset.id)
            return nil
        }
        let loaded = loadPair(for: asset)
        cache.store(loaded != nil, for: asset, media: media)
        return loaded
    }

    private func loadPair(for asset: MediaAsset) -> Pair? {
        inspected.insert(asset.id)
        guard let data = media.data(for: asset),
              let expanded = CIImage(data: data, options: [.applyOrientationProperty: true, .expandToHDR: true]),
              expanded.contentHeadroom > 1.01,
              let reference = CIImage(data: data, options: [.applyOrientationProperty: true, .expandToHDR: false]) else {
            return nil
        }
        let pair = Pair(expanded: Self.alignToOrigin(expanded), reference: Self.alignToOrigin(reference))
        pairs[asset.id] = pair
        return pair
    }

    private static func alignToOrigin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? { sdr.image(for: asset, pixelEdge: pixelEdge) }
    func gpuImage(for asset: MediaAsset, pixelEdge: CGFloat) -> CIImage? {
        expandedImage(for: asset) ?? sdr.gpuImage(for: asset, pixelEdge: pixelEdge)
    }
}

enum HDRStillExporter {
    static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    // Preserve the numerical meaning of existing sRGB scene/seam kernels, including their
    // alpha interpolation. Float intermediates and extended sRGB retain values above white.
    // Encoding and peak measurements convert to linear light; the SDR base is never changed.
    static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    static let context = CIContext(options: [
        .workingColorSpace: extendedSRGB,
        .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false,
    ])

    private static let linear = CIContext(options: [.workingColorSpace: linearSRGB, .workingFormat: CIFormat.RGBAf,
                                                     .cacheIntermediates: false])

    static func maximumLinearRGB(_ image: CIImage) -> Float {
        // CIAreaMaximum must run in linear light as well as render to a linear destination.
        let peak = image.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var pixel = [Float](repeating: 0, count: 4)
        linear.render(peak, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                      format: .RGBAf, colorSpace: linearSRGB)
        return max(pixel[0], pixel[1], pixel[2])
    }

    /// Includes backgrounds and photos whose owning slide differs from the visible slide.
    /// Seam partners are included by Project.scene just as they are in the normal renderer.
    static func sourceSlideIndices(_ project: Project, slides: [Int], images: HDRExportImageSource,
                                   allowAnimated: Bool = false) -> [Int] {
        let assets = project.assetsByID
        return slides.filter { index in
            guard project.slides.indices.contains(index),
                  allowAnimated || !VideoSlideRenderer.isAnimated(project, slide: index) else { return false }
            var ids = project.scene(intersecting: project.viewport(ofSlide: index))
                .filter { $0.layer.opacity > 0 }.compactMap { $0.layer.image?.assetID }
            if let id = project.slides[index].background.imageAssetID { ids.append(id) }
            return ids.contains { id in assets[id].map { images.hasHDR(for: $0) } == true }
        }
    }

    static func render(_ project: Project, slide index: Int, images: HDRExportImageSource, scale: Double,
                       sdrBase: CGImage? = nil) throws -> CIImage {
        guard let gpu = GPUSceneRenderer.shared,
              let graph = gpu.slide(project, index: index, images: images, scale: scale,
                                    hdrReferenceImages: images.sdr),
              let reference = gpu.slide(project, index: index, images: images.reference, scale: scale,
                                        hdrReferenceImages: images.sdr),
              let base = sdrBase ?? CarouselExporter.renderStill(project, slide: index, images: images.sdr, scale: scale),
              let opaqueBase = ExportCompositing.overWhite(base) else { throw HDRExportError.rendererUnavailable }
        let width = Int((project.format.width * scale).rounded()), height = Int((project.format.height * scale).rounded())
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let alignment = CGAffineTransform(translationX: 0, y: Double(height) - project.format.height * scale)
        func freeze(_ image: CIImage) throws -> CIImage {
            let opaque = image.transformed(by: alignment)
                .composited(over: CIImage(color: .white).cropped(to: bounds)).cropped(to: bounds)
            // Freeze scene/seam working-space semantics before transferring light in linear RGB.
            guard let rendered = context.createCGImage(opaque, from: bounds, format: .RGBAf, colorSpace: extendedSRGB) else {
                throw HDRExportError.rendererUnavailable
            }
            return CIImage(cgImage: rendered, options: [.expandToHDR: true])
        }
        let expanded = try freeze(graph), baseline = try freeze(reference)
        guard let boosted = gpu.hdrBoostKernel.apply(extent: bounds, arguments: [CIImage(cgImage: opaqueBase), expanded, baseline]),
              let rendered = linear.createCGImage(boosted, from: bounds, format: .RGBAf, colorSpace: linearSRGB) else {
            throw HDRExportError.rendererUnavailable
        }
        return CIImage(cgImage: rendered, options: [.expandToHDR: true])
    }

    static func hasGainMap(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
            || CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
    }

    /// Writes to a temporary file and validates before replacing the destination. An encoder
    /// failure must not leave an SDR file masquerading as a successful HDR export.
    static func write(sdr: CGImage, hdr: CIImage, options: ExportOptions, to url: URL) throws {
        guard options.supportsHDR, let opaque = ExportCompositing.overWhite(sdr) else { throw HDRExportError.encodingFailed }
        let peak = maximumLinearRGB(hdr)
        guard peak.isFinite, peak > 1.01 else { throw HDRExportError.encodingFailed }
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "OpenSCRL-HDR-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let temporary = tempDir.appending(path: "validate.\(options.stillFormat.fileExtension)")
        let encoding: [CIImageRepresentationOption: Any] = [
            .hdrImage: hdr.settingContentHeadroom(Float(max(1, peak))), .hdrGainMapAsRGB: true,
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: options.jpegQuality,
        ]
        let base = CIImage(cgImage: opaque)
        if options.stillFormat == .heic {
            try context.writeHEIFRepresentation(of: base, to: temporary, format: .RGBA8, colorSpace: HexColor.srgb, options: encoding)
        } else {
            try context.writeJPEGRepresentation(of: base, to: temporary, colorSpace: HexColor.srgb, options: encoding)
        }
        guard hasGainMap(temporary),
              let decoded = CIImage(contentsOf: temporary, options: [.expandToHDR: true]),
              decoded.contentHeadroom > 1 else { throw HDRExportError.encodingFailed }
        // Data.write(.atomic) also preserves any existing destination if the final write fails.
        try Data(contentsOf: temporary).write(to: url, options: .atomic)
    }
}
