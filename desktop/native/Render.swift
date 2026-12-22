import AVFoundation
import AppKit
import CoreImage
import UniformTypeIdentifiers

/// One slide to draw, as Rust describes it. Layers name their saved original and carry only
/// what the user changed, so text, masks, effects and seam matches keep their exact values.
private struct SlideRequest: Decodable {
    struct Item: Decodable {
        enum Keys: String, CodingKey { case id, base, slide, geo, seam, path, video, layer }
        let id: String
        let base, path: String?
        let slide: Int
        /// The whole layer, when more than its geometry or blend changed.
        let layer: Layer?
        /// x and y on the owning slide, width, height, rotation, opacity, crop scale and offsets.
        let geo: [Double]?
        let video: Bool
        /// `nil` keeps the saved blend. An inner `nil` removes it.
        let seam: SeamBlend??

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            id = try c.decode(String.self, forKey: .id)
            base = try c.decodeIfPresent(String.self, forKey: .base)
            path = try c.decodeIfPresent(String.self, forKey: .path)
            slide = try c.decode(Int.self, forKey: .slide)
            layer = try c.decodeIfPresent(Layer.self, forKey: .layer)
            geo = try c.decodeIfPresent([Double].self, forKey: .geo)
            video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? false
            seam = c.contains(.seam) ? .some(try c.decodeIfPresent(SeamBlend.self, forKey: .seam)) : .none
        }
    }
    let project, background, color: String?
    let backgroundValue: Background?
    /// Where the background photo is, in case it was added since opening.
    let backgroundPath: String?
    let slide: Int
    let w, h: Double
    let layers: [Item]
}

/// Position-independent render request for one standalone static layer at `(0, 0)`.
private struct LayerRequest: Decodable {
    let project: String?
    let w, h: Double
    let item: SlideRequest.Item
}

/// A saved project's layers, backgrounds and media, read once when it opens.
private struct Session {
    var layers: [String: Layer] = [:]
    var backgrounds: [String: Background] = [:]
    var assets: [String: MediaAsset] = [:]
    var media = URL(fileURLWithPath: "/")
    /// Where media was before the project was saved somewhere else. What only undo needs is still there.
    var before: [URL] = []
    /// Slide 1 media to pre-decode in parallel with window creation.
    var firstSlide: [(path: String, video: Bool, edge: Int, trim: VideoTrim?)] = []

    /// Media on slides is usually inside the package, and otherwise linked to where it was.
    /// `found` is where the editor got it since opening, such as from Photos.
    func url(_ asset: MediaAsset, found: String? = nil) -> URL {
        let stored = media.appending(path: asset.fileName)
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        if exists(stored) { return stored }
        if let old = before.lazy.map({ $0.appending(path: asset.fileName) }).first(where: exists) { return old }
        return (found ?? asset.origin?.path).map { URL(fileURLWithPath: $0) } ?? stored
    }

    init() {}
    init(_ path: String) throws {
        let package = URL(fileURLWithPath: path)
        let project = try ProjectFile.decode(Data(contentsOf: package.appending(path: "project.json"))).makeProject()
        media = package.appending(path: "Media")
        assets = project.assetsByID
        for slide in project.slides {
            backgrounds[slide.id] = slide.background
            for layer in slide.layers { layers[layer.id] = layer }
        }
        if let first = project.slides.first {
            let viewport = project.viewport(ofSlide: 0)
            for item in project.scene(intersecting: viewport) {
                guard item.layer.visible, let props = item.layer.image, let id = props.assetID, let asset = assets[id] else { continue }
                let mediaRect = Geometry.mediaRect(mediaSize: asset.pixelSize, box: item.layer.frame.size, image: props)
                let isVideo = asset.mediaKind == .video
                let edge = isVideo
                    ? Images.videoTier(max(mediaRect.width, mediaRect.height))
                    : Images.tier(max(mediaRect.width, mediaRect.height), limit: 4096)
                firstSlide.append((url(asset).path, isVideo, edge, isVideo ? props.trim : nil))
            }
            if case .image(let bg) = first.background, let id = bg.assetID, let asset = assets[id] {
                let edge = Images.tier(max(viewport.width, viewport.height), limit: 4096)
                firstSlide.append((url(asset).path, false, edge, nil))
            }
        }
    }
}

/// Streams a movie forward for playback, seeking only when it wraps or comes back into view.
private final class Movie {
    private let asset: AVURLAsset
    private let track: AVAssetTrack?
    private let orientation: CGImagePropertyOrientation?
    private let range: CMTimeRange
    private let clip: ClipRange
    private let edge: Int
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var current: CMSampleBuffer?
    private var next: CMSampleBuffer?
    private var requested = -1.0

    init(_ url: URL, edge: Int, trim: VideoTrim? = nil) {
        asset = AVURLAsset(url: url)
        track = asset.tracks(withMediaType: .video).first
        // Sound can outlast the picture, so the picture's own length decides when to loop.
        range = track?.timeRange ?? .zero
        clip = ClipRange(trim, duration: range.duration.seconds)
        self.edge = edge
        let t = track?.preferredTransform ?? .identity
        orientation = switch (t.a.rounded(), t.b.rounded(), t.c.rounded(), t.d.rounded()) {
        case (1, 0, 0, 1): .up
        case (0, 1, -1, 0): .right
        case (-1, 0, 0, -1): .down
        case (0, -1, 1, 0): .left
        case (-1, 0, 0, 1): .upMirrored
        case (1, 0, 0, -1): .downMirrored
        case (0, 1, 1, 0): .leftMirrored
        case (0, -1, -1, 0): .rightMirrored
        default: nil
        }
    }
    deinit { reader?.cancelReading() }

    private func start(at seconds: Double) {
        reader?.cancelReading()
        (reader, output, current, next) = (nil, nil, nil, nil)
        guard let track, let reader = try? AVAssetReader(asset: asset) else { return }
        // Native NV12 uses 1.5 bytes/px (vs 4 for BGRA) and skips hardware YUV->BGRA conversion.
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        // Let the decoder shrink 4K footage to what the slide shows.
        let size = track.naturalSize, longest = max(size.width, size.height)
        if longest > CGFloat(edge) {
            settings[kCVPixelBufferWidthKey as String] = max(2, Int(size.width * CGFloat(edge) / longest / 2) * 2)
            settings[kCVPixelBufferHeightKey as String] = max(2, Int(size.height * CGFloat(edge) / longest / 2) * 2)
        }
        let stream = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        stream.alwaysCopiesSampleData = false
        guard reader.canAdd(stream) else { return }
        reader.add(stream)
        // Start slightly early when seeking into the middle so a trim between frames still finds
        // the frame already on screen at the in point.
        let readStart = seconds > range.start.seconds + 0.001 ? max(range.start.seconds, seconds - 1.0) : seconds
        reader.timeRange = CMTimeRange(start: CMTime(seconds: readStart, preferredTimescale: 600), end: range.end)
        guard reader.startReading() else { return }
        (self.reader, output) = (reader, stream)
        current = stream.copyNextSampleBuffer()
        next = stream.copyNextSampleBuffer()
    }

    /// The raw `CVPixelBuffer` and EXIF orientation at `seconds`, avoiding `CIImage` wrapping.
    func rawFrame(_ seconds: Double) -> (CVPixelBuffer, CGImagePropertyOrientation, Double)? {
        guard let orientation, clip.length > 0 else { return nil }
        let t = range.start.seconds + clip.sourceTime(at: seconds)
        if reader == nil || t < requested || t - requested > 0.5 { start(at: t) }
        requested = t
        while let sample = next, sample.presentationTimeStamp.seconds <= t + 0.0005 {
            current = sample
            next = output?.copyNextSampleBuffer()
        }
        guard let current, let buffer = current.imageBuffer else { return nil }
        return (buffer, orientation, current.presentationTimeStamp.seconds)
    }

    /// The raw `CVPixelBuffer` at `seconds` for upright tracks, avoiding `CIImage` wrapping.
    func pixelBuffer(_ seconds: Double) -> (CVPixelBuffer, Double)? {
        guard let (buffer, orientation, pts) = rawFrame(seconds), orientation == .up else { return nil }
        return (buffer, pts)
    }

    /// The frame showing at `seconds`, and its own timestamp.
    func frame(_ seconds: Double) -> (CIImage, Double)? {
        guard clip.length > 0 else { return nil }
        let t = range.start.seconds + clip.sourceTime(at: seconds)
        if let orientation {
            if reader == nil || t < requested || t - requested > 0.5 { start(at: t) }
            requested = t
            while let sample = next, sample.presentationTimeStamp.seconds <= t + 0.0005 {
                current = sample
                next = output?.copyNextSampleBuffer()
            }
            if let current, let buffer = current.imageBuffer {
                return (CIImage(cvPixelBuffer: buffer).oriented(orientation), current.presentationTimeStamp.seconds)
            }
        }
        return StudioRenderer.poster(asset, at: t, edge: edge).map { (CIImage(cgImage: $0), t) }
    }
}

private extension Hasher {
    static func of(_ path: String, _ trim: VideoTrim?, _ tier: Int, _ shown: Double) -> Int {
        var hasher = Hasher()
        hasher.combine(path); hasher.combine(trim); hasher.combine(tier); hasher.combine(shown)
        return hasher.finalize()
    }
}

/// Supplies media at the size the renderer asks for.
private final class Sources: GPUImageProviding {
    enum Use {
        /// Waits for every image at full detail. Movies show their first frame.
        case export, thumbnail
        /// Movies show the frame at this time.
        case preview(Double)
        /// Draws what is ready now and notes what isn't.
        case draft(Double)
    }
    struct Missing: Hashable { let path: String; let kind: MediaKind; let edge: Int; let trim: VideoTrim? }

    var urls: [String: URL] = [:]
    private var used: [String: (Int, CIImage)] = [:]
    /// Pre-stepped animated frames from `compose` keyed by `"\(asset.renderKey):\(edge)"`.
    var prefetched: [String: (CIImage, Double)] = [:]
    private(set) var missing: Set<Missing> = []
    let use: Use
    /// Identifies the movie frames used, to skip composites that would come out the same.
    var stamp = Hasher()
    init(_ use: Use) { self.use = use }

    var isExport: Bool { if case .export = use { true } else { false } }

    func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? { nil }
    func gpuImage(for asset: MediaAsset, pixelEdge: CGFloat) -> CIImage? {
        guard let path = urls[asset.id]?.path, pixelEdge.isFinite else { return nil }
        let video = asset.mediaKind == .video
        let key = asset.renderKey
        let start = video ? asset.playRange.start : 0
        let edge = (video && !isExport)
            ? Images.videoTier(pixelEdge)
            : Images.tier(pixelEdge, limit: isExport ? 16384 : 4096)
        switch use {
        case .preview(let time) where asset.mediaKind.isAnimated:
            return moving(asset, path, edge, time)
        case .draft(let time):
            if asset.mediaKind.isAnimated {
                if let cached = prefetched["\(key):\(edge)"] {
                    stamp.combine(key)
                    stamp.combine(cached.1)
                    return cached.0
                }
                if StudioRenderer.isOpen(path, asset.mediaKind, edge: edge, trim: asset.clip) { return moving(asset, path, edge, time) }
                missing.insert(Missing(path: path, kind: asset.mediaKind, edge: edge, trim: asset.clip))
                return Images.ready(path, video: video, edge: edge, at: start)?.still.image
            }
            let ready = Images.ready(path, video: false, edge: edge)
            if ready?.sharp != true { missing.insert(Missing(path: path, kind: .image, edge: edge, trim: nil)) }
            return ready?.still.image
        default: break
        }
        // A photo or identically trimmed video used twice on a slide shares its larger decode.
        if let (decoded, image) = used[key], decoded >= edge { return image }
        guard let image = Images.load(path, video: video, edge: edge, at: start, exact: isExport)?.image else { return nil }
        used[key] = (edge, image)
        return image
    }

    private func moving(_ asset: MediaAsset, _ path: String, _ edge: Int, _ time: Double) -> CIImage? {
        let key = asset.renderKey
        if let cached = prefetched["\(key):\(edge)"] {
            stamp.combine(key)
            stamp.combine(cached.1)
            return cached.0
        }
        stamp.combine(key)
        if asset.mediaKind == .video {
            guard let (image, shown) = StudioRenderer.frame(path, edge: edge, trim: asset.clip, at: time) else { return nil }
            stamp.combine(shown)
            return image
        }
        guard let frame = StudioRenderer.animation(path, edge: edge)?.frame(at: time) else { return nil }
        stamp.combine(ObjectIdentifier(frame))
        return CIImage(cgImage: frame)
    }
}

enum StudioRenderer {
    nonisolated(unsafe) private static let movies: NSCache<NSString, Movie> = {
        let cache = NSCache<NSString, Movie>(); cache.countLimit = 12; return cache
    }()
    nonisolated(unsafe) private static let animations: NSCache<NSString, AnimatedFrames> = {
        let cache = NSCache<NSString, AnimatedFrames>(); cache.totalCostLimit = 128 * 1024 * 1024; return cache
    }()
    nonisolated(unsafe) private static var sessions: [String: Session] = [:]
    nonisolated(unsafe) private static var sessionOrder: [String] = []
    nonisolated(unsafe) private static var imports: [String: MediaAsset] = [:]
    /// Whether each movie file has a picture to play, and not only sound.
    nonisolated(unsafe) private static var playable: [URL: Bool] = [:]
    /// The last few slide requests, so playback in each window skips repeated JSON parsing and Project building.
    nonisolated(unsafe) private static var recentRequests: [(json: Data, request: SlideRequest, project: Project, urls: [String: URL])] = []
    private static let state = NSLock()

    /// Non-caching half-float CIContext for one-shot static preview slides and sprites, so Core Image
    /// does not retain stale intermediate textures after GPUI already cached the final bitmap.
    private static let staticContext: CIContext? = GPUSceneRenderer.shared.map {
        CIContext(mtlCommandQueue: $0.canvasQueue, options: [
            .workingColorSpace: HexColor.srgb,
            .outputColorSpace: HexColor.srgb,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ])
    }

    static func open(_ path: String) -> Bool {
        do {
            let session = try Session(path)
            let preload = session.firstSlide
            // Other windows keep what they have loaded. This project's files may be different now.
            state.withLock {
                if sessions[path] == nil {
                    sessionOrder.append(path)
                    while sessionOrder.count > 512 {
                        sessions.removeValue(forKey: sessionOrder.removeFirst())
                    }
                }
                recentRequests = []
                imports = imports.filter { !$0.key.hasPrefix(path + "/") }
                playable = playable.filter { !$0.key.path.hasPrefix(path + "/") }
                sessions[path] = session
            }
            // Warm Metal/CI pipelines and Slide 1's media in parallel with window creation.
            DispatchQueue.global(qos: .userInitiated).async {
                _ = GPUSceneRenderer.shared
                _ = LiveMetal.shared
            }
            for item in preload {
                DispatchQueue.global(qos: .userInitiated).async {
                    autoreleasepool {
                        if item.video {
                            _ = frame(item.path, edge: item.edge, trim: item.trim, at: 0)
                        } else {
                            _ = Images.load(item.path, video: false, edge: item.edge)
                        }
                    }
                }
            }
            return true
        } catch {
            NSLog("Open-SCRL project: %@", String(describing: error))
            return false
        }
    }

    /// Frees what was loaded once no project is open.
    static func forget() {
        state.withLock {
            Images.clear()
            movies.removeAllObjects()
            animations.removeAllObjects()
            (recentRequests, imports, playable) = ([], [:], [:])
        }
        trimCaches()
    }

    /// Registers a newly saved project's session without clearing caches or replacing existing sessions.
    /// One that was open somewhere else keeps what it was opened with, which is what the editor's requests refer to.
    static func registerSession(_ path: String, from old: String) -> Bool {
        do {
            var session = try state.withLock { sessions[old] } ?? Session(path)
            let media = URL(fileURLWithPath: path).appending(path: "Media")
            if session.media != media { session.before.append(session.media) }
            session.media = media
            state.withLock {
                if sessions[path] == nil {
                    sessionOrder.append(path)
                    while sessionOrder.count > 512 {
                        sessions.removeValue(forKey: sessionOrder.removeFirst())
                    }
                }
                sessions[path] = session
            }
            return true
        } catch {
            NSLog("Open-SCRL session: %@", String(describing: error))
            return false
        }
    }

    /// Movies decode in order, so only one caller may step them at a time.
    private static let playback = NSLock()

    private static func movieKey(_ path: String, edge: Int, trim: VideoTrim?) -> NSString {
        if let trim { return "\(path)@\(trim.start)-\(trim.end):\(edge)" as NSString }
        return "\(path):\(edge)" as NSString
    }

    fileprivate static func frame(_ path: String, edge: Int, trim: VideoTrim? = nil, at time: Double) -> (CIImage, Double)? {
        playback.withLock { movie(path, edge: edge, trim: trim).frame(time) }
    }
    fileprivate static func rawFrame(_ path: String, edge: Int, trim: VideoTrim? = nil, at time: Double) -> (CVPixelBuffer, CGImagePropertyOrientation, Double)? {
        playback.withLock { movie(path, edge: edge, trim: trim).rawFrame(time) }
    }
    fileprivate static func pixelBuffer(_ path: String, edge: Int, trim: VideoTrim? = nil, at time: Double) -> (CVPixelBuffer, Double)? {
        playback.withLock { movie(path, edge: edge, trim: trim).pixelBuffer(time) }
    }
    private static func movie(_ path: String, edge: Int, trim: VideoTrim? = nil) -> Movie {
        let key = movieKey(path, edge: edge, trim: trim)
        if let movie = movies.object(forKey: key) { return movie }
        let movie = Movie(URL(fileURLWithPath: path), edge: edge, trim: trim)
        movies.setObject(movie, forKey: key)
        return movie
    }
    /// Whether a movie or animation is ready to give its frames at this size.
    fileprivate static func isOpen(_ path: String, _ kind: MediaKind, edge: Int, trim: VideoTrim? = nil) -> Bool {
        kind == .video ? movies.object(forKey: movieKey(path, edge: edge, trim: trim)) != nil
            : animations.object(forKey: "\(path):\(min(edge, 2048))" as NSString) != nil
    }

    fileprivate static func poster(_ asset: AVAsset, at seconds: Double, edge: Int, exact: Bool = false) -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if edge > 0 { generator.maximumSize = CGSize(width: edge, height: edge) }
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = exact ? CMTime(value: 1, timescale: 10) : .zero
        if let image = try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil) { return image }
        guard !exact else { return nil }
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        return try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil)
    }

    fileprivate static func animation(_ path: String, edge: Int) -> AnimatedFrames? {
        let edge = min(edge, 2048), key = "\(path):\(edge)" as NSString
        if let cached = animations.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let frames = AnimatedFrames(source: source, maxPixel: edge) else { return nil }
        animations.setObject(frames, forKey: key, cost: frames.frames.reduce(0) { $0 + $1.bytesPerRow * $1.height })
        return frames
    }

    /// Animated GIFs, PNGs and WebPs count as video in the editor, but decode as images.
    static func isImage(_ path: String) -> Bool {
        UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) ?? false
    }

    /// Reads a file now. `Images` decides when to.
    static func decode(_ path: String, video: Bool, edge: Int, at seconds: Double = 0, exact: Bool = false) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        if video, !isImage(path) { return poster(AVURLAsset(url: url), at: seconds, edge: exact ? 0 : edge, exact: exact) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return ImageDecoding.decode(source, maxPixel: edge)
    }

    private static func hasPicture(_ url: URL) -> Bool {
        if let known = state.withLock({ playable[url] }) { return known }
        let found = AVURLAsset(url: url).tracks(withMediaType: .video).first.map { $0.timeRange.duration.seconds > 0 } ?? false
        state.withLock { playable[url] = found }
        return found
    }

    /// The size a file shows at, read without decoding it.
    static func dimensions(_ path: String, video: Bool) -> CGSize? {
        let url = URL(fileURLWithPath: path)
        if video, !isImage(path) {
            guard let track = AVURLAsset(url: url).tracks(withMediaType: .video).first else { return nil }
            let size = track.naturalSize.applying(track.preferredTransform)
            return CGSize(width: abs(size.width), height: abs(size.height))
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? CGFloat, let height = info[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// How long a movie or animated image plays, in seconds. Zero for photos.
    static func duration(_ path: String, video: Bool) -> Double {
        let url = URL(fileURLWithPath: path)
        if video, !isImage(path) {
            let seconds = AVURLAsset(url: url).duration.seconds
            return seconds.isFinite ? seconds : 0
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        let frames = CGImageSourceGetCount(source)
        return frames > 1 ? (0..<frames).reduce(0) { $0 + AnimatedImage.frameDelay(source, index: $1) } : 0
    }

    private static func imported(_ path: String, video: Bool) -> MediaAsset? {
        if let asset = state.withLock({ imports[path] }) { return asset }
        guard let size = dimensions(path, video: video), size.width > 0, size.height > 0 else { return nil }
        let gif = video && isImage(path)
        let asset = MediaAsset(id: path, name: path, fileName: path, mime: gif ? "image/gif" : video ? "video/mp4" : "image/jpeg", contentType: "",
                               width: size.width, height: size.height, size: 0, hash: path, mediaKind: gif ? .gif : video ? .video : .image,
                               duration: video ? duration(path, video: video) : 0)
        state.withLock { imports[path] = asset }
        return asset
    }

    private static func buildLayer(_ item: SlideRequest.Item, session: Session, assets: inout [String: MediaAsset], found: inout [String: String]) -> Layer? {
        var layer: Layer
        if let edited = item.layer {
            layer = edited
            // Photos added since opening aren't among the saved media.
            if let path = item.path, !path.isEmpty, layer.image != nil, session.assets[layer.image?.assetID ?? ""] == nil {
                var asset = imported(path, video: item.video)
                // Its own ID, because a blend's match names the photos it was made for.
                if let id = layer.image?.assetID { asset?.id = id }
                if let asset { assets[asset.id] = asset }
                layer.image?.assetID = asset?.id
            }
        } else if let base = item.base {
            guard let saved = session.layers[base] else { return nil }
            layer = saved
        } else {
            // A file that can't be read leaves its placeholder, not an empty slide.
            let asset = item.path.flatMap { imported($0, video: item.video) }
            if let asset { assets[asset.id] = asset }
            layer = Layer(id: item.id, name: item.id, x: 0, y: 0, width: 1, height: 1, content: .image(ImageProperties(assetID: asset?.id)))
        }
        layer.id = item.id
        if let path = item.path, let id = layer.image?.assetID, session.assets[id] != nil { found[id] = path }
        if let geo = item.geo {
            guard geo.count == 9, geo.allSatisfy(\.isFinite), geo[2] > 0, geo[3] > 0 else { return nil }
            (layer.x, layer.y, layer.width, layer.height) = (geo[0], geo[1], geo[2], geo[3])
            (layer.rotation, layer.opacity) = (geo[4], geo[5])
            if var image = layer.image {
                (image.cropScale, image.cropOffsetX, image.cropOffsetY) = (geo[6], geo[7], geo[8])
                layer.image = image
            }
        }
        if let seam = item.seam { layer.image?.seamBlend = seam?.sanitized }
        // The app's exporter can't take a movie with only sound.
        if let id = layer.image?.assetID, let asset = assets[id], asset.mediaKind == .video {
            let file = session.assets[id] == nil ? URL(fileURLWithPath: asset.fileName) : session.url(asset, found: found[id])
            if !FileManager.default.fileExists(atPath: file.path) {
                // One that isn't here looks like a photo that isn't here, and not like an empty slot.
                assets[id]?.mediaKind = .image
            } else if !hasPicture(file) {
                layer.image?.assetID = nil
            }
        }
        return layer
    }

    /// Rebuilds the part of the project a request describes, and where its media is.
    private static func project(_ request: SlideRequest) -> (Project, [String: URL])? {
        guard request.slide >= 0 else { return nil }
        let session = request.project.flatMap { path in state.withLock { sessions[path] } } ?? Session()
        if request.project != nil, session.media.path == "/" { return nil }
        var project = Project(format: CanvasFormat(name: "Slide", width: request.w, height: request.h))
        let last = max(request.slide, request.layers.map(\.slide).max() ?? 0)
        guard last < 1000 else { return nil }
        project.slides = (0...last).map { Slide(id: "\($0)", background: .white, layers: []) }
        project.slides[request.slide].background = request.backgroundValue ?? request.background.flatMap { session.backgrounds[$0] } ?? .solid(request.color ?? "#ffffff")
        var assets = session.assets, found: [String: String] = [:]
        if let path = request.backgroundPath, case .image(let image) = project.slides[request.slide].background, let id = image.assetID {
            found[id] = path
        }
        if let path = request.backgroundPath, case .image(var image) = project.slides[request.slide].background,
           session.assets[image.assetID ?? ""] == nil {
            let asset = imported(path, video: false)
            if let asset { assets[asset.id] = asset }
            image.assetID = asset?.id
            project.slides[request.slide].background = .image(image)
        }
        for item in request.layers {
            guard let layer = buildLayer(item, session: session, assets: &assets, found: &found) else { return nil }
            project.slides[item.slide].layers.append(layer)
        }
        project.assets = project.usedAssetIDs.compactMap { assets[$0] }
        var urls: [String: URL] = [:]
        for asset in project.assets {
            urls[asset.id] = session.assets[asset.id] == nil ? URL(fileURLWithPath: asset.fileName) : session.url(asset, found: found[asset.id])
        }
        return (project, urls)
    }

    private static func decoded(_ json: Data) -> (SlideRequest, Project, [String: URL])? {
        if let cached = state.withLock({ recentRequests.first { $0.json == json } }) {
            return (cached.request, cached.project, cached.urls)
        }
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: json),
              let (project, urls) = project(request) else { return nil }
        state.withLock {
            recentRequests.insert((json, request, project, urls), at: 0)
            if recentRequests.count > 4 { recentRequests.removeLast() }
        }
        return (request, project, urls)
    }

    private static func graph(_ request: SlideRequest, project: Project, urls: [String: URL], sources: Sources, scale: Double) -> CIImage? {
        guard let renderer = GPUSceneRenderer.shared, SeamGPU.shared != nil else { return nil }
        sources.urls = urls
        return renderer.slide(project, index: request.slide, images: sources, options: RenderOptions(editor: !sources.isExport), scale: scale)
    }

    private static func graph(_ request: SlideRequest, sources: Sources, scale: Double) -> CIImage? {
        guard let (project, urls) = project(request) else { return nil }
        return graph(request, project: project, urls: urls, sources: sources, scale: scale)
    }

    static func thumbnail(_ request: String) -> CGImage? {
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: Data(request.utf8)),
              let renderer = GPUSceneRenderer.shared else { return nil }
        let scale = 132 / request.h
        guard let image = graph(request, sources: Sources(.thumbnail), scale: scale) else { return nil }
        return (staticContext ?? renderer.context).createCGImage(image, from: CGRect(x: 0, y: 0, width: floor(request.w * scale), height: 132),
                                                                 format: .RGBA8, colorSpace: HexColor.srgb)
    }

    /// Renders a slide for the Phone Preview window at up to `maxEdge` pixels, showing a
    /// checkerboard beneath transparent slide backgrounds like the original Mac app.
    static func preview(_ request: String, maxEdge: Double = 880) -> CGImage? {
        guard let req = try? JSONDecoder().decode(SlideRequest.self, from: Data(request.utf8)),
              let (project, urls) = project(req),
              let renderer = GPUSceneRenderer.shared,
              req.w > 0, req.h > 0 else { return nil }
        let scale = maxEdge / max(req.w, req.h)
        let w = max(1, Int((req.w * scale).rounded()))
        let h = max(1, Int((req.h * scale).rounded()))
        guard let image = graph(req, project: project, urls: urls, sources: Sources(.thumbnail), scale: scale),
              let cg = renderer.context.createCGImage(image, from: CGRect(x: 0, y: 0, width: w, height: h),
                                                      format: .RGBA8, colorSpace: HexColor.srgb) else { return nil }
        if case .transparent = project.slides[req.slide].background,
           let ctx = ImageDecoding.makeContext(width: w, height: h) {
            Renderer.drawCheckerboard(in: CGRect(x: 0, y: 0, width: w, height: h), cell: Double(w) / 24, cg: ctx)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage() ?? cg
        }
        return cg
    }

    /// Renders a slide thumbnail at up to 512px on the longest edge for `QuickLook/Thumbnail.png`.
    static func quickLookThumbnail(_ json: Data) -> Data? {
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: json),
              let renderer = GPUSceneRenderer.shared,
              request.w > 0, request.h > 0 else { return nil }
        let scale = 512.0 / max(request.w, request.h)
        let w = max(1, Int((request.w * scale).rounded()))
        let h = max(1, Int((request.h * scale).rounded()))
        guard let image = graph(request, sources: Sources(.thumbnail), scale: scale),
              let cg = renderer.context.createCGImage(image, from: CGRect(x: 0, y: 0, width: w, height: h),
                                                      format: .RGBA8, colorSpace: HexColor.srgb) else { return nil }
        return ImageDecoding.pngData(cg)
    }

    /// Encodes a moving slide with the app's own exporter. Blocks, so call it off the main thread.
    static func movie(_ json: Data, to url: URL) -> Bool {
        guard SeamGPU.shared != nil, let request = try? JSONDecoder().decode(SlideRequest.self, from: json),
              let (project, urls) = project(request) else { return false }
        let store = MediaStore()
        // The exporter only reads these, so it can use the originals without copying them.
        for (id, url) in urls { store.register(id, workingCopy: url) }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var succeeded = false
        Task.detached {
            do {
                try await VideoSlideRenderer.render(project: project, slide: request.slide, media: store, scale: 1, fps: 30, to: url) { _ in }
                succeeded = true
            } catch { NSLog("Open-SCRL export: %@", String(describing: error)) }
            done.signal()
        }
        done.wait()
        return succeeded
    }

    /// Saves a slide as a full-size PNG with the app's own exporter. Moving slides show their first frame.
    static func png(_ request: String, to url: URL) async throws {
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: Data(request.utf8)),
              let (project, urls) = project(request) else { throw ExportError.renderFailed }
        let store = MediaStore()
        for (id, url) in urls { store.register(id, workingCopy: url) }
        let options = ExportOptions(stillFormat: .png, jpegQuality: 1, scale: 1, frameRate: 30)
        _ = try await CarouselExporter.exportSlide(project, slide: request.slide, media: store, options: options,
                                                   to: url, allowVideo: false) { _ in }
    }

    /// Renders a slide's still first frame with the original Mac app's exporter, so checks can
    /// verify trimmed video first frames match pixel-for-pixel.
    static func originalStill(_ json: Data, width: Int, height: Int, output: UnsafeMutableRawPointer) -> Bool {
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: json),
              let (project, urls) = project(request) else { return false }
        let store = MediaStore()
        for (id, url) in urls { store.register(id, workingCopy: url) }
        let images = ExportImageSource(media: store)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await images.preparePosters(for: project.placedAssets)
            done.signal()
        }
        done.wait()
        guard let image = CarouselExporter.renderStill(project, slide: request.slide, images: images, scale: 1),
              image.width == width, image.height == height,
              let cg = CGContext(data: output, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                 space: HexColor.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return false }
        cg.setBlendMode(.copy)
        cg.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }

    /// Matches the photos of joins with the app's own analysis, by layer ID. Blocks, so call it
    /// off the main thread.
    static func match(_ json: Data, joins: [String]) -> [String: SeamAnalysis]? {
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: json),
              let (project, urls) = project(request) else { return nil }
        let store = MediaStore()
        for (id, url) in urls { store.register(id, workingCopy: url) }
        let source = ExportImageSource(media: store)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await source.preparePosters(for: project.placedAssets)
            done.signal()
        }
        done.wait()
        // Photos shared by two joins are searched for people and objects once.
        let subjects = SeamSubjects.Cache()
        var found: [String: SeamAnalysis] = [:]
        for id in joins {
            guard let layer = project.layer(id), let blend = layer.image?.seamBlend,
                  let target = project.layer(blend.targetLayerID) else { continue }
            func item(_ layer: Layer) -> SceneItem? {
                project.locate(layer: layer.id).map {
                    SceneItem(layer: layer, slideIndex: $0.slide, origin: project.globalFrame(of: layer, slide: $0.slide).origin)
                }
            }
            guard let photo = item(layer), let under = item(target) else { continue }
            found[id] = autoreleasepool {
                SeamRenderer.analyze(foreground: photo, target: under, edge: blend.edge, images: source,
                                     assets: project.assetsByID, subjects: subjects)
            }
        }
        return found
    }

    private enum Drawing {
        case failed, unchanged, ready(CIImage, CGRect, sharp: Bool)
        /// What Rust gets: failed, drawn, unchanged, or drawn with more detail still to come.
        var status: Int32 {
            switch self {
            case .failed: 0
            case .unchanged: 2
            case .ready(_, _, let sharp): sharp ? 1 : 3
            }
        }
    }

    /// Composes a slide for a target of `width` by `height` pixels. Movies have no new frame
    /// when nothing changed since `stamp`.
    private static func compose(_ json: Data, width: Int, height: Int, use: Sources.Use, stamp: UnsafeMutablePointer<Int>) -> Drawing {
        guard let (request, project, urls) = decoded(json) else { return .failed }
        let sources = Sources(use), preview = !sources.isExport
        let scale = Double(height) / request.h
        // During playback, step video frames and compare the stamp BEFORE constructing the Core Image graph.
        if preview, stamp.pointee != 0, case .draft(let time) = use {
            let viewport = project.viewport(ofSlide: request.slide)
            let assets = project.assetsByID
            var check = Hasher(), allVideosReady = true, anyVideo = false
            for item in project.scene(intersecting: viewport) {
                let layer = item.layer
                guard layer.visible, layer.width > 0, layer.height > 0,
                      let props = layer.image, let id = props.assetID, let asset = assets.placed(props),
                      asset.mediaKind.isAnimated, let path = urls[id]?.path else { continue }
                guard asset.mediaKind == .video else { allVideosReady = false; break }
                anyVideo = true
                let key = asset.renderKey
                let media = Geometry.mediaRect(mediaSize: asset.pixelSize, box: layer.frame.size, image: props)
                let edge = Images.videoTier(max(media.width, media.height) * scale)
                let cacheKey = "\(key):\(edge)"
                if sources.prefetched[cacheKey] == nil {
                    guard isOpen(path, .video, edge: edge, trim: asset.clip),
                          let stepped = frame(path, edge: edge, trim: asset.clip, at: time) else {
                        allVideosReady = false
                        break
                    }
                    sources.prefetched[cacheKey] = stepped
                }
                check.combine(key)
                check.combine(sources.prefetched[cacheKey]!.1)
            }
            if anyVideo, allVideosReady, check.finalize() == stamp.pointee { return .unchanged }
        }
        guard let image = graph(request, project: project, urls: urls, sources: sources, scale: scale) else { return .failed }
        let shown = sources.stamp.finalize()
        if preview, stamp.pointee == shown { return .unchanged }
        stamp.pointee = shown
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // Translucent slide backgrounds show white beneath them.
        let out = preview ? image.composited(over: CIImage(color: .white).cropped(to: bounds)) : image
        return .ready(out, bounds, sharp: sources.missing.isEmpty)
    }

    /// Reconstructs one standalone layer at `(0, 0)` with its tight padded viewport and media URLs.
    private static func layerScene(_ json: Data, scale: Double) -> (Layer, CGRect, Double, [String: MediaAsset], [String: URL])? {
        guard let request = try? JSONDecoder().decode(LayerRequest.self, from: json) else { return nil }
        let session = request.project.flatMap { path in state.withLock { sessions[path] } } ?? Session()
        if request.project != nil, session.media.path == "/" { return nil }
        var assets = session.assets, found: [String: String] = [:]
        guard var layer = buildLayer(request.item, session: session, assets: &assets, found: &found) else { return nil }
        (layer.x, layer.y) = (0, 0)
        layer.image?.seamBlend = nil
        let rad = Geometry.radians(layer.rotation)
        let s = abs(sin(rad)), c = abs(cos(rad))
        let bw = layer.width * c + layer.height * s, bh = layer.height * c + layer.width * s
        let bx = (layer.width - bw) / 2, by = (layer.height - bh) / 2
        var pad: Double = 2
        switch layer.content {
        case .shape(let p): pad = max(2, ceil(p.strokeWidth / 2) + 2)
        case .text(let p):
            let layout = TextLayout.make(p, width: layer.width, height: layer.height)
            var box = layout.glyphOutlines().boundingBoxOfPath.insetBy(dx: -p.strokeWidth - 1, dy: -p.strokeWidth - 1)
            if let highlight = p.highlight { box = box.union(layout.highlightPath(highlight).boundingBoxOfPath) }
            if !box.isNull {
                pad = max(2, ceil(max(0, -box.minX, -box.minY, box.maxX - layer.width, box.maxY - layer.height)) + 2)
            }
        case .image: break
        }
        var (padL, padR, padT, padB) = (pad, pad, pad, pad)
        if let sh = layer.shadow, sh.opacity > 0, !HexColor.isTransparent(sh.color) {
            let blurPad = ceil(sh.blur * 1.5) + 2
            padL += max(0, blurPad - sh.offsetX)
            padR += max(0, blurPad + sh.offsetX)
            padT += max(0, blurPad - sh.offsetY)
            padB += max(0, blurPad + sh.offsetY)
        }
        let vx = floor(bx - padL), vy = floor(by - padT)
        let vw = max(1, ceil(bw + padL + padR)), vh = max(1, ceil(bh + padT + padB))
        let renderScale = min(scale, 4096 / max(vw, vh))
        let pw = max(1, Int(ceil(vw * renderScale))), ph = max(1, Int(ceil(vh * renderScale)))
        let viewport = CGRect(x: vx, y: vy, width: Double(pw) / renderScale, height: Double(ph) / renderScale)
        var usedAssets: [String: MediaAsset] = [:], urls: [String: URL] = [:]
        if let id = layer.image?.assetID, let asset = assets[id] {
            usedAssets[id] = asset
            urls[id] = session.assets[id] == nil ? URL(fileURLWithPath: asset.fileName) : session.url(asset, found: found[id])
        }
        return (layer, viewport, renderScale, usedAssets, urls)
    }

    /// Renders one standalone static layer at `(0, 0)` into a tight premultiplied BGRA bitmap.
    /// Returns 1 if sharp, 3 if draft (needs `prepareLayer`), 0 on failure.
    static func layer(_ json: Data, scale: Double, target: UnsafeMutableRawPointer,
                      allocate: @convention(c) (UnsafeMutableRawPointer, Int, Int, Double, Double, Double, Double) -> UnsafeMutableRawPointer) -> Int32 {
        guard let renderer = GPUSceneRenderer.shared, SeamGPU.shared != nil,
              let (layer, viewport, renderScale, assets, urls) = layerScene(json, scale: scale) else { return 0 }
        let sources = Sources(.draft(0))
        sources.urls = urls
        let item = SceneItem(layer: layer, slideIndex: 0, origin: .zero)
        guard let image = renderer.scene([item], viewport: viewport, assets: assets, images: sources,
                                         options: RenderOptions(editor: true), scale: renderScale) else { return 0 }
        let pw = max(1, Int(round(viewport.width * renderScale)))
        let ph = max(1, Int(round(viewport.height * renderScale)))
        let output = allocate(target, pw, ph, viewport.minX, viewport.minY, viewport.width, viewport.height)
        let bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        (staticContext ?? renderer.canvasContext).render(image, toBitmap: output, rowBytes: pw * 4, bounds: bounds,
                                                         format: .BGRA8, colorSpace: HexColor.srgb)
        return sources.missing.isEmpty ? 1 : 3
    }

    static func prepareLayer(_ json: Data, scale: Double) {
        guard let renderer = GPUSceneRenderer.shared, SeamGPU.shared != nil,
              let (layer, viewport, renderScale, assets, urls) = layerScene(json, scale: scale) else { return }
        let sources = Sources(.draft(0))
        sources.urls = urls
        let item = SceneItem(layer: layer, slideIndex: 0, origin: .zero)
        _ = renderer.scene([item], viewport: viewport, assets: assets, images: sources,
                           options: RenderOptions(editor: true), scale: renderScale)
        for missing in sources.missing where missing.kind == .image {
            autoreleasepool { _ = Images.load(missing.path, video: false, edge: missing.edge) }
        }
    }

    /// Decodes what a draft of this slide would have to leave out or show in less detail.
    static func prepare(_ json: Data, width: Int, height: Int, time: Double) {
        guard let request = try? JSONDecoder().decode(SlideRequest.self, from: json) else { return }
        let sources = Sources(.draft(time))
        _ = graph(request, sources: sources, scale: Double(height) / request.h)
        let missing = Array(sources.missing)
        DispatchQueue.concurrentPerform(iterations: missing.count) { i in
            let item = missing[i]
            autoreleasepool {
                switch item.kind {
                case .image: _ = Images.load(item.path, video: false, edge: item.edge)
                case .video: _ = frame(item.path, edge: item.edge, trim: item.trim, at: time)
                case .gif: _ = animation(item.path, edge: item.edge)
                }
            }
        }
    }

    /// Returns `Drawing.status`. Leaves `output` alone unless it drew.
    fileprivate static func draw(_ json: Data, width: Int, height: Int, use: Sources.Use,
                     stamp: UnsafeMutablePointer<Int>, output: UnsafeMutableRawPointer) -> Int32 {
        guard let renderer = GPUSceneRenderer.shared else { return 0 }
        let drawing = compose(json, width: width, height: height, use: use, stamp: stamp)
        if case .ready(let image, let bounds, _) = drawing {
            let preview = if case .export = use { false } else { true }
            let ctx = preview ? (staticContext ?? renderer.canvasContext) : renderer.context
            ctx.render(image, toBitmap: output, rowBytes: width * 4, bounds: bounds,
                       format: preview ? .BGRA8 : .RGBA8, colorSpace: HexColor.srgb)
        }
        return drawing.status
    }

    /// Buffers GPUI can draw without copying. Rust draws one slide at a time, and the lock covers tests.
    private static let surfaces = NSLock()
    nonisolated(unsafe) private static var pool: (width: Int, height: Int, buffers: CVPixelBufferPool)?
    nonisolated(unsafe) private static var videoPools: [String: CVPixelBufferPool] = [:]

    private static func makePool(_ width: Int, _ height: Int) -> CVPixelBufferPool? {
        var made: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        return made
    }

    private static func checkout(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        // GPUI converts back with this matrix and leaves the values as sRGB.
        if let buffer {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        }
        return buffer
    }

    private static func buffer(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        if pool?.width != width || pool?.height != height {
            pool = makePool(width, height).map { (width, height, $0) }
        }
        guard let pool else { return nil }
        return checkout(pool.buffers)
    }

    private static func videoBuffer(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        let key = "\(width)x\(height)"
        if let existing = videoPools[key] { return checkout(existing) }
        if videoPools.count >= 6 { videoPools.removeAll() }
        guard let made = makePool(width, height) else { return nil }
        videoPools[key] = made
        return checkout(made)
    }

    /// Decodes one standalone video frame into a GPUI-ready full-range BT.601 NV12 surface,
    /// bypassing the scene compositor. Returns 1 if drawn, 2 if unchanged, 3 if no video track, 0 on error.
    static func videoFrame(_ path: String, edge: Int, time: Double, trim: VideoTrim?, stamp: UnsafeMutablePointer<Int>,
                           output: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
        let url = URL(fileURLWithPath: path)
        guard hasPicture(url) else { return 3 }
        let tier = Images.videoTier(CGFloat(edge))
        guard let (src, orientation, pts) = rawFrame(path, edge: tier, trim: trim, at: time) else {
            // Turned at an odd angle, or unreadable part way. A still picture stands in for it.
            guard let (image, shown) = frame(path, edge: tier, trim: trim, at: time) else { return 0 }
            return place(image, Hasher.of(path, trim, tier, shown), stamp, output)
        }
        let shown = Hasher.of(path, trim, tier, pts)
        if stamp.pointee == shown { return 2 }
        let srcW = CVPixelBufferGetWidth(src), srcH = CVPixelBufferGetHeight(src)
        let turned = orientation.rawValue >= 5
        let dstW = max(2, ((turned ? srcH : srcW) / 2) * 2)
        let dstH = max(2, ((turned ? srcW : srcH) / 2) * 2)
        guard let live = LiveMetal.shared,
              let dst = surfaces.withLock({ videoBuffer(dstW, dstH) }),
              live.convertVideo(src, orientation: orientation, output: dst) else {
            return place(CIImage(cvPixelBuffer: src).oriented(orientation), shown, stamp, output)
        }
        stamp.pointee = shown
        output.pointee = Unmanaged.passRetained(dst).toOpaque()
        return 1
    }

    /// A movie frame drawn by Core Image, for HDR and others `LiveMetal` leaves out.
    private static func place(_ image: CIImage, _ shown: Int, _ stamp: UnsafeMutablePointer<Int>,
                              _ output: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
        if stamp.pointee == shown { return 2 }
        let width = max(2, Int(image.extent.width / 2) * 2), height = max(2, Int(image.extent.height / 2) * 2)
        guard let renderer = GPUSceneRenderer.shared, let buffer = surfaces.withLock({ videoBuffer(width, height) }) else { return 0 }
        guard fill(buffer, image, CGRect(origin: image.extent.origin, size: CGSize(width: width, height: height)), renderer) else { return 0 }
        stamp.pointee = shown
        output.pointee = Unmanaged.passRetained(buffer).toOpaque()
        return 1
    }

    private static func fill(_ buffer: CVPixelBuffer, _ image: CIImage, _ bounds: CGRect, _ renderer: GPUSceneRenderer) -> Bool {
        let target = CIRenderDestination(pixelBuffer: buffer)
        target.isFlipped = true
        target.colorSpace = HexColor.srgb
        target.alphaMode = .none
        guard let task = try? renderer.canvasContext.startTask(toRender: image, from: bounds, to: target, at: .zero) else { return false }
        return (try? task.waitUntilCompleted()) != nil
    }

    /// Fast direct-Metal path for `surface`: renders plain opaque photo/video layers and refined
    /// seam blends straight into GPUI's NV12 buffer without Core Image graph compilation.
    /// Returns `nil` when the slide requires the Core Image fallback.
    private static func liveSurface(_ json: Data, width: Int, height: Int, time: Double,
                                    stamp: UnsafeMutablePointer<Int>,
                                    output: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32? {
        guard let live = LiveMetal.shared,
              let (request, project, urls) = decoded(json),
              LiveMetal.canRender(project, slideIndex: request.slide) else { return nil }
        let viewport = project.viewport(ofSlide: request.slide)
        let scale = Double(height) / request.h
        let assets = project.assetsByID
        var inputs: [String: LiveMetal.MediaInput] = [:]
        var hasher = Hasher()
        var sharp = true
        for item in project.scene(intersecting: viewport) {
            let layer = item.layer
            guard layer.visible, layer.width > 0, layer.height > 0,
                  let props = layer.image, let id = props.assetID,
                  let asset = assets.placed(props), let path = urls[id]?.path else { continue }
            let key = asset.renderKey
            let media = Geometry.mediaRect(mediaSize: asset.pixelSize, box: layer.frame.size, image: props)
            let edge = asset.mediaKind == .video
                ? Images.videoTier(max(media.width, media.height) * scale)
                : Images.tier(max(media.width, media.height) * scale, limit: 4096)
            if asset.mediaKind == .video {
                if isOpen(path, .video, edge: edge, trim: asset.clip) {
                    guard let (buf, shown) = pixelBuffer(path, edge: edge, trim: asset.clip, at: time) else { return nil }
                    hasher.combine(key)
                    hasher.combine(shown)
                    inputs[key] = .video(buf)
                } else {
                    sharp = false
                    guard let ready = Images.ready(path, video: true, edge: edge, at: asset.playRange.start) else { return nil }
                    inputs[key] = .photo(ready.still.cg)
                }
            } else {
                guard let ready = Images.ready(path, video: false, edge: edge) else { return nil }
                if !ready.sharp { sharp = false }
                inputs[key] = .photo(ready.still.cg)
            }
        }
        let shown = hasher.finalize()
        if stamp.pointee == shown { return 2 }
        guard let buffer = surfaces.withLock({ buffer(width, height) }) else { return 0 }
        guard live.render(project, slideIndex: request.slide, width: width, height: height,
                          inputs: inputs, output: buffer) else { return nil }
        stamp.pointee = shown
        output.pointee = Unmanaged.passRetained(buffer).toOpaque()
        return sharp ? 1 : 3
    }

    /// Draws a moving slide into a buffer that stays on the GPU. Color detail is halved, as in
    /// the movies themselves, so still slides use `draw`.
    static func surface(_ json: Data, width: Int, height: Int, time: Double, stamp: UnsafeMutablePointer<Int>,
                        output: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
        if let status = liveSurface(json, width: width, height: height, time: time, stamp: stamp, output: output) {
            return status
        }
        guard let renderer = GPUSceneRenderer.shared else { return 0 }
        let drawing = compose(json, width: width, height: height, use: .draft(time), stamp: stamp)
        if case .ready(let image, let bounds, _) = drawing {
            guard let buffer = surfaces.withLock({ buffer(width, height) }), fill(buffer, image, bounds, renderer) else { return 0 }
            output.pointee = Unmanaged.passRetained(buffer).toOpaque()
        }
        return drawing.status
    }

    /// Reclaims stale Core Image intermediate textures and idle pixel buffers off the main thread.
    static func trimCaches() {
        DispatchQueue.global(qos: .utility).async {
            GPUSceneRenderer.shared?.canvasContext.clearCaches()
            LiveMetal.shared?.clearCaches()
            surfaces.withLock {
                if let pool {
                    CVPixelBufferPoolFlush(pool.buffers, .excessBuffers)
                }
                for pool in videoPools.values {
                    CVPixelBufferPoolFlush(pool, .excessBuffers)
                }
            }
        }
    }
}

@_cdecl("studio_trim_cache")
public func studioTrimCache() { StudioRenderer.trimCaches() }

@_cdecl("studio_open")
public func studioOpen(_ path: UnsafePointer<CChar>) -> Bool { StudioRenderer.open(String(cString: path)) }

@_cdecl("studio_register_session")
public func studioRegisterSession(_ path: UnsafePointer<CChar>, _ from: UnsafePointer<CChar>) -> Bool {
    StudioRenderer.registerSession(String(cString: path), from: String(cString: from))
}

@_cdecl("studio_write_thumbnail")
public func studioWriteThumbnail(_ json: UnsafePointer<UInt8>, _ length: Int, _ path: UnsafePointer<CChar>) -> Bool {
    autoreleasepool {
        guard let png = StudioRenderer.quickLookThumbnail(Data(bytes: json, count: length)) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: String(cString: path)), options: .atomic)) != nil
    }
}

/// Draws one slide into `output`, which Rust owns and sizes to `width * height * 4` bytes. `use`
/// is 0 for an export, 1 for a preview in full detail, and 2 for a draft from what is ready.
@_cdecl("studio_frame")
public func studioFrame(_ json: UnsafePointer<UInt8>, _ length: Int, _ width: Int, _ height: Int, _ time: Double, _ use: Int32,
                        _ stamp: UnsafeMutablePointer<Int>, _ output: UnsafeMutableRawPointer) -> Int32 {
    autoreleasepool {
        StudioRenderer.draw(Data(bytes: json, count: length), width: width, height: height,
                            use: use == 0 ? .export : use == 1 ? .preview(time) : .draft(time), stamp: stamp, output: output)
    }
}

/// Decodes what a draft of the slide lacks, so the next one is in full detail. Blocks.
@_cdecl("studio_prepare")
public func studioPrepare(_ json: UnsafePointer<UInt8>, _ length: Int, _ width: Int, _ height: Int, _ time: Double) {
    autoreleasepool { StudioRenderer.prepare(Data(bytes: json, count: length), width: width, height: height, time: time) }
}

/// Reads a photo ahead of time only if it has no embedded preview ready.
@_cdecl("studio_warm")
public func studioWarm(_ path: UnsafePointer<CChar>, _ video: Bool) {
    autoreleasepool {
        let path = String(cString: path)
        if !video, Images.ready(path, video: false, edge: 256) != nil { return }
        _ = Images.load(path, video: video, edge: 512)
    }
}

/// Saves a slide with movies or GIFs as an MP4.
@_cdecl("studio_movie")
public func studioMovie(_ json: UnsafePointer<UInt8>, _ length: Int, _ path: UnsafePointer<CChar>) -> Bool {
    StudioRenderer.movie(Data(bytes: json, count: length), to: URL(fileURLWithPath: String(cString: path)))
}

@_cdecl("studio_original_still")
public func studioOriginalStill(_ json: UnsafePointer<UInt8>, _ length: Int, _ width: Int, _ height: Int, _ output: UnsafeMutableRawPointer) -> Bool {
    autoreleasepool {
        StudioRenderer.originalStill(Data(bytes: json, count: length), width: width, height: height, output: output)
    }
}

/// Passes the matches of the joins in `ids`, a JSON list of layers on a slide, to `receive` as JSON.
@_cdecl("studio_match_seams")
public func studioMatchSeams(_ json: UnsafePointer<UInt8>, _ length: Int, _ ids: UnsafePointer<UInt8>, _ idsLength: Int,
                             _ target: UnsafeMutableRawPointer,
                             _ receive: @convention(c) (UnsafeMutableRawPointer, UnsafePointer<UInt8>, Int) -> Void) -> Bool {
    autoreleasepool {
        guard let joins = try? JSONDecoder().decode([String].self, from: Data(bytes: ids, count: idsLength)),
              let found = StudioRenderer.match(Data(bytes: json, count: length), joins: joins),
              let data = try? JSONEncoder().encode(found) else { return false }
        data.withUnsafeBytes { receive(target, $0.baseAddress!.assumingMemoryBound(to: UInt8.self), $0.count) }
        return true
    }
}

/// Like `studio_frame` for a draft, but gives Rust a retained `CVPixelBuffer`.
@_cdecl("studio_surface")
public func studioSurface(_ json: UnsafePointer<UInt8>, _ length: Int, _ width: Int, _ height: Int, _ time: Double,
                          _ stamp: UnsafeMutablePointer<Int>, _ output: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
    autoreleasepool {
        StudioRenderer.surface(Data(bytes: json, count: length), width: width, height: height, time: time, stamp: stamp, output: output)
    }
}

/// Decodes one standalone movie frame into a GPUI-ready `CVPixelBuffer`, without the scene compositor.
@_cdecl("studio_video_frame")
public func studioVideoFrame(_ path: UnsafePointer<CChar>, _ edge: Int, _ time: Double,
                             _ trimStart: Double, _ trimEnd: Double,
                             _ stamp: UnsafeMutablePointer<Int>, _ output: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
    autoreleasepool {
        let trim = trimStart.isFinite && trimEnd.isFinite && trimStart >= 0 && trimEnd > trimStart
            ? VideoTrim(start: trimStart, end: trimEnd) : nil
        return StudioRenderer.videoFrame(String(cString: path), edge: edge, time: time, trim: trim, stamp: stamp, output: output)
    }
}

/// Decodes a photo to premultiplied sRGB BGRA, at most `edge` pixels on its longest side, or with
/// an `edge` of 0 takes whatever is ready, if anything is. Calls
/// `allocate` with `target`, the size it needs and whether the photo is opaque, then fills what
/// that returns.
@_cdecl("studio_still")
public func studioStill(_ path: UnsafePointer<CChar>, _ edge: Int, _ target: UnsafeMutableRawPointer,
                        _ allocate: @convention(c) (UnsafeMutableRawPointer, Int, Int, Bool) -> UnsafeMutableRawPointer) -> Bool {
    autoreleasepool {
        let path = String(cString: path)
        let video = ["mp4", "mov", "m4v", "webm"].contains((path as NSString).pathExtension.lowercased())
        let still = edge == 0 ? Images.ready(path, video: video, edge: 512)?.still : Images.load(path, video: video, edge: edge, keep: false)
        guard let image = still?.cg else { return false }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let output = allocate(target, image.width, image.height, opaque)
        guard let cg = CGContext(data: output, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                 space: HexColor.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return false }
        cg.setBlendMode(.copy)
        cg.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
}

/// Renders one standalone static layer at `(0, 0)` into a tight premultiplied BGRA bitmap.
@_cdecl("studio_layer")
public func studioLayer(_ json: UnsafePointer<UInt8>, _ length: Int, _ scale: Double, _ target: UnsafeMutableRawPointer,
                        _ allocate: @convention(c) (UnsafeMutableRawPointer, Int, Int, Double, Double, Double, Double) -> UnsafeMutableRawPointer) -> Int32 {
    autoreleasepool {
        StudioRenderer.layer(Data(bytes: json, count: length), scale: scale, target: target, allocate: allocate)
    }
}

/// Decodes what a standalone layer's draft lacked.
@_cdecl("studio_prepare_layer")
public func studioPrepareLayer(_ json: UnsafePointer<UInt8>, _ length: Int, _ scale: Double) {
    autoreleasepool { StudioRenderer.prepareLayer(Data(bytes: json, count: length), scale: scale) }
}

/// The size a photo or video shows at, and how many seconds it plays for.
@_cdecl("studio_size")
public func studioSize(_ path: UnsafePointer<CChar>, _ video: Bool, _ size: UnsafeMutablePointer<Double>) -> Bool {
    guard let found = StudioRenderer.dimensions(String(cString: path), video: video), found.width > 0, found.height > 0 else { return false }
    (size[0], size[1], size[2]) = (found.width, found.height, StudioRenderer.duration(String(cString: path), video: video))
    return true
}
