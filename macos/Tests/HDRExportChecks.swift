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
    static func asset(_ id: String, file: URL) -> MediaAsset {
        MediaAsset(id: id, name: id, fileName: file.lastPathComponent, mime: "image/jpeg",
                   contentType: "public.jpeg", width: size.width, height: size.height,
                   size: 0, hash: id, mediaKind: .image, duration: 0)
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
        print("PASS: \(checks) HDR export checks; artifacts: \(output.path)")
    }
}
