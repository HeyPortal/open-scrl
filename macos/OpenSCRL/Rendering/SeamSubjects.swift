import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Finds the people and objects in each photo of a join, once per match. The masks are
/// saved with the join, so playback and export never run Vision.
enum SeamSubjects {
    /// Subject coverage of one photo, as a gray image covering its layer frame.
    struct Mask {
        let image: CGImage
        let item: SceneItem
    }

    /// Detections for one matching run, so a photo shared by two joins runs Vision once.
    final class Cache {
        private var masks: [SeamSource: Mask?] = [:]

        func mask(for item: SceneItem, images: ImageProviding, assets: [String: MediaAsset]) -> Mask? {
            let key = SeamSource(item.layer)
            if let cached = masks[key] {
                // The mask covers the photo's own frame; only its placement can differ.
                return cached.map { Mask(image: $0.image, item: item) }
            }
            let mask = SeamSubjects.detect(item, images: images, assets: assets)
            masks[key] = .some(mask)
            return mask
        }
    }

    /// Detects subjects in `item` as drawn (crop, mask and rotation box), at up to 512 px.
    /// Returns nil when Vision finds nothing or isn't available.
    static func detect(_ item: SceneItem, images: ImageProviding, assets: [String: MediaAsset]) -> Mask? {
        let layer = item.layer
        guard layer.width > 0, layer.height > 0 else { return nil }
        let scale = min(1, 512 / max(layer.width, layer.height))
        let w = max(8, Int((layer.width * scale).rounded())), h = max(8, Int((layer.height * scale).rounded()))
        guard let photo = SeamRenderer.raster(item, relativeTo: item, width: w, height: h, assets: assets, images: images),
              let input = photo.image() else { return nil }
        let instances = VNGenerateForegroundInstanceMaskRequest()
        let people = VNGeneratePersonSegmentationRequest()
        people.qualityLevel = .balanced
        people.outputPixelFormat = kCVPixelFormatType_OneComponent8
        // Separate requests, so one failing never cancels the other.
        let handler = VNImageRequestHandler(cgImage: input)
        try? handler.perform([instances])
        try? handler.perform([people])
        var coverage = [Float](repeating: 0, count: w * h)
        if let observation = instances.results?.first, !observation.allInstances.isEmpty,
           let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler),
           let values = gray(buffer, width: w, height: h),
           // On landscapes, subject lifting can select a whole hillside; that's scenery.
           values.reduce(0, +) < Float(values.count) * 0.6 {
            for i in coverage.indices { coverage[i] = max(coverage[i], values[i]) }
        }
        if let buffer = people.results?.first?.pixelBuffer, let values = gray(buffer, width: w, height: h) {
            for i in coverage.indices { coverage[i] = max(coverage[i], values[i]) }
        }
        // Ignore stray detections: a subject must cover at least 0.5% of the photo.
        let found = coverage.reduce(0) { $0 + ($1 > 0.5 ? 1 : 0) }
        guard found * 200 >= coverage.count, var pixels = SeamRenderer.Pixels(width: w, height: h, draw: { _ in }) else { return nil }
        for i in coverage.indices {
            let value = UInt8(clamp(Int((coverage[i] * 255).rounded()), 0, 255))
            pixels.bytes[i * 4] = value; pixels.bytes[i * 4 + 1] = value; pixels.bytes[i * 4 + 2] = value
            pixels.bytes[i * 4 + 3] = 255
        }
        return pixels.image().map { Mask(image: $0, item: item) }
    }

    /// The mask in the foreground's local pixels (top row first), one byte per pixel.
    static func coverage(_ mask: Mask, relativeTo foreground: SceneItem, width: Int, height: Int) -> [UInt8]? {
        guard let pixels = SeamRenderer.Pixels(width: width, height: height, draw: { cg in
            let layer = foreground.layer, target = mask.item.layer
            cg.interpolationQuality = .high
            cg.scaleBy(x: Double(width) / layer.width, y: Double(height) / layer.height)
            cg.translateBy(x: layer.width / 2, y: layer.height / 2)
            cg.rotate(by: -Geometry.radians(layer.rotation))
            cg.translateBy(x: -foreground.origin.x - layer.width / 2, y: -foreground.origin.y - layer.height / 2)
            cg.translateBy(x: mask.item.origin.x + target.width / 2, y: mask.item.origin.y + target.height / 2)
            cg.rotate(by: Geometry.radians(target.rotation))
            cg.translateBy(x: -target.width / 2, y: -target.height / 2)
            Renderer.drawImageFlipped(mask.image, in: CGRect(x: 0, y: 0, width: target.width, height: target.height), cg: cg)
        }) else { return nil }
        // The mask is opaque gray, so red holds the coverage wherever the photo lands.
        return (0..<(width * height)).map { pixels.bytes[$0 * 4] }
    }

    /// The size saved with a match: the foreground's aspect, at most 96 px on the long side.
    static func storageSize(for layer: Layer) -> (width: Int, height: Int) {
        let scale = 96 / max(layer.width, layer.height, 1)
        return (clamp(Int((layer.width * scale).rounded()), 1, SeamAnalysis.maxSubjectEdge),
                clamp(Int((layer.height * scale).rounded()), 1, SeamAnalysis.maxSubjectEdge))
    }

    /// Reads a one-component Vision mask, resampled to `width` × `height` (top row first).
    private static func gray(_ buffer: CVPixelBuffer, width: Int, height: Int) -> [Float]? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_OneComponent32Float || format == kCVPixelFormatType_OneComponent8 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let sourceWidth = CVPixelBufferGetWidth(buffer), sourceHeight = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        func value(_ x: Int, _ y: Int) -> Float {
            if format == kCVPixelFormatType_OneComponent8 {
                return Float(base.loadUnaligned(fromByteOffset: y * row + x, as: UInt8.self)) / 255
            }
            return base.loadUnaligned(fromByteOffset: y * row + x * 4, as: Float.self)
        }
        var result = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let sy = clamp((Double(y) + 0.5) * Double(sourceHeight) / Double(height) - 0.5, 0, Double(sourceHeight - 1))
            let y0 = Int(sy), y1 = min(sourceHeight - 1, y0 + 1), fy = Float(sy - Double(y0))
            for x in 0..<width {
                let sx = clamp((Double(x) + 0.5) * Double(sourceWidth) / Double(width) - 0.5, 0, Double(sourceWidth - 1))
                let x0 = Int(sx), x1 = min(sourceWidth - 1, x0 + 1), fx = Float(sx - Double(x0))
                let top = value(x0, y0) * (1 - fx) + value(x1, y0) * fx
                let bottom = value(x0, y1) * (1 - fx) + value(x1, y1) * fx
                result[y * width + x] = clamp(top * (1 - fy) + bottom * fy, 0, 1)
            }
        }
        return result
    }
}
