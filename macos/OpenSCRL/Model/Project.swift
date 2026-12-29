import Foundation
import CoreGraphics

// MARK: - Identifiers

enum UID {
    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    /// Ten-character lowercase identifiers, matching the web app's nanoid alphabet.
    static func make() -> String {
        String((0..<10).map { _ in alphabet.randomElement()! })
    }
}

// MARK: - Canvas format

struct CanvasFormat: Codable, Hashable, Identifiable, Sendable {
    var name: String
    var width: Double
    var height: Double

    var id: String { "\(name)-\(Int(width))x\(Int(height))" }
    var size: CGSize { CGSize(width: width, height: height) }
    var aspectRatio: Double { width / max(1, height) }
    var dimensions: String { "\(Int(width)) × \(Int(height))" }

    /// Instagram feed posts can be anything from 3:4 to 1.91:1, and a carousel uses one shape
    /// throughout. Projects save these names, so add sizes instead of renaming them. The web
    /// app lists the same ones in `src/lib/format.ts`.
    static let presets: [CanvasFormat] = [
        .init(name: "IG Portrait", width: 1080, height: 1350),
        .init(name: "IG Square", width: 1080, height: 1080),
        .init(name: "IG Portrait 3:4", width: 1080, height: 1440),
        .init(name: "IG Landscape 4:3", width: 1080, height: 810),
        .init(name: "IG Landscape 3:2", width: 1080, height: 720),
        .init(name: "IG Landscape 16:9", width: 1080, height: 608),
        .init(name: "IG Landscape", width: 1080, height: 566),
        .init(name: "IG Story / Reels", width: 1080, height: 1920),
        .init(name: "TikTok", width: 1080, height: 1920),
        .init(name: "Pinterest", width: 1000, height: 1500),
    ]

    static let `default` = presets[0]

    static func preset(named name: String) -> CanvasFormat? {
        presets.first { $0.name == name }
    }
}

// MARK: - Fills and effects

struct GradientStop: Hashable, Sendable {
    /// Position along the gradient, 0–1.
    var offset: Double
    var color: String
}

struct Gradient: Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case linear, radial }

    var type: Kind = .linear
    /// CSS `linear-gradient` semantics: 0° points up, 90° points right. Ignored for radial.
    var angle: Double = 135
    /// At least two stops, sorted by offset.
    var stops: [GradientStop]

    static func twoColor(_ from: String, _ to: String, angle: Double = 135, type: Kind = .linear) -> Gradient {
        Gradient(type: type, angle: angle, stops: [GradientStop(offset: 0, color: from), GradientStop(offset: 1, color: to)])
    }

    var sortedStops: [GradientStop] { stops.sorted { $0.offset < $1.offset } }
    var firstColor: String { sortedStops.first?.color ?? "#ffffff" }
    var lastColor: String { sortedStops.last?.color ?? "#000000" }
}

/// A drop shadow. Distances are in project pixels and don't rotate with the layer.
struct Shadow: Hashable, Sendable {
    var color: String = "#000000"
    /// 0–1, multiplied with the color's own alpha.
    var opacity: Double = 0.35
    var blur: Double = 24
    var offsetX: Double = 0
    var offsetY: Double = 12
}

/// A colored box behind text: one around the whole text, or one per line.
struct TextHighlight: Hashable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable { case box, lines }

    var style: Style = .lines
    var color: String = "#ffffff"
    var padding: Double = 16
    var radius: Double = 12
}

/// Shapes a photo can be clipped to. `rect` uses the layer's corner radius.
enum ImageMask: String, Codable, CaseIterable, Sendable {
    case rect, ellipse, arch, blob, hexagon, star, heart
}

// MARK: - Background

struct BackgroundImage: Hashable, Sendable {
    /// The photo, cover-fitted and centered on the slide. `nil` shows only `color`.
    var assetID: String?
    /// Gaussian blur radius in project pixels; 0 is a sharp photo.
    var blur: Double = 0
    /// 0–1 black overlay that keeps text legible on busy photos.
    var dim: Double = 0
    /// Drawn under the photo, and alone when the photo is missing.
    var color: String = "#111111"
}

enum Background: Hashable, Sendable {
    case solid(String)
    case gradient(Gradient)
    case image(BackgroundImage)
    case transparent

    static let white = Background.solid("#ffffff")

    /// A two-color linear gradient.
    static func gradient(from: String, to: String, angle: Double) -> Background {
        .gradient(.twoColor(from, to, angle: angle))
    }

    var imageAssetID: String? {
        if case .image(let image) = self { image.assetID } else { nil }
    }
}

// MARK: - Layers

enum TextAlignment: String, Codable, CaseIterable, Sendable {
    case left, center, right
}

enum ShapeKind: String, Codable, CaseIterable, Sendable {
    case rect, ellipse
}

/// The part of a layer's video that plays, in seconds of the original file.
struct VideoTrim: Codable, Hashable, Sendable {
    var start: Double
    var end: Double
}

/// A playable stretch of a video. Same rules as the web app's `core/document/trim.ts`.
struct ClipRange: Hashable, Sendable {
    /// Shortest clip the trimmer allows, in seconds.
    static let minimumLength = 0.1

    var start: Double
    var end: Double
    var length: Double { end - start }

    init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    /// A missing or unusable trim plays the whole file, and a trim that outruns the file is
    /// cut to fit.
    init(_ trim: VideoTrim?, duration: Double) {
        let full = duration.isFinite && duration > 0 ? duration : 0
        self.init(start: 0, end: full)
        guard let trim, trim.start.isFinite, trim.end.isFinite else { return }
        let start = max(0, trim.start), end = full > 0 ? min(full, trim.end) : trim.end
        // Allow for rounding in either the trim or the stored duration.
        guard end - start >= Self.minimumLength / 2 else { return }
        self.init(start: start, end: end)
    }

    /// What to store for this range: nothing when it covers the whole video.
    func trim(of duration: Double) -> VideoTrim? {
        if start < 0.001 && end > duration - 0.001 { return nil }
        return VideoTrim(start: (start * 1000).rounded() / 1000, end: (end * 1000).rounded() / 1000)
    }

    enum Edge: Hashable, Sendable { case start, end, both }

    /// Moves one end, or slides the whole range without changing its length.
    func moving(_ edge: Edge, to time: Double, duration: Double) -> ClipRange {
        let shortest = min(Self.minimumLength, duration)
        var moved = self
        switch edge {
        case .start: moved.start = max(0, min(end - shortest, time))
        case .end: moved.end = min(duration, max(start + shortest, time))
        case .both:
            moved.start = max(0, min(duration - length, time))
            moved.end = min(duration, moved.start + length)
        }
        return moved
    }

    /// Where a looping clip is in its file after playing for `elapsed` seconds.
    func sourceTime(at elapsed: Double) -> Double {
        guard length > 0 else { return start }
        let time = max(0, elapsed).truncatingRemainder(dividingBy: length)
        // Subtracting the ends can leave the length a hair long, which would show the out point.
        return length - time < 1e-6 ? start : start + time
    }

    /// `m:ss.s`, the precision the trimmer's arrow keys move by.
    static func format(_ seconds: Double) -> String {
        let tenths = max(0, Int((seconds * 10).rounded()))
        let rest = tenths % 600
        return "\(tenths / 600):\(rest < 100 ? "0" : "")\(rest / 10).\(rest % 10)"
    }

    /// Reads `75`, `1:15`, `1:15.5` or `0:01:15`; nil when it isn't a time.
    static func parse(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            guard part.contains(where: \.isNumber), part.allSatisfy({ ("0"..."9").contains($0) || (last && $0 == ".") }),
                  let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total
    }
}

struct ImageProperties: Hashable, Sendable {
    var assetID: String?
    var cornerRadius: Double = 0
    var cropOffsetX: Double = 0
    var cropOffsetY: Double = 0
    var cropScale: Double = 1
    var mask: ImageMask = .rect
    /// Border color, drawn inside the mask outline.
    var stroke: String = "#ffffff"
    /// Border width; 0 means no border.
    var strokeWidth: Double = 0
    var seamBlend: SeamBlend?
    /// Plays part of a video; nil plays all of it. Ignored for photos and GIFs.
    var trim: VideoTrim?
}

struct TextProperties: Hashable, Sendable {
    var text: String
    var fontFamily: String = FontCatalog.systemFamily
    var fontSize: Double = 96
    var fontWeight: Int = 700
    var italic: Bool = false
    var fill: String = "#111111"
    var align: TextAlignment = .center
    var letterSpacing: Double = 0
    var lineHeight: Double = 1.15
    /// Outline color.
    var stroke: String = "#000000"
    /// Outline width; 0 means no outline.
    var strokeWidth: Double = 0
    /// When set, replaces `fill`; spans the text box.
    var fillGradient: Gradient?
    var highlight: TextHighlight?
    /// Shrink the font size until the text fits the box; `fontSize` is then the largest size.
    var autoFit: Bool = false
}

struct ShapeProperties: Hashable, Sendable {
    var shape: ShapeKind
    var fill: String = "#7c5cff"
    var stroke: String = "transparent"
    var strokeWidth: Double = 0
    var cornerRadius: Double = 0
}

enum LayerGroupKind: String, Codable, Sendable { case blend }

struct Layer: Identifiable, Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case image(ImageProperties)
        case text(TextProperties)
        case shape(ShapeProperties)
    }

    enum Kind: String, Sendable { case image, text, shape }

    var id: String
    var name: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var rotation: Double = 0
    var opacity: Double = 1
    var visible: Bool = true
    var locked: Bool = false
    /// Layers on the same slide sharing a group ID are selected, moved and arranged together.
    var groupID: String?
    var groupKind: LayerGroupKind?
    var shadow: Shadow?
    var content: Content

    var kind: Kind {
        switch content {
        case .image: .image
        case .text: .text
        case .shape: .shape
        }
    }

    var frame: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set { x = newValue.minX; y = newValue.minY; width = newValue.width; height = newValue.height }
    }

    var image: ImageProperties? {
        get { if case .image(let p) = content { p } else { nil } }
        set { if let newValue, case .image = content { content = .image(newValue) } }
    }

    var text: TextProperties? {
        get { if case .text(let p) = content { p } else { nil } }
        set { if let newValue, case .text = content { content = .text(newValue) } }
    }

    var shape: ShapeProperties? {
        get { if case .shape(let p) = content { p } else { nil } }
        set { if let newValue, case .shape = content { content = .shape(newValue) } }
    }

    var isEmptyImageSlot: Bool {
        if case .image(let p) = content { return p.assetID == nil }
        return false
    }
}

// MARK: - Slides, media, project

/// Records which photo-grid template laid out a slide so gap and margin can be re-adjusted.
/// `slotIds[i]` is the layer for template cell `i`; entries for deleted slots stay in place.
struct SlideGrid: Codable, Hashable, Sendable {
    var templateId: String
    var gap: Double
    var margin: Double
    var slotIds: [String]
    /// Slots a relayout found off their computed cell; they stay free even if a later spacing lines up with them again.
    var detachedSlotIds: [String]? = nil
}

struct Slide: Identifiable, Hashable, Sendable {
    var id: String
    var background: Background
    var layers: [Layer]
    var grid: SlideGrid? = nil

    static func blank() -> Slide { Slide(id: UID.make(), background: .white, layers: []) }
}

enum MediaKind: String, Codable, Sendable {
    /// A still photo.
    case image
    /// An animated image (GIF, animated PNG or WebP). Named "gif" for web compatibility.
    case gif
    case video

    var isAnimated: Bool { self != .image }
}

struct MediaAsset: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    /// File name inside the project package's `Media` folder.
    var fileName: String
    var mime: String
    var contentType: String
    /// Pixel size after applying EXIF / track orientation.
    var width: Double
    var height: Double
    var size: Int
    var hash: String
    var mediaKind: MediaKind
    /// Seconds, for animated images and videos.
    var duration: Double
    /// Where the media came from. `nil` for media copied in by older versions, which stays
    /// stored in the project until the user removes unused copies.
    var origin: MediaOrigin? = nil
    /// The part of a video one layer plays, set by `placed(with:)`. Never saved: the same video
    /// can be trimmed differently on each layer.
    var clip: VideoTrim? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, fileName, mime, contentType, width, height, size, hash, mediaKind, duration, origin
    }

    /// The media as a layer with this trim shows it.
    func placed(with trim: VideoTrim?) -> MediaAsset {
        var placed = self
        placed.clip = mediaKind == .video ? trim : nil
        return placed
    }

    /// Identifies decoded frames. Differently trimmed copies of a video need their own.
    var renderKey: String { clip.map { "\(id)@\($0.start)-\($0.end)" } ?? id }

    /// What plays: the trimmed part of a video, or all of the media.
    var playRange: ClipRange { ClipRange(clip, duration: duration) }

    var pixelSize: CGSize { CGSize(width: width, height: height) }

    /// Media the project links to instead of keeping when it isn't on a slide.
    var isLinked: Bool { origin?.kind == .file || origin?.kind == .photos }
}

/// The original of a media item. Media used on a slide is saved in the project; other linked
/// media is saved only as this link, and pasted media without an original isn't saved.
struct MediaOrigin: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case file, photos, pasted
    }

    var kind: Kind
    /// A file bookmark, which follows the original when it's moved or renamed.
    var bookmark: Data?
    /// The original's last known location, for display and as a fallback.
    var path: String?
    /// The Photos library's local identifier, which belongs to this Mac's library.
    var photosID: String?

    static let pasted = MediaOrigin(kind: .pasted)

    static func file(_ url: URL) -> MediaOrigin {
        MediaOrigin(kind: .file, bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
                    path: url.path)
    }

    static func photos(_ identifier: String) -> MediaOrigin {
        MediaOrigin(kind: .photos, photosID: identifier)
    }
}

struct Project: Equatable, Sendable {
    var id: String
    var name: String
    var format: CanvasFormat
    var slides: [Slide]
    var assets: [MediaAsset]
    var createdAt: Date
    var updatedAt: Date

    init(format: CanvasFormat = .default, name: String = "Untitled") {
        let now = Date()
        id = UID.make()
        self.name = name
        self.format = format
        slides = [.blank()]
        assets = []
        createdAt = now
        updatedAt = now
    }

    /// Equality that ignores bookkeeping timestamps.
    func hasSameContent(as other: Project) -> Bool {
        format == other.format && slides == other.slides && assets == other.assets && name == other.name
    }
}

// MARK: - Lookup helpers

struct LayerLocation: Hashable {
    var slide: Int
    var index: Int
}

extension Project {
    var slideWidth: Double { format.width }
    var slideHeight: Double { format.height }
    var deckSize: CGSize { CGSize(width: format.width * Double(slides.count), height: format.height) }

    func slideIndex(of id: String?) -> Int? {
        guard let id else { return nil }
        return slides.firstIndex { $0.id == id }
    }

    func locate(layer id: String?) -> LayerLocation? {
        guard let id else { return nil }
        for (s, slide) in slides.enumerated() {
            if let i = slide.layers.firstIndex(where: { $0.id == id }) { return LayerLocation(slide: s, index: i) }
        }
        return nil
    }

    func layer(_ id: String?) -> Layer? {
        guard let loc = locate(layer: id) else { return nil }
        return slides[loc.slide].layers[loc.index]
    }

    mutating func updateLayer(_ id: String, _ body: (inout Layer) -> Void) {
        guard let loc = locate(layer: id) else { return }
        body(&slides[loc.slide].layers[loc.index])
    }

    func asset(_ id: String?) -> MediaAsset? {
        guard let id else { return nil }
        return assets.first { $0.id == id }
    }

    /// The media a photo layer shows, with the layer's trim.
    func placedAsset(_ image: ImageProperties?) -> MediaAsset? {
        asset(image?.assetID)?.placed(with: image?.trim)
    }

    var assetsByID: [String: MediaAsset] {
        Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The slide's rectangle in global deck coordinates.
    func viewport(ofSlide index: Int) -> CGRect {
        CGRect(x: Double(index) * format.width, y: 0, width: format.width, height: format.height)
    }

    /// Global (deck) frame of a layer, unrotated.
    func globalFrame(of layer: Layer, slide index: Int) -> CGRect {
        layer.frame.offsetBy(dx: Double(index) * format.width, dy: 0)
    }

    var usedAssetIDs: Set<String> {
        var ids = Set<String>()
        for slide in slides {
            if let id = slide.background.imageAssetID { ids.insert(id) }
            for layer in slide.layers { if let id = layer.image?.assetID { ids.insert(id) } }
        }
        return ids
    }

    /// Media shown by a layer or slide background, in library order.
    var usedAssets: [MediaAsset] {
        let used = usedAssetIDs
        return assets.filter { used.contains($0.id) }
    }

    /// `usedAssets` as they're placed: a video trimmed differently on two layers appears twice.
    var placedAssets: [MediaAsset] {
        let assets = assetsByID
        var seen = Set<String>()
        return (slides.compactMap { $0.background.imageAssetID.flatMap { assets[$0] } }
            + slides.flatMap(\.layers).compactMap { assets.placed($0.image) }).filter { seen.insert($0.renderKey).inserted }
    }

    func references(toAsset id: String) -> Int {
        slides.reduce(0) { n, slide in n + slide.layers.filter { $0.image?.assetID == id }.count + (slide.background.imageAssetID == id ? 1 : 0) }
    }
}

// MARK: - Scene compilation

/// A visible layer placed in global deck coordinates. Layers may extend past their own slide,
/// which is how seamless carousels span several slides.
struct SceneItem: Hashable {
    var layer: Layer
    var slideIndex: Int
    var origin: CGPoint

    var globalFrame: CGRect { CGRect(origin: origin, size: CGSize(width: layer.width, height: layer.height)) }
}

extension Project {
    /// Every visible layer, in paint order, whose rotated bounds intersect `rect` (or all, when nil).
    func scene(intersecting rect: CGRect? = nil, includeHidden: Bool = false) -> [SceneItem] {
        var items: [SceneItem] = []
        for (s, slide) in slides.enumerated() {
            let dx = Double(s) * format.width
            for layer in slide.layers where includeHidden || layer.visible {
                let origin = CGPoint(x: layer.x + dx, y: layer.y)
                items.append(SceneItem(layer: layer, slideIndex: s, origin: origin))
            }
        }
        guard let rect else { return items }
        let indices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.layer.id, $0.offset) })
        var included = Set(items.indices.filter { Geometry.rotatedBounds(of: items[$0].globalFrame, degrees: items[$0].layer.rotation).intersects(rect) })
        var pending = Array(included)
        while let index = pending.popLast() {
            guard let id = items[index].layer.image?.seamBlend?.targetLayerID,
                  let partner = indices[id], partner < index, items[partner].layer.image != nil else { continue }
            if included.insert(partner).inserted { pending.append(partner) }
        }
        return items.enumerated().compactMap { included.contains($0.offset) ? $0.element : nil }
    }

    /// Indices of slides whose content is affected by a layer at `frame` (global coords).
    func slidesTouched(byGlobalBounds bounds: CGRect) -> [Int] {
        guard format.width > 0 else { return [] }
        let first = max(0, Int(floor(bounds.minX / format.width)))
        let last = min(slides.count - 1, Int(floor((bounds.maxX - 0.0001) / format.width)))
        return first <= last ? Array(first...last) : []
    }
}

extension [String: MediaAsset] {
    /// The media a photo layer shows, with the layer's trim.
    func placed(_ image: ImageProperties?) -> MediaAsset? {
        guard let image, let id = image.assetID else { return nil }
        return self[id]?.placed(with: image.trim)
    }
}
