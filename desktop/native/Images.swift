import CoreImage
import ImageIO

/// Decoded photos and movie first frames, shared by the canvas, filmstrip and sidebar so that
/// each file is read once. Reading a large JPEG takes about as long at any size, so small sizes
/// come from larger ones whenever there is one.
enum Images {
    final class Still {
        let cg: CGImage
        let image: CIImage
        init(_ cg: CGImage) { (self.cg, image) = (cg, CIImage(cgImage: cg)) }
    }
    private static let tiers = [256, 512, 1024, 2048, 4096, 8192, 16384]
    private static let previewTiers = [256, 512, 1024, 1536, 2048, 2560, 3072, 4096, 8192, 16384]
    private static let videoTiers = [256, 512, 768, 1080, 1440, 2048, 4096]
    /// Tier 0 holds the preview that cameras and editing apps put inside a photo.
    nonisolated(unsafe) private static let cache: NSCache<NSString, Still> = {
        let cache = NSCache<NSString, Still>(); cache.totalCostLimit = 96 * 1024 * 1024; return cache
    }()
    /// The sizes each file is being decoded at.
    nonisolated(unsafe) private static var loading: [String: [Int]] = [:]
    /// Files with no preview inside.
    nonisolated(unsafe) private static var bare: Set<String> = []
    private static let turn = NSCondition()

    static func clear() {
        cache.removeAllObjects()
        turn.withLock { bare = [] }
    }

    /// Rounds up to a power of two so resizing a layer keeps reusing one decoded image.
    static func tier(_ edge: CGFloat, limit: Int) -> Int {
        tiers.first { $0 >= limit || CGFloat($0) >= edge } ?? limit
    }

    /// Tighter steps for video streams so 1080-wide slides don't decode 1920px frames.
    static func videoTier(_ edge: CGFloat, limit: Int = 4096) -> Int {
        videoTiers.first { $0 >= limit || CGFloat($0) >= edge } ?? limit
    }

    private static func key(_ path: String, at seconds: Double) -> String {
        seconds > 0 ? "\(path)@\(seconds)" : path
    }

    private static func cached(_ key: String, _ tier: Int) -> Still? { cache.object(forKey: "\(tier):\(key)" as NSString) }
    private static func store(_ image: CGImage, _ key: String, _ tier: Int) -> Still {
        let still = Still(image)
        cache.setObject(still, forKey: "\(tier):\(key)" as NSString, cost: image.bytesPerRow * image.height)
        return still
    }

    /// What can be shown at once, and whether it has all the detail asked for.
    static func ready(_ path: String, video: Bool, edge: Int, at seconds: Double = 0) -> (still: Still, sharp: Bool)? {
        let at = video ? seconds : 0
        let k = key(path, at: at)
        if let still = cached(k, edge) { return (still, true) }
        for tier in previewTiers where tier > edge { if let still = cached(k, tier) { return (still, true) } }
        for tier in previewTiers.reversed() where tier < edge { if let still = cached(k, tier) { return (still, false) } }
        // Until a trimmed video's own frame arrives, the start of the file stands in for it.
        if at > 0 { return ready(path, video: true, edge: edge, at: 0).map { ($0.still, false) } }
        if let still = cached(k, 0) ?? embedded(path, video: video) { return (still, false) }
        return nil
    }

    private static func embedded(_ path: String, video: Bool) -> Still? {
        if video || turn.withLock({ bare.contains(path) }) { return nil }
        // Without permission to create one, this only returns a preview that is already there, in
        // about a millisecond. Leaving out the size makes ImageIO decode the whole photo instead.
        let options = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary
        if let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
           let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pw = info[kCGImagePropertyPixelWidth] as? CGFloat, let ph = info[kCGImagePropertyPixelHeight] as? CGFloat,
           pw > 0, ph > 0 {
            let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            let size = turned ? CGSize(width: ph, height: pw) : CGSize(width: pw, height: ph)
            // Some cameras pad it to another shape with black bars.
            let shape = CGFloat(image.width) / CGFloat(image.height) / (size.width / size.height)
            if abs(shape - 1) < 0.03 { return store(image, path, 0) }
        }
        turn.withLock { _ = bare.insert(path) }
        return nil
    }

    /// Decodes a file at most `edge` pixels on its longest side. Blocks, so call it off the main
    /// thread. `keep` is false when the caller makes its own copy of a large one. `exact` is for
    /// exports, which must match the original app's decoder at every size.
    static func load(_ path: String, video: Bool, edge: Int, at seconds: Double = 0, keep: Bool = true, exact: Bool = false) -> Still? {
        let at = video ? seconds : 0
        if exact, edge <= 512 || video { return StudioRenderer.decode(path, video: video, edge: edge, at: at, exact: true).map(Still.init) }
        let k = key(path, at: at)
        if let still = cached(k, edge) { return still }
        // Sidebar tiles (<= 256 px) can use a good embedded preview directly instead of decoding 24 MP JPEGs.
        if !exact, !video, edge <= 256, let emb = cached(k, 0) ?? embedded(path, video: false),
           max(emb.cg.width, emb.cg.height) >= 160 {
            return emb
        }
        turn.lock()
        // Someone else is already reading enough of it.
        while loading[k]?.contains(where: { $0 >= edge }) == true { turn.wait() }
        if let still = cached(k, edge) { turn.unlock(); return still }
        if edge <= 512, let larger = previewTiers.lazy.filter({ $0 > edge }).compactMap({ cached(k, $0) }).first {
            turn.unlock()
            return shrink(larger.cg, to: edge).map { store($0, k, edge) }
        }
        loading[k, default: []].append(edge)
        turn.unlock()
        // ImageIO reads a large JPEG faster at 1024 than at smaller sizes.
        let image = StudioRenderer.decode(path, video: video, edge: video ? edge : max(edge, 1024), at: at, exact: exact)
        // Keep a small copy for filmstrip/sidebar only when no embedded preview already covers it.
        if let image, edge != 256, cached(k, 256) == nil, (at > 0 || cached(k, 0) == nil),
           let small = shrink(image, to: 256) { _ = store(small, k, 256) }
        let still = image.flatMap { image -> Still? in
            if edge <= 512 { return (video ? image : shrink(image, to: edge)).map { store($0, k, edge) } }
            return keep ? store(image, k, edge) : Still(image)
        }
        turn.withLock {
            if let i = loading[k]?.firstIndex(of: edge) { loading[k]?.remove(at: i) }
            if loading[k]?.isEmpty == true { loading[k] = nil }
            turn.broadcast()
        }
        return still
    }

    private static func shrink(_ image: CGImage, to edge: Int) -> CGImage? {
        let scale = min(1, CGFloat(edge) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded())), height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: HexColor.srgb,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.interpolationQuality = .high
        cg.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return cg.makeImage()
    }
}
