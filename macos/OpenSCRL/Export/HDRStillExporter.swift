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

/// Task-local provider. Editor and normal export continue using their SDR ImageIO decodes.
/// Lazy CIImages retain the original bytes, including gain maps, until encoding finishes.
final class HDRExportImageSource: GPUImageProviding {
    let sdr: ExportImageSource
    private let media: MediaStore
    private var originals: [String: CIImage] = [:]
    private var inspected: Set<String> = []

    init(media: MediaStore, sdr: ExportImageSource) { self.media = media; self.sdr = sdr }

    func expandedImage(for asset: MediaAsset) -> CIImage? {
        guard asset.mediaKind == .image else { return nil }
        if inspected.contains(asset.id) { return originals[asset.id] }
        inspected.insert(asset.id)
        guard let data = media.data(for: asset),
              let image = CIImage(data: data, options: [.applyOrientationProperty: true, .expandToHDR: true]),
              image.contentHeadroom > 1.01 else { return nil }
        let aligned = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        originals[asset.id] = aligned
        return aligned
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
            return ids.contains { id in assets[id].flatMap { images.expandedImage(for: $0) } != nil }
        }
    }

    static func render(_ project: Project, slide index: Int, images: HDRExportImageSource, scale: Double,
                       sdrBase: CGImage? = nil) throws -> CIImage {
        guard let gpu = GPUSceneRenderer.shared,
              let graph = gpu.slide(project, index: index, images: images, scale: scale,
                                    hdrReferenceImages: images.sdr),
              let reference = gpu.slide(project, index: index, images: images.sdr, scale: scale,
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

    /// Writes to a sibling file and validates before replacing the destination. An encoder
    /// failure must not leave an SDR file masquerading as a successful HDR export.
    static func write(sdr: CGImage, hdr: CIImage, options: ExportOptions, to url: URL) throws {
        guard options.supportsHDR, let opaque = ExportCompositing.overWhite(sdr) else { throw HDRExportError.encodingFailed }
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).\(options.stillFormat.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let peak = maximumLinearRGB(hdr)
        guard peak.isFinite, peak > 1.01 else { throw HDRExportError.encodingFailed }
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
