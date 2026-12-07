import AppKit
import CoreImage
import Darwin
import ImageIO
@testable import OpenSCRL

@main
@MainActor
struct HDRExportChecks {
    static var checks = 0
    static let size = CGRect(x: 0, y: 0, width: 192, height: 128)
    static func expect(_ value: Bool, _ message: String) {
        precondition(value, message); checks += 1
    }
    static func sample(_ image: CIImage, x: Int, y: Int) -> Float {
        var pixel = [Float](repeating: 0, count: 4)
        HDRStillExporter.context.render(image, toBitmap: &pixel, rowBytes: 16,
            bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf,
            colorSpace: HDRStillExporter.linearSRGB)
        return max(pixel[0], pixel[1], pixel[2])
    }
    static func pixels(_ image: CGImage) -> [UInt8] {
        let cg = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                           bytesPerRow: image.width * 4, space: HexColor.srgb,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: cg.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }
    static func linearPixels(_ image: CIImage, in rect: CGRect) -> [Float] {
        let w = Int(rect.width), h = Int(rect.height)
        var data = [Float](repeating: 0, count: w * h * 4)
        HDRStillExporter.context.render(image, toBitmap: &data, rowBytes: w * 16,
            bounds: rect, format: .RGBAf, colorSpace: HDRStillExporter.linearSRGB)
        return data
    }
    static func asset(_ id: String, file: URL, width: Double = 192, height: Double = 128,
                      origin: MediaOrigin? = nil) -> MediaAsset {
        MediaAsset(id: id, name: id, fileName: file.lastPathComponent, mime: "image/jpeg",
                   contentType: "public.jpeg", width: width, height: height,
                   size: 0, hash: id, mediaKind: .image, duration: 0, origin: origin)
    }
    static func photo(_ id: String = "hdr", x: Double = 0, width: Double = 192) -> Layer {
        Layer(id: id, name: id, x: x, y: 0, width: width, height: 128,
              content: .image(ImageProperties(assetID: "hdr")))
    }
    static func overlay(opacity: Double = 1, width: Double = 96) -> Layer {
        Layer(id: "cover", name: "cover", x: 0, y: 0, width: width, height: 128, opacity: opacity,
              content: .shape(ShapeProperties(shape: .rect, fill: "#808080")))
    }
    static func expanded(_ url: URL) -> CIImage {
        CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true])!
    }
    static func main() async throws {
        setbuf(stdout, nil)
        guard GPUSceneRenderer.shared != nil else { fatalError("Metal scene renderer unavailable") }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var options = ExportOptions(stillFormat: .jpeg, jpegQuality: 1, scale: 1, frameRate: 30, adaptiveHDR: true)
        let sdr = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: size)
        let hdr = CIImage(color: CIColor(red: 4, green: 4, blue: 4, alpha: 1,
                                        colorSpace: HDRStillExporter.linearSRGB)!).cropped(to: size)
        let base = HDRStillExporter.context.createCGImage(sdr, from: size, format: .RGBA8, colorSpace: HexColor.srgb)!
        let sourceURL = output.appending(path: "source-hdr.jpg")
        try HDRStillExporter.write(sdr: base, hdr: hdr, options: options, to: sourceURL)
        expect(HDRStillExporter.hasGainMap(sourceURL), "Synthetic fixture has a gain map")
        expect(expanded(sourceURL).contentHeadroom > 1, "Synthetic fixture has HDR headroom")
        let sdrURL = output.appending(path: "source-sdr.png")
        try ImageDecoding.pngData(base)!.write(to: sdrURL)
        let media = MediaStore()
        let hdrAsset = asset("hdr", file: sourceURL), sdrAsset = asset("sdr", file: sdrURL)
        media.register("hdr", original: sourceURL, origin: nil)
        media.register("sdr", original: sdrURL, origin: nil)
        var project = Project(format: CanvasFormat(name: "HDR check", width: 192, height: 128))
        project.assets = [hdrAsset, sdrAsset]
        project.slides[0].layers = [photo(), overlay()]
        var sdrPhoto = photo("sdr-photo"); sdrPhoto.image?.assetID = "sdr"
        project.slides.append(Slide(id: "sdr-slide", background: .white, layers: [sdrPhoto]))
        let images = ExportImageSource(media: media)
        let hdrImages = HDRExportImageSource(media: media, sdr: images)
        expect(HDRStillExporter.sourceSlideIndices(project, slides: [0, 1], images: hdrImages) == [0],
               "Only the HDR slide is offered to the UI")
        let graph = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
        expect(sample(graph, x: 32, y: 64) < 0.3, "Opaque SDR shape removes the HDR boost")
        expect(sample(graph, x: 152, y: 64) > 2, "Uncovered photo retains HDR highlights")
        for format in [Preferences.StillFormat.jpeg, .heic] {
            options.stillFormat = format
            let folder = output.appending(path: format.rawValue)
            let files = try await CarouselExporter.exportAll(project, media: media, options: options, into: folder,
                hdrReport: { report in
                    precondition(report.sourceSlideIndices == [0] && report.hdrSlideIndices == [0], "Report identifies HDR output")
                }) { _, _, _ in }
            expect(files.count == 2, "Mixed HDR/SDR carousel exports both slides")
            expect(HDRStillExporter.hasGainMap(files[0]), "\(format) output contains a gain map")
            expect(!HDRStillExporter.hasGainMap(files[1]), "SDR-only \(format) output has no gain map")
            let decoded = expanded(files[0])
            expect(decoded.contentHeadroom > 1, "\(format) output retains headroom")
            expect(sample(decoded, x: 32, y: 64) < 0.4, "\(format) gain map does not boost the shape")
            expect(sample(decoded, x: 152, y: 64) > 2, "\(format) expanded output retains the photo boost")
            // Normal export is the exact base supplied to the gain-map encoder. Compare the
            // decoded file to that base with a tolerance for lossy JPEG/HEIC compression.
            let normal = CarouselExporter.renderStill(project, slide: 0, images: images, scale: 1)!
            let decodedBase = CIImage(contentsOf: files[0], options: [.expandToHDR: false])!
            let reference = CIImage(cgImage: ExportCompositing.overWhite(normal)!)
            for x in [32, 152] {
                expect(abs(sample(decodedBase, x: x, y: 64) - sample(reference, x: x, y: 64)) < 0.04,
                       "\(format) SDR base matches normal export")
            }
        }
        project.slides[0].layers = [photo(), overlay(width: 192)]
        let coveredURL = output.appending(path: "fully-covered.heic")
        let covered = try await CarouselExporter.exportSlide(project, slide: 0, media: media, options: options, to: coveredURL) { _ in }
        expect(covered.sourceSlideIndices == [0] && covered.hdrSlideIndices.isEmpty, "Covered sources report SDR output")
        expect(!HDRStillExporter.hasGainMap(coveredURL), "Fully covered HDR photo exports as normal SDR")
        project.slides[0].layers = [photo(), overlay(opacity: 0.5, width: 192)]
        let translucent = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
        let attenuated = sample(translucent, x: 96, y: 64)
        expect(attenuated > 0.3 && attenuated < sample(expanded(sourceURL), x: 96, y: 64) - 0.5,
               "Translucent overlays attenuate highlights")
        var firstSDRPhoto = sdrPhoto; firstSDRPhoto.id = "sdr-first"
        project.slides[0].layers = [firstSDRPhoto]
        do {
            _ = try await CarouselExporter.exportSlide(project, slide: 0, media: media, options: options,
                                                       to: output.appending(path: "should-not-exist.heic")) { _ in }
            fatalError("Explicit HDR on an SDR selection must report no HDR content")
        } catch HDRExportError.noHDRContent { checks += 1 }
        // PNG is always normal SDR, regardless of a saved HDR preference.
        options.stillFormat = .png
        let png = output.appending(path: "sdr.png")
        _ = try await CarouselExporter.exportSlide(project, slide: 0, media: media, options: options, to: png) { _ in }
        expect(!HDRStillExporter.hasGainMap(png), "PNG ignores the HDR flag")
        // World coordinates, not ownership, determine which slides contain HDR photos.
        project.slides[0].layers = [photo(x: 96, width: 192)]
        project.slides[1].layers = []
        expect(HDRStillExporter.sourceSlideIndices(project, slides: [0, 1], images: hdrImages) == [0, 1],
               "Seam-spanning photo is detected on both slides")
        for scale in [1.0, 2.0] {
            let next = try HDRStillExporter.render(project, slide: 1, images: hdrImages, scale: scale)
            expect(sample(next, x: Int(32 * scale), y: Int(64 * scale)) > 2, "Cross-slide HDR geometry at \(scale)x")
            expect(sample(next, x: Int(152 * scale), y: Int(64 * scale)) <= 1.01, "Cross-slide HDR stays inside its frame")
        }
        // The HDR graph uses exactly the same local masks, crop transforms, borders and
        // shadows. A constant fixture makes coverage visible without color-pattern noise.
        project.slides = [.blank()]
        for mask in ImageMask.allCases {
            var layer = photo()
            layer.image?.mask = mask; layer.image?.cornerRadius = 20
            layer.image?.cropScale = 1.3; layer.image?.cropOffsetX = 0.2
            layer.image?.strokeWidth = 6; layer.image?.stroke = "#808080"
            layer.rotation = 9; layer.opacity = 0.8
            layer.shadow = Shadow(blur: 8, offsetX: 5, offsetY: 3)
            project.slides[0].layers = [layer]
            for scale in [1.0, 2.0] {
                let image = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: scale)
                expect(HDRStillExporter.maximumLinearRGB(image) > 1, "\(mask) retains highlights at \(scale)x")
                var referenceProject = project
                referenceProject.slides[0].layers[0].image?.assetID = "sdr"
                referenceProject.slides[0].layers.append(Layer(id: "text", name: "text", x: 30, y: 40, width: 130, height: 50,
                    rotation: -8, content: .text(TextProperties(text: "HDR", fontSize: 32, fill: "#223344", strokeWidth: 1))))
                referenceProject.slides[0].layers.append(overlay(opacity: 0.3, width: 80))
                let extended = try HDRStillExporter.render(referenceProject, slide: 0, images: hdrImages, scale: scale)
                let converted = HDRStillExporter.context.createCGImage(extended, from: extended.extent, format: .RGBA8, colorSpace: HexColor.srgb)!
                let normal = CarouselExporter.renderStill(referenceProject, slide: 0, images: images, scale: scale)!
                let errors = zip(pixels(normal), pixels(converted)).map { abs(Int($0) - Int($1)) }
                expect(errors.max()! <= 3, "\(mask) geometry/text/shape matches normal SDR at \(scale)x")
            }
        }
        project.slides[0].layers = []
        project.slides[0].background = .image(BackgroundImage(assetID: "hdr", blur: 8, dim: 0.2))
        expect(HDRStillExporter.sourceSlideIndices(project, slides: [0], images: hdrImages) == [0], "HDR background is detected")
        let backdrop = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
        expect(sample(backdrop, x: 96, y: 64) > 1, "Blurred and dimmed HDR background retains highlights")
        project.slides[0].background = .image(BackgroundImage(assetID: "hdr", blur: 8, dim: 1))
        let dimmed = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
        expect(HDRStillExporter.maximumLinearRGB(dimmed) < 0.01, "Fully dimmed background has no boost")
        project.slides[0].background = .white
        for version in [1, 2] {
            for style in [SeamStyle.seamless, .soft] {
                for edge in SeamEdgeStyle.allCases {
                    let back = photo("back", x: -32)
                    var front = photo("front", x: 32)
                    front.image?.seamBlend = SeamBlend(targetLayerID: back.id, width: 40,
                        offsetX: 4, style: style, edgeStyle: edge, version: version,
                        tilt: 0.3, curve: 0.2, wave: 0.1, luminosity: 0.3)
                    project.slides[0].layers = [back, front]
                    let image = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
                    expect(sample(image, x: 96, y: 64) > 2, "Seam v\(version) \(style) \(edge) preserves HDR inside overlap")
                    // Opaque content above the entire blend suppresses both HDR partners.
                    project.slides[0].layers.append(overlay(width: 192))
                    let coveredBlend = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
                    expect(HDRStillExporter.maximumLinearRGB(coveredBlend) < 0.3, "Overlay suppresses HDR seam output")
                }
            }
        }
        // Color gamut alone must never be mistaken for dynamic range.
        let p3Space = CGColorSpace(name: CGColorSpace.displayP3)!
        let p3Image = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0, alpha: 1, colorSpace: p3Space)!).cropped(to: size)
        let p3URL = output.appending(path: "wide-gamut-sdr.jpg")
        try HDRStillExporter.context.writeJPEGRepresentation(of: p3Image, to: p3URL, colorSpace: p3Space, options: [:])
        let p3Asset = asset("p3", file: p3URL)
        media.register("p3", original: p3URL, origin: nil)
        expect(hdrImages.expandedImage(for: p3Asset) == nil, "Wide-gamut SDR is not HDR")
        project.assets.append(p3Asset)
        var p3Photo = photo("p3-cover"); p3Photo.image?.assetID = "p3"
        project.slides[0].layers = [photo(), p3Photo]
        let coveredByP3 = try HDRStillExporter.render(project, slide: 0, images: hdrImages, scale: 1)
        expect(HDRStillExporter.maximumLinearRGB(coveredByP3) <= 1.01, "Opaque wide-gamut SDR photo suppresses all HDR boost")

        // Textured high-contrast synthetic HDR photo (4000x2000): sharp black/white SDR edge
        // patterns on the left half and an HDR patch on the right, placed downscaled into a
        // 500x250 cell (8x downscale). Paired full-res expanded/reference decodes must cancel
        // cleanly on SDR edges with zero halo, and cropping to the SDR region must export SDR.
        let hiW = 4000, hiH = 2000
        let hiRect = CGRect(x: 0, y: 0, width: hiW, height: hiH)
        let hiCG = CGContext(data: nil, width: hiW, height: hiH, bitsPerComponent: 8,
                             bytesPerRow: hiW * 4, space: HexColor.srgb,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        hiCG.setFillColor(CGColor(colorSpace: HexColor.srgb, components: [0.5, 0.5, 0.5, 1])!)
        hiCG.fill(hiRect)
        // Sharp high-contrast SDR edge patterns across x in 0..<2400: thin and medium black/white
        // vertical bars, horizontal bars, and checkerboard cells.
        for x in stride(from: 0, to: 1200, by: 8) {
            let white = ((x / 8) % 2) == 0
            let v: CGFloat = white ? 1 : 0
            hiCG.setFillColor(CGColor(colorSpace: HexColor.srgb, components: [v, v, v, 1])!)
            hiCG.fill(CGRect(x: x, y: 0, width: 8, height: 1000))
        }
        for y in stride(from: 1000, to: 2000, by: 16) {
            for x in stride(from: 0, to: 2400, by: 16) {
                let white = (((x / 16) + (y / 16)) % 2) == 0
                let v: CGFloat = white ? 1 : 0
                hiCG.setFillColor(CGColor(colorSpace: HexColor.srgb, components: [v, v, v, 1])!)
                hiCG.fill(CGRect(x: x, y: y, width: 16, height: 16))
            }
        }
        for x in stride(from: 1200, to: 2400, by: 64) {
            let white = ((x / 64) % 2) == 0
            let v: CGFloat = white ? 1 : 0
            hiCG.setFillColor(CGColor(colorSpace: HexColor.srgb, components: [v, v, v, 1])!)
            hiCG.fill(CGRect(x: x, y: 0, width: 64, height: 1000))
        }
        // Bright SDR base for the HDR patch on the right (x in 2800..<3800, y in 400..<1600).
        let hdrPatch = CGRect(x: 2800, y: 400, width: 1000, height: 1200)
        hiCG.setFillColor(CGColor(colorSpace: HexColor.srgb, components: [0.85, 0.85, 0.85, 1])!)
        hiCG.fill(hdrPatch)
        let hiSDRBase = hiCG.makeImage()!
        let hiHDRPatch = CIImage(color: CIColor(red: 4, green: 4, blue: 4, alpha: 1,
                                                colorSpace: HDRStillExporter.linearSRGB)!).cropped(to: hdrPatch)
        let hiHDRImage = hiHDRPatch.composited(over: CIImage(cgImage: hiSDRBase)).cropped(to: hiRect)
        let texturedURL = output.appending(path: "textured-4000-hdr.jpg")
        options.stillFormat = .jpeg
        try HDRStillExporter.write(sdr: hiSDRBase, hdr: hiHDRImage, options: options, to: texturedURL)
        expect(HDRStillExporter.hasGainMap(texturedURL), "4000px textured synthetic fixture has a gain map")
        expect(expanded(texturedURL).contentHeadroom > 1.01, "4000px textured synthetic fixture has HDR headroom")

        let texturedMedia = MediaStore()
        let texturedAsset = asset("textured-hdr", file: texturedURL, width: Double(hiW), height: Double(hiH))
        texturedMedia.register(texturedAsset.id, original: texturedURL, origin: nil)
        var hiProject = Project(format: CanvasFormat(name: "Downscaled HDR", width: 500, height: 250))
        hiProject.assets = [texturedAsset]
        hiProject.slides[0].layers = [
            Layer(id: "hi-photo", name: "hi-photo", x: 0, y: 0, width: 500, height: 250,
                  content: .image(ImageProperties(assetID: texturedAsset.id)))
        ]
        let hiImages = ExportImageSource(media: texturedMedia)
        let hiHDRImages = HDRExportImageSource(media: texturedMedia, sdr: hiImages)
        let hiBase = CarouselExporter.renderStill(hiProject, slide: 0, images: hiImages, scale: 1)!
        let hiRendered = try HDRStillExporter.render(hiProject, slide: 0, images: hiHDRImages, scale: 1, sdrBase: hiBase)
        let sdrEdgeRegion = CGRect(x: 0, y: 0, width: 260, height: 250)
        expect(HDRStillExporter.maximumLinearRGB(hiRendered.cropped(to: sdrEdgeRegion)) <= 1.01,
               "Downscaled sharp SDR edges inside HDR photo have no >1.01 headroom")
        let renderedEdge = linearPixels(hiRendered, in: sdrEdgeRegion)
        let baseEdge = linearPixels(CIImage(cgImage: ExportCompositing.overWhite(hiBase)!), in: sdrEdgeRegion)
        var maxEdgeBoost: Float = 0
        for i in stride(from: 0, to: renderedEdge.count, by: 4) {
            for c in 0..<3 {
                maxEdgeBoost = max(maxEdgeBoost, renderedEdge[i + c] - baseEdge[i + c])
            }
        }
        expect(maxEdgeBoost < 0.01, "Downscaled sharp SDR edges have zero boost above SDR base (got \(maxEdgeBoost))")
        expect(sample(hiRendered, x: 412, y: 125) > 2, "Downscaled HDR patch retains HDR highlights")

        // Cropping the same 4000px HDR photo to only its SDR edge region must export as SDR.
        var croppedProject = Project(format: CanvasFormat(name: "Cropped SDR-only", width: 250, height: 250))
        croppedProject.assets = [texturedAsset]
        croppedProject.slides[0].layers = [
            Layer(id: "cropped-sdr", name: "cropped-sdr", x: 0, y: 0, width: 250, height: 250,
                  content: .image(ImageProperties(assetID: texturedAsset.id, cropOffsetX: -0.5, cropOffsetY: 0, cropScale: 1)))
        ]
        for format in [Preferences.StillFormat.jpeg, .heic] {
            options.stillFormat = format
            let croppedURL = output.appending(path: "cropped-sdr-only.\(format.fileExtension)")
            let report = try await CarouselExporter.exportSlide(croppedProject, slide: 0, media: texturedMedia,
                                                                options: options, to: croppedURL) { _ in }
            expect(report.sourceSlideIndices == [0] && report.hdrSlideIndices.isEmpty,
                   "SDR-only crop of 4000px HDR photo reports SDR output for \(format)")
            expect(!HDRStillExporter.hasGainMap(croppedURL),
                   "SDR-only crop of 4000px HDR photo does not export as HDR (\(format))")
        }

        // Shared inspection cache avoids repeated decodes across sheet count, preflight, and export,
        // while invalidating when the underlying file or bookmark changes.
        let cacheDir = output.appending(path: "cache-check", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let mutableURL = cacheDir.appending(path: "mutable.jpg")
        try Data(contentsOf: sdrURL).write(to: mutableURL)
        let cacheMedia = MediaStore()
        let cachedHDRAsset = asset("cached-hdr", file: sourceURL, origin: MediaOrigin.file(sourceURL))
        let mutableAsset = asset("mutable", file: mutableURL, origin: MediaOrigin.file(mutableURL))
        cacheMedia.register(cachedHDRAsset.id, original: sourceURL, origin: cachedHDRAsset.origin)
        cacheMedia.register(mutableAsset.id, original: mutableURL, origin: mutableAsset.origin)
        var cacheProject = Project(format: CanvasFormat(name: "Cache check", width: 192, height: 128))
        cacheProject.assets = [cachedHDRAsset, mutableAsset]
        cacheProject.slides[0].layers = [
            Layer(id: "c0", name: "c0", x: 0, y: 0, width: 192, height: 128,
                  content: .image(ImageProperties(assetID: cachedHDRAsset.id)))
        ]
        cacheProject.slides.append(Slide(id: "c-slide-1", background: .white, layers: [
            Layer(id: "c1", name: "c1", x: 0, y: 0, width: 192, height: 128,
                  content: .image(ImageProperties(assetID: mutableAsset.id)))
        ]))
        let sheetScan = await CarouselExporter.hdrSlideIndices(cacheProject, media: cacheMedia)
        expect(sheetScan == [0], "Initial sheet scan finds only slide 0")
        let afterSheet = cacheMedia.hdrInspectionCache.inspectionCount
        expect(afterSheet == 2, "Sheet scan inspects each asset once (got \(afterSheet))")
        let preflightScan = await CarouselExporter.hdrSlideIndices(cacheProject, media: cacheMedia)
        expect(preflightScan == [0], "Preflight scan matches sheet scan")
        expect(cacheMedia.hdrInspectionCache.inspectionCount == afterSheet,
               "Preflight scan reuses inspection cache without re-decoding")
        options.stillFormat = .jpeg
        _ = try await CarouselExporter.exportAll(cacheProject, media: cacheMedia, options: options,
                                                 into: cacheDir.appending(path: "export")) { _, _, _ in }
        expect(cacheMedia.hdrInspectionCache.inspectionCount == afterSheet,
               "Carousel export reuses inspection cache without re-scanning")
        // Overwrite the SDR file on disk with HDR content; mtime/size/inode change invalidates cache.
        try Data(contentsOf: sourceURL).write(to: mutableURL, options: .atomic)
        let afterDiskChange = await CarouselExporter.hdrSlideIndices(cacheProject, media: cacheMedia)
        expect(afterDiskChange == [0, 1], "Modified original on disk invalidates HDR inspection cache")
        expect(cacheMedia.hdrInspectionCache.inspectionCount == afterSheet + 1,
               "Only the modified asset is re-inspected")
        // Changing the asset's origin bookmark also invalidates the cache entry.
        var relinkedProject = cacheProject
        let relinkedOrigin = MediaOrigin.file(sdrURL)
        relinkedProject.assets[1].origin = relinkedOrigin
        let afterRelink = await CarouselExporter.hdrSlideIndices(relinkedProject, media: cacheMedia)
        expect(afterRelink == [0], "Updated bookmark invalidates cached HDR status")

        // HDRStillExporter.write validates in temporaryDirectory, never leaving hidden sibling
        // files in the destination directory or temporary folders behind.
        let cleanDir = output.appending(path: "clean-dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cleanDir, withIntermediateDirectories: true)
        let beforeTemp = Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
            .filter { $0.hasPrefix("OpenSCRL-HDR-") } ?? [])
        let cleanTarget = cleanDir.appending(path: "output.jpg")
        try HDRStillExporter.write(sdr: base, hdr: hdr, options: options, to: cleanTarget)
        let destContents = try FileManager.default.contentsOfDirectory(atPath: cleanDir.path)
        expect(destContents == ["output.jpg"], "Destination directory has no hidden sibling files (got \(destContents))")
        do {
            try HDRStillExporter.write(sdr: base, hdr: CIImage(cgImage: base), options: options,
                                       to: cleanDir.appending(path: "failed.jpg"))
            fatalError("SDR-only write must fail validation")
        } catch HDRExportError.encodingFailed { checks += 1 }
        let destAfterFail = try FileManager.default.contentsOfDirectory(atPath: cleanDir.path)
        expect(destAfterFail == ["output.jpg"], "Failed HDR write leaves no files in destination directory")
        let afterTemp = Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
            .filter { $0.hasPrefix("OpenSCRL-HDR-") } ?? [])
        expect(afterTemp == beforeTemp, "Temporary HDR validation folders are cleaned up on every path")

        print("PASS: \(checks) HDR export checks; artifacts: \(output.path)")
    }
}
