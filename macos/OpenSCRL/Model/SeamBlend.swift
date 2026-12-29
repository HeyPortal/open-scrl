import Foundation
import CoreGraphics

enum SeamEdge: String, Codable, CaseIterable, Sendable {
    case left, right, top, bottom
    var title: String { rawValue.capitalized }
    var isHorizontal: Bool { self == .left || self == .right }
    var isReversed: Bool { self == .right || self == .bottom }
}

/// How the two photos meet. Automatic follows the match: shared detail stitches seamlessly,
/// different scenes blend softly. A double exposure has no seam: both photos show through each
/// other wherever they overlap.
enum SeamStyle: String, Codable, CaseIterable, Sendable {
    case automatic, seamless, soft, doubleExposure
    /// The styles that join photos along a seam.
    static let seams: [SeamStyle] = [.automatic, .seamless, .soft]
    var title: String { self == .doubleExposure ? "Double Exposure" : rawValue.capitalized }
}

/// How a double exposure mixes its photos. The raw values are saved in projects.
enum ExposureMode: String, Codable, CaseIterable, Sendable {
    case film, screen, lighten, multiply, overlay
    var title: String { rawValue.capitalized }
    var systemImage: String {
        switch self {
        case .film: "film"
        case .screen: "sun.max"
        case .lighten: "circle.lefthalf.striped.horizontal"
        case .multiply: "square.stack.3d.down.right"
        case .overlay: "circle.righthalf.filled"
        }
    }
    /// The number the shaders know it by.
    var index: Double { Double(Self.allCases.firstIndex(of: self)!) }
}

/// Where the upper photo of a double exposure shows: everywhere, or only inside or outside the
/// people and objects found in the photo beneath.
enum ExposureArea: String, Codable, CaseIterable, Sendable {
    case everywhere, subject, background
    var title: String { rawValue.capitalized }
}

/// The look of the transition itself. Organic drifts like mist, Brush streaks across the
/// seam like dry bristles, Grain dissolves the photos into each other in fine specks, and Leak
/// lets warm light in along the seam.
enum SeamEdgeStyle: String, Codable, CaseIterable, Sendable {
    case clean, organic, brush, grain, glow, leak
    var title: String { self == .leak ? "Light Leak" : rawValue.capitalized }
    /// Styles that draw a texture, so roughness, size and variation apply.
    var isTextured: Bool { self != .clean && self != .glow }
}

/// One-click seam shapes. Each sets tilt, curve, wave and taper together.
enum SeamShapePreset: String, CaseIterable, Identifiable, Sendable {
    case straight, diagonal, arc, wave, sweep
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var systemImage: String {
        switch self {
        case .straight: "rectangle.split.2x1"
        case .diagonal: "line.diagonal"
        case .arc: "circle.lefthalf.filled"
        case .wave: "water.waves"
        case .sweep: "wind"
        }
    }

    /// Mirrors a shape: the tilt, bow and taper reverse.
    static func flip(_ blend: inout SeamBlend) {
        blend.tilt = -blend.tilt; blend.curve = -blend.curve; blend.taper = -blend.taper
    }

    func apply(to blend: inout SeamBlend) {
        switch self {
        case .straight: blend.tilt = 0; blend.curve = 0; blend.wave = 0; blend.taper = 0
        case .diagonal: blend.tilt = 0.8; blend.curve = 0; blend.wave = 0; blend.taper = 0
        case .arc: blend.tilt = 0; blend.curve = 0.6; blend.wave = 0; blend.taper = 0
        case .wave: blend.tilt = 0; blend.curve = 0; blend.wave = 0.7; blend.waveCount = 2; blend.taper = 0
        case .sweep: blend.tilt = 0.45; blend.curve = 0.45; blend.wave = 0.12; blend.waveCount = 1.5; blend.taper = 0.5
        }
    }

    func matches(_ blend: SeamBlend) -> Bool {
        var copy = blend
        apply(to: &copy)
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        return close(copy.tilt, blend.tilt) && close(copy.curve, blend.curve) && close(copy.wave, blend.wave)
            && close(copy.taper, blend.taper) && (blend.wave == 0 || close(copy.waveCount, blend.waveCount))
    }
}

/// How far the seamless color match extends into the foreground photo.
enum SeamColorReach: String, Codable, CaseIterable, Sendable {
    case nearSeam, wholePhoto
    var title: String { self == .nearSeam ? "Near Seam" : "Whole Photo" }
}

/// A spatial transition to another layer, kept separate from the original media and crop.
struct SeamBlend: Hashable, Sendable {
    /// Version 1 is the original feathered look and version 2 the refined renderer. Version 3
    /// redraws the Brush and Glow edges. Saved blends keep the look of their version until
    /// they are edited; new blends use the current one.
    static let refinedVersion = 2
    static let currentVersion = 3

    var targetLayerID: String
    var edge: SeamEdge = .left
    var width: Double = 80
    var position: Double = 0.5
    var colorMatch: Double = 1
    var alignment: Double = 1
    var offsetX: Double = 0
    var offsetY: Double = 0
    var followsDetail: Bool = true
    var analysis: SeamAnalysis?
    var style: SeamStyle = .automatic
    var edgeStyle: SeamEdgeStyle = .clean
    var colorReach: SeamColorReach = .nearSeam
    var version: Int = SeamBlend.currentVersion
    /// How far the seam leans, as a fraction of the overlap: 1 runs corner to corner.
    /// Measuring against the overlap keeps every tilt clean however narrow the overlap is.
    var tilt: Double = 0
    /// Bow at the middle of the seam, as a fraction of the overlap. Positive bulges the
    /// foreground into its partner; negative bows the other way.
    var curve: Double = 0
    /// Wave amplitude, as a fraction of the overlap.
    var wave: Double = 0
    /// Number of waves along the seam.
    var waveCount: Double = 2
    /// The transition widens toward the end of the seam and narrows toward its start, by the
    /// same factor; negative reverses it.
    var taper: Double = 0
    /// Edge texture strength and size, and which variation of the pattern is drawn.
    var roughness: Double = 1
    var textureScale: Double = 1
    var seed: Double = 0
    /// Positive lets the darker photo win near the seam, so silhouettes stand in front of
    /// the other photo's sky. Negative lets the lighter photo win.
    var luminosity: Double = 0
    /// Keeps people and objects found by Update Match whole, in whichever photo they belong to.
    /// New blends turn this on; it is off for saved blends so they keep their look.
    var protectSubjects: Bool = false
    /// Widens the transition through calm areas, like sky and water, and tightens it through
    /// detail. New blends turn this on; it is off for saved blends.
    var adaptiveWidth: Bool = false
    /// How far a soft blend brings the foreground's light and color to its partner's at the
    /// seam. Seamless blends use `colorMatch`. Zero for saved blends, so they keep their look.
    var toneMatch: Double = 0
    /// How a double exposure mixes its photos.
    var exposureMode: ExposureMode = .film
    /// Which photo is stronger: 0 shows only the partner, 1 only the foreground.
    var exposureMix: Double = 0.5
    /// Deepens the partner's shadows and lifts its light areas, so the foreground gathers
    /// inside dark shapes.
    var exposureContrast: Double = 0
    /// How much of the foreground's own color is kept: 0 is black and white.
    var exposureColor: Double = 1
    /// Fades the foreground toward the edges of the overlap.
    var exposureFade: Double = 0
    var exposureArea: ExposureArea = .everywhere

    var isExposure: Bool { style == .doubleExposure }
    /// How strongly the foreground shows when other artwork sits between the photos, so their
    /// pixels can't be mixed.
    var exposureStandIn: Double { clamp(exposureMix, 0, 1) }

    var isRefined: Bool { version >= Self.refinedVersion }

    /// Automatic uses the most recent match, even when later geometry changes made its
    /// pixel data stale, so moving a photo doesn't flip the look until it is matched again.
    var resolvedStyle: SeamStyle {
        guard style == .automatic else { return style }
        return analysis.map { $0.sameScene ?? $0.alignmentFound } == true ? .seamless : .soft
    }

    var sanitized: SeamBlend {
        var result = self
        func finite(_ value: Double, _ fallback: Double) -> Double { value.isFinite ? value : fallback }
        result.width = clamp(finite(width, 80), 1, 4096)
        result.position = clamp(finite(position, 0.5), 0, 1)
        result.colorMatch = clamp(finite(colorMatch, 1), 0, 1)
        result.alignment = clamp(finite(alignment, 1), 0, 1)
        result.offsetX = clamp(finite(offsetX, 0), -1024, 1024)
        result.offsetY = clamp(finite(offsetY, 0), -1024, 1024)
        result.version = clamp(version, 1, Self.currentVersion)
        result.tilt = clamp(finite(tilt, 0), -1, 1)
        result.curve = clamp(finite(curve, 0), -1, 1)
        result.wave = clamp(finite(wave, 0), 0, 1)
        result.waveCount = clamp(finite(waveCount, 2), 0.5, 8)
        result.taper = clamp(finite(taper, 0), -0.9, 0.9)
        result.roughness = clamp(finite(roughness, 1), 0, 2)
        result.textureScale = clamp(finite(textureScale, 1), 0.25, 4)
        result.seed = clamp(finite(seed, 0), 0, 9999)
        result.luminosity = clamp(finite(luminosity, 0), -1, 1)
        result.toneMatch = clamp(finite(toneMatch, 0), 0, 1)
        result.exposureMix = clamp(finite(exposureMix, 0.5), 0, 1)
        result.exposureContrast = clamp(finite(exposureContrast, 0), 0, 1)
        result.exposureColor = clamp(finite(exposureColor, 1), 0, 1)
        result.exposureFade = clamp(finite(exposureFade, 0), 0, 1)
        if let analysis, !analysis.isValid { result.analysis = nil }
        return result
    }
}

extension SeamBlend: Codable {
    enum CodingKeys: String, CodingKey {
        case targetLayerID, edge, width, position, colorMatch, alignment, offsetX, offsetY, followsDetail, analysis
        case style, edgeStyle, colorReach, version
        case tilt, curve, wave, waveCount, taper, roughness, textureScale, seed, luminosity, protectSubjects, adaptiveWidth
        case toneMatch, exposureMode, exposureMix, exposureContrast, exposureColor, exposureFade, exposureArea
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        targetLayerID = try c.decode(String.self, forKey: .targetLayerID)
        edge = value(.edge, .left)
        width = value(.width, 80)
        position = value(.position, 0.5)
        colorMatch = value(.colorMatch, 1)
        alignment = value(.alignment, 1)
        offsetX = value(.offsetX, 0)
        offsetY = value(.offsetY, 0)
        followsDetail = value(.followsDetail, true)
        analysis = (try? c.decodeIfPresent(SeamAnalysis.self, forKey: .analysis)) ?? nil
        style = value(.style, .automatic)
        // Removed or unknown edge styles use Clean so existing projects still open.
        edgeStyle = value(.edgeStyle, .clean)
        colorReach = value(.colorReach, .nearSeam)
        // Blends saved without a version predate the refined renderer.
        version = value(.version, 1)
        // Blends saved before shapes and photo awareness keep their look: every new
        // setting decodes as neutral, including the photo-aware ones new blends turn on.
        tilt = value(.tilt, 0)
        curve = value(.curve, 0)
        wave = value(.wave, 0)
        waveCount = value(.waveCount, 2)
        taper = value(.taper, 0)
        roughness = value(.roughness, 1)
        textureScale = value(.textureScale, 1)
        seed = value(.seed, 0)
        luminosity = value(.luminosity, 0)
        protectSubjects = value(.protectSubjects, false)
        adaptiveWidth = value(.adaptiveWidth, false)
        toneMatch = value(.toneMatch, 0)
        exposureMode = value(.exposureMode, .film)
        exposureMix = value(.exposureMix, 0.5)
        exposureContrast = value(.exposureContrast, 0)
        exposureColor = value(.exposureColor, 1)
        exposureFade = value(.exposureFade, 0)
        exposureArea = value(.exposureArea, .everywhere)
    }
}

/// What an edge style draws, in the shaders' terms. The Core Image renderer and the live one
/// both read it, so a blend looks the same while it changes and once it's still.
struct SeamTexture {
    /// Which texture: 0 none, 1 organic, 2 glow, 3 the first brush, 4 grain, 5 brush, 6 light
    /// leak.
    var kind = 0.0
    /// How far it moves the seam, in output pixels.
    var amplitude = 0.0
    /// Its size in project units, so it stays attached to the photo at every zoom.
    var scale = 1.0
    /// The width that fine detail crosses over, in output pixels.
    var detail: Double
    /// How much wider each coarser band of a soft blend crosses over.
    var softness = 2.0

    /// `width` is the transition's width in output pixels.
    init(_ blend: SeamBlend, width: Double, soft: Bool) {
        detail = soft ? width * 1.1 : max(1.5, width * 0.3)
        let current = blend.version >= SeamBlend.currentVersion
        switch blend.edgeStyle {
        case .clean: break
        case .glow:
            kind = 2
            if soft { detail = width * 0.75 }
        case .organic:
            (kind, amplitude, scale) = (1, width * 0.8 * blend.roughness, 45 * blend.textureScale)
            if soft { detail = width * 0.5 }
        case .brush where current:
            // Paint has crisp edges, so the light and color stop with the bristles too.
            (kind, amplitude, scale) = (5, width * 1.1 * blend.roughness, 60 * blend.textureScale)
            (detail, softness) = (max(1.5, width * 0.05), 0.35)
        case .brush:
            (kind, amplitude, scale) = (3, width * 0.7 * blend.roughness, 60 * blend.textureScale)
            detail = soft ? width * 0.45 : max(1.5, width * 0.18)
        case .grain:
            (kind, amplitude, scale) = (4, width * 0.9 * blend.roughness, 3 * blend.textureScale)
            if soft { detail = width * 0.6 }
        case .leak:
            (kind, amplitude, scale) = (6, width * 0.5 * blend.roughness, 260 * blend.textureScale)
        }
    }
}

/// The geometry used for matching. Moving, cropping, or replacing either photo invalidates
/// its analysis; the soft transition continues to work until the user updates the match.
struct SeamSource: Codable, Hashable, Sendable {
    var assetID: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var rotation: Double
    var cornerRadius: Double
    var cropOffsetX: Double
    var cropOffsetY: Double
    var cropScale: Double
    var mask: ImageMask

    init(_ layer: Layer) {
        let image = layer.image ?? ImageProperties()
        assetID = image.assetID ?? ""
        x = layer.x; y = layer.y; width = layer.width; height = layer.height
        rotation = layer.rotation; cornerRadius = image.cornerRadius
        cropOffsetX = image.cropOffsetX; cropOffsetY = image.cropOffsetY; cropScale = image.cropScale
        mask = image.mask
    }

    /// From normalized layer space, with its origin at the top left, to the slide.
    var placement: CGAffineTransform {
        let angle = rotation * .pi / 180, c = cos(angle), s = sin(angle)
        return CGAffineTransform(a: c * width, b: s * width, c: -s * height, d: c * height,
                                 tx: x + width / 2 - (c * width - s * height) / 2,
                                 ty: y + height / 2 - (s * width + c * height) / 2)
    }
}

struct SeamAnalysis: Hashable, Sendable {
    var foreground: SeamSource
    var background: SeamSource
    var edge: SeamEdge
    /// Per-channel linear-light contrast and exposure correction.
    var gain: [Double] = [1, 1, 1]
    var bias: [Double] = [0, 0, 0]
    /// Translation in foreground layer coordinates, applied locally around the seam.
    var shiftX: Double = 0
    var shiftY: Double = 0
    var alignmentFound = false
    /// Normalized low-cost seam positions, from top to bottom or left to right.
    var path: [Double] = []
    /// Regions along the seam, in the same order as `path`. Each has its own linear-light
    /// color mapping (gain and bias, three channels each) and translation in foreground layer
    /// units, so sky and ground or near and distant detail are matched separately.
    var regionGain: [Double] = []
    var regionBias: [Double] = []
    var regionShift: [Double] = []
    /// A cut through calm, low-detail areas, used when the photos are blended softly.
    var softPath: [Double] = []
    /// Whether the photos show the same scene, which selects the automatic style.
    var sameScene: Bool?
    /// Transition width multipliers along the seam, in the same order as `path`: wider
    /// through calm areas, tighter through detail.
    var widthProfile: [Double] = []
    /// People and objects found in each photo, as 8-bit coverage rows (top to bottom) in
    /// normalized foreground layer space, `subjectWidth` × `subjectHeight`. The partner is
    /// mapped into the foreground's space, like the rest of the match.
    var subjectWidth: Int = 0
    var subjectHeight: Int = 0
    var foregroundSubjects: Data?
    var partnerSubjects: Data?
    /// Exposure changes per region, three channels each, that bring the foreground to its
    /// partner's light. Soft blends use them; matches saved before tone matching have none.
    var regionTone: [Double] = []

    static let maxSubjectEdge = 128

    var regionCount: Int { regionGain.count / 3 }
    var hasSubjects: Bool { subjectWidth > 0 && subjectHeight > 0 && (foregroundSubjects != nil || partnerSubjects != nil) }

    var isValid: Bool {
        func normalized(_ values: [Double]) -> Bool { values.count <= 2048 && values.allSatisfy { $0.isFinite && (0...1).contains($0) } }
        let regions = regionCount
        return gain.count == 3 && bias.count == 3 && gain.allSatisfy { $0.isFinite && (0.5...2).contains($0) }
            && bias.allSatisfy { $0.isFinite && (-0.5...0.5).contains($0) }
            && shiftX.isFinite && shiftY.isFinite && abs(shiftX) <= 1024 && abs(shiftY) <= 1024
            && normalized(path) && normalized(softPath)
            && regionGain.count % 3 == 0 && regions <= 256 && regionBias.count == regionGain.count
            && regionShift.count == regions * 2
            && regionGain.allSatisfy { $0.isFinite && (0.5...2).contains($0) }
            && regionBias.allSatisfy { $0.isFinite && (-0.5...0.5).contains($0) }
            && regionShift.allSatisfy { $0.isFinite && abs($0) <= 1024 }
            && (regionTone.isEmpty || regionTone.count == regionGain.count)
            && regionTone.allSatisfy { $0.isFinite && (0.1...10).contains($0) }
            && widthProfile.count <= 2048 && widthProfile.allSatisfy { $0.isFinite && (0.25...4).contains($0) }
            && subjectsValid
    }

    private var subjectsValid: Bool {
        if subjectWidth == 0 && subjectHeight == 0 { return foregroundSubjects == nil && partnerSubjects == nil }
        let edge = 1...Self.maxSubjectEdge
        guard edge.contains(subjectWidth), edge.contains(subjectHeight) else { return false }
        let count = subjectWidth * subjectHeight
        return [foregroundSubjects, partnerSubjects].allSatisfy { $0 == nil || $0!.count == count }
    }

    /// What region `index` of a seam does to one color channel: a gain and offset, or for a
    /// soft blend an exposure change.
    func color(region index: Int, channel: Int, soft: Bool) -> (gain: Double, bias: Double) {
        let i = index * 3 + channel
        if soft { return (regionTone.isEmpty ? 1 : regionTone[i], 0) }
        return regionGain.isEmpty ? (gain[channel], bias[channel]) : (regionGain[i], regionBias[i])
    }

    func matches(_ layer: Layer, _ target: Layer, edge: SeamEdge) -> Bool {
        isValid && self.edge == edge && foreground == SeamSource(layer) && background == SeamSource(target)
    }

    /// Where the partner's subjects are now, as a map from the space they were saved in to the
    /// foreground's, both normalized from the top left. They stay with the partner when either
    /// photo moves. Nil when there are none, or the partner shows something else.
    func partnerSubjectPlacement(_ layer: Layer, _ target: Layer) -> CGAffineTransform? {
        let now = SeamSource(target), old = background
        guard isValid, partnerSubjects != nil, now.assetID == old.assetID, now.mask == old.mask,
              now.cropScale == old.cropScale, now.cropOffsetX == old.cropOffsetX, now.cropOffsetY == old.cropOffsetY,
              [now, old, foreground, SeamSource(layer)].allSatisfy({ $0.width > 0 && $0.height > 0 }),
              abs(now.width * old.height - now.height * old.width) < 0.001 * now.width * old.height else { return nil }
        return foreground.placement.concatenating(old.placement.inverted())
            .concatenating(now.placement).concatenating(SeamSource(layer).placement.inverted())
    }

    /// A shared translation or scale changes the group's placement, not the matched join.
    func rebased(from old: Layer, to new: Layer, partnerFrom oldTarget: Layer, partnerTo newTarget: Layer) -> SeamAnalysis? {
        let sx = new.width / old.width, sy = new.height / old.height
        let dx = new.x - old.x * sx, dy = new.y - old.y * sy
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.000001 }
        if !close(sx, sy), old.rotation != 0 || oldTarget.rotation != 0 { return nil }
        func transformed(_ a: Layer, _ b: Layer) -> Bool {
            let source = SeamSource(a), target = SeamSource(b)
            return source.assetID == target.assetID && source.mask == target.mask
                && close(source.cropOffsetX, target.cropOffsetX) && close(source.cropOffsetY, target.cropOffsetY)
                && close(source.cropScale, target.cropScale) && close(source.rotation, target.rotation)
                && close(source.cornerRadius * sqrt(abs(sx * sy)), target.cornerRadius)
                && close(a.x * sx + dx, b.x) && close(a.y * sy + dy, b.y)
                && close(a.width * sx, b.width) && close(a.height * sy, b.height)
        }
        guard transformed(old, new), transformed(oldTarget, newTarget) else { return nil }
        var result = self
        result.foreground = SeamSource(new); result.background = SeamSource(newTarget)
        result.shiftX *= sx; result.shiftY *= sy
        for i in result.regionShift.indices { result.regionShift[i] *= i.isMultiple(of: 2) ? sx : sy }
        return result.isValid ? result : nil
    }
}

extension SeamAnalysis: Codable {
    enum CodingKeys: String, CodingKey {
        case foreground, background, edge, gain, bias, shiftX, shiftY, alignmentFound, path
        case regionGain, regionBias, regionShift, softPath, sameScene
        case widthProfile, subjectWidth, subjectHeight, foregroundSubjects, partnerSubjects, regionTone
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        foreground = try c.decode(SeamSource.self, forKey: .foreground)
        background = try c.decode(SeamSource.self, forKey: .background)
        edge = try c.decode(SeamEdge.self, forKey: .edge)
        gain = try c.decode([Double].self, forKey: .gain)
        bias = try c.decode([Double].self, forKey: .bias)
        shiftX = try c.decode(Double.self, forKey: .shiftX)
        shiftY = try c.decode(Double.self, forKey: .shiftY)
        alignmentFound = try c.decode(Bool.self, forKey: .alignmentFound)
        path = try c.decode([Double].self, forKey: .path)
        // Matches saved by the original renderer have no regional data.
        regionGain = try c.decodeIfPresent([Double].self, forKey: .regionGain) ?? []
        regionBias = try c.decodeIfPresent([Double].self, forKey: .regionBias) ?? []
        regionShift = try c.decodeIfPresent([Double].self, forKey: .regionShift) ?? []
        softPath = try c.decodeIfPresent([Double].self, forKey: .softPath) ?? []
        sameScene = try c.decodeIfPresent(Bool.self, forKey: .sameScene)
        // Matches saved before photo awareness have no width profile or subjects.
        widthProfile = (try? c.decodeIfPresent([Double].self, forKey: .widthProfile)) ?? []
        regionTone = (try? c.decodeIfPresent([Double].self, forKey: .regionTone)) ?? []
        subjectWidth = (try? c.decodeIfPresent(Int.self, forKey: .subjectWidth)) ?? 0
        subjectHeight = (try? c.decodeIfPresent(Int.self, forKey: .subjectHeight)) ?? 0
        foregroundSubjects = (try? c.decodeIfPresent(Data.self, forKey: .foregroundSubjects)) ?? nil
        partnerSubjects = (try? c.decodeIfPresent(Data.self, forKey: .partnerSubjects)) ?? nil
    }
}
