import Foundation
import CoreGraphics

struct ExportOptions: Sendable {
    var stillFormat: Preferences.StillFormat
    var jpegQuality: Double
    var scale: Double
    var frameRate: Int
    /// Adaptive gain-map output for JPEG/HEIC stills; PNG and MP4 keep their usual path.
    var adaptiveHDR = false

    var supportsHDR: Bool { stillFormat != .png }

    static var current: ExportOptions {
        ExportOptions(stillFormat: Preferences.stillFormat, jpegQuality: Preferences.jpegQuality,
                      scale: Preferences.exportScale, frameRate: Preferences.videoFrameRate,
                      adaptiveHDR: Preferences.adaptiveHDR)
    }
}

/// Renders slides to files. Static slides become images; slides with GIFs or videos become MP4s.
enum CarouselExporter {
    /// Metadata availability for a stable project/slide snapshot, off the UI actor.
    static func hdrSlideIndices(_ project: Project, media: MediaStore, slides: [Int]? = nil) async -> [Int] {
        let images = ExportImageSource(media: media)
        await images.prepareMedia(for: project.usedAssets)
        return HDRStillExporter.sourceSlideIndices(project, slides: slides ?? Array(project.slides.indices),
            images: HDRExportImageSource(media: media, sdr: images))
    }

    static func renderStill(_ project: Project, slide index: Int, images: ExportImageSource, scale: Double) -> CGImage? {
        let width = Int((project.format.width * scale).rounded()), height = Int((project.format.height * scale).rounded())
        if let gpu = GPUSceneRenderer.shared,
           let graph = gpu.slide(project, index: index, images: images, scale: scale) {
            let aligned = graph.transformed(by: CGAffineTransform(translationX: 0,
                                    y: Double(height) - project.format.height * scale))
            if let image = gpu.context.createCGImage(aligned, from: CGRect(x: 0, y: 0, width: width, height: height),
                                                     format: .RGBA8, colorSpace: HexColor.srgb) {
                return image
            }
        }
        guard let cg = ImageDecoding.makeContext(width: width, height: height) else { return nil }
        cg.interpolationQuality = .high
        cg.scaleBy(x: scale, y: scale)
        Renderer.drawSlide(project, index: index, cg: cg, images: images)
        return cg.makeImage()
    }

    static func encode(_ image: CGImage, options: ExportOptions) -> Data? {
        if options.stillFormat == .png { return ImageDecoding.pngData(image) }
        // JPEG and HEIC stills are opaque: composite alpha over white before encoding.
        guard let opaque = ExportCompositing.overWhite(image) else { return nil }
        switch options.stillFormat {
        case .png: return ImageDecoding.pngData(image)
        case .jpeg: return ImageDecoding.encode(opaque, type: "public.jpeg", quality: options.jpegQuality)
        case .heic: return ImageDecoding.encode(opaque, type: "public.heic", quality: options.jpegQuality)
        }
    }

    /// File extension a slide exports to.
    static func fileExtension(_ project: Project, slide index: Int, options: ExportOptions) -> String {
        VideoSlideRenderer.isAnimated(project, slide: index) ? "mp4" : options.stillFormat.fileExtension
    }

    /// Same SDR base as normal export, with an adaptive gain map only for visible HDR.
    @discardableResult
    static func writeStill(_ project: Project, slide index: Int, images: ExportImageSource,
                           hdrImages: HDRExportImageSource?, options: ExportOptions, to url: URL) throws -> Bool {
        guard let image = renderStill(project, slide: index, images: images, scale: options.scale) else { throw ExportError.renderFailed }
        if options.adaptiveHDR && options.supportsHDR, let hdrImages,
           !HDRStillExporter.sourceSlideIndices(project, slides: [index], images: hdrImages, allowAnimated: true).isEmpty {
            let hdr = try HDRStillExporter.render(project, slide: index, images: hdrImages, scale: options.scale, sdrBase: image)
            // Fully covered or dimmed photos are valid SDR output, even when the source is HDR.
            if HDRStillExporter.maximumLinearRGB(hdr) > 1.01 {
                try HDRStillExporter.write(sdr: image, hdr: hdr, options: options, to: url)
                return true
            }
        }
        guard let data = encode(image, options: options) else { throw ExportError.renderFailed }
        try data.write(to: url, options: .atomic)
        return false
    }

    /// Writes one slide to `url` (an image, or an MP4 for animated slides when `allowVideo`).
    @discardableResult
    static func exportSlide(_ project: Project, slide index: Int, media: MediaStore, options: ExportOptions, to url: URL,
                            allowVideo: Bool = true, progress: @escaping @Sendable (Double) -> Void) async throws -> HDRExportReport {
        if allowVideo && VideoSlideRenderer.isAnimated(project, slide: index) {
            try await VideoSlideRenderer.render(project: project, slide: index, media: media, scale: options.scale, fps: options.frameRate, to: url, progress: progress)
            return HDRExportReport()
        }
        let images = ExportImageSource(media: media)
        await images.preparePosters(for: project.placedAssets)
        let hdrImages = options.adaptiveHDR && options.supportsHDR ? HDRExportImageSource(media: media, sdr: images) : nil
        let sources = hdrImages.map { HDRStillExporter.sourceSlideIndices(project, slides: [index], images: $0, allowAnimated: true) } ?? []
        if hdrImages != nil && sources.isEmpty { throw HDRExportError.noHDRContent }
        let hdr = try writeStill(project, slide: index, images: images, hdrImages: hdrImages, options: options, to: url)
        progress(1)
        return HDRExportReport(sourceSlideIndices: sources, hdrSlideIndices: hdr ? [index] : [])
    }

    /// Exports every slide, in posting order, into `folder` as 01.png, 02.mp4, …
    static func exportAll(_ project: Project, media: MediaStore, options: ExportOptions, into folder: URL,
                          hdrReport: @escaping @Sendable (HDRExportReport) async -> Void = { _ in },
                          progress: @escaping @Sendable (_ slide: Int, _ fraction: Double, _ video: Bool) -> Void) async throws -> [URL] {
        let images = ExportImageSource(media: media)
        await images.prepareMedia(for: project.usedAssets)
        let hdrImages = options.adaptiveHDR && options.supportsHDR ? HDRExportImageSource(media: media, sdr: images) : nil
        let sources = hdrImages.map { HDRStillExporter.sourceSlideIndices(project, slides: Array(project.slides.indices), images: $0) } ?? []
        if hdrImages != nil && sources.isEmpty && project.slides.indices.contains(where: { !VideoSlideRenderer.isAnimated(project, slide: $0) }) {
            throw HDRExportError.noHDRContent
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var report = HDRExportReport(sourceSlideIndices: sources)
        var files: [URL] = []
        for index in project.slides.indices {
            try Task.checkCancellation()
            let number = String(format: "%02d", index + 1)
            if VideoSlideRenderer.isAnimated(project, slide: index) {
                let url = folder.appending(path: "\(number).mp4")
                progress(index, 0, true)
                try await VideoSlideRenderer.render(project: project, slide: index, media: media, scale: options.scale, fps: options.frameRate, to: url) { fraction in
                    progress(index, fraction, true)
                }
                files.append(url)
            } else {
                progress(index, 0, false)
                let url = folder.appending(path: "\(number).\(options.stillFormat.fileExtension)")
                if try writeStill(project, slide: index, images: images, hdrImages: hdrImages, options: options, to: url) {
                    report.hdrSlideIndices.append(index)
                }
                files.append(url)
                progress(index, 1, false)
            }
        }
        await hdrReport(report)
        return files
    }

    /// Zips a folder using the system's archiver (the same one Finder's Compress uses).
    static func zip(folder: URL, to destination: URL) throws {
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinatorError) { zipURL in
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: zipURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if let error = coordinatorError ?? copyError { throw error }
    }

    static func safeFileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }
}
