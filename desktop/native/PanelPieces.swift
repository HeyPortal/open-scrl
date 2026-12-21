import AppKit
import SwiftUI

// Shared pieces of the sidebar's Text, Shapes and Background panels.

struct PanelTitle: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A titled part of a panel, with a short note about what a click does.
struct PanelSection<Content: View>: View {
    var title: String
    var note: String?
    /// The note is about the selection, and so stands out.
    var applies = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                if let note {
                    Text(note)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(applies ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Controls for what is selected, set apart from what a click would add.
struct PanelCard<Content: View>: View {
    var title: String
    var symbol: String
    var locked = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if locked {
                    Label("Locked", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                }
            }
            content().disabled(locked)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.tint.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.tint.opacity(0.2)))
    }
}

struct PanelTip: View {
    var text: String
    var symbol: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The tiles of the original app's sidebar.
struct PanelTileStyle: ButtonStyle {
    var selected = false
    var padding: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, selected: selected, padding: padding)
    }

    private struct Tile: View {
        var configuration: Configuration
        var selected: Bool
        var padding: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            configuration.label
                .padding(padding)
                .frame(maxWidth: .infinity)
                .background(shape.fill(.quaternary.opacity(hovering && enabled ? 0.9 : 0.45)))
                .overlay(shape.strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5))
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.snappy(duration: 0.15), value: configuration.isPressed)
                .onHover { hovering = $0 }
                .contentShape(shape)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// A row of colors, and one for any other color.
struct ColorRow: View {
    var colors: [String]
    var current: String?
    var pick: (String) -> Void
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 8)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(colors, id: \.self) { hex in
                SwatchButton(
                    background: .solid(hex),
                    selected: current?.lowercased() == hex.lowercased(),
                    shape: AnyShape(Circle())
                ) { pick(hex) }
                .aspectRatio(1, contentMode: .fit)
            }
        }
    }
}

/// Draws a layer with the app's own renderer, so a preview is what the canvas will show.
@MainActor enum LayerArt {
    private struct Key: Hashable {
        var layers: [Layer]
        var width, height, points: Double
    }
    private static var drawn: [Key: CGImage] = [:]

    /// `points` is the width it's shown at.
    static func image(_ layers: [Layer], size: CGSize, points: Double) -> CGImage? {
        let key = Key(layers: layers, width: size.width, height: size.height, points: points)
        if let found = drawn[key] { return found }
        let k = points * 2 / size.width
        let w = Int((size.width * k).rounded()), h = Int((size.height * k).rounded())
        guard w > 0, h > 0, let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: HexColor.srgb,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: k, y: -k)
        for layer in layers {
            Renderer.drawLayer(layer, origin: CGPoint(x: layer.x, y: layer.y), cg: cg, assets: [:], images: nil, options: RenderOptions())
        }
        guard let made = cg.makeImage() else { return nil }
        if drawn.count > 300 { drawn.removeAll() }
        drawn[key] = made
        return made
    }
}

/// A color as `#rrggbb`, however it was written and without how see-through it is.
func solidHex(_ hex: String) -> String {
    guard let c = HexColor.components(hex) else { return "#111111" }
    func byte(_ v: Double) -> Int { Int((v * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(c.r), byte(c.g), byte(c.b))
}

/// The style keys that differ between two versions of a layer, ready for the `styleLayers`
/// command. A key that went away is null.
func styleChanges(from old: Layer, to new: Layer) -> [String: Any] {
    guard let a = encodeJSONValue(old) as? [String: Any], let b = encodeJSONValue(new) as? [String: Any] else { return [:] }
    var out: [String: Any] = [:]
    for (key, value) in b where !(a[key].map { ($0 as AnyObject).isEqual(value) } ?? false) { out[key] = value }
    for key in a.keys where b[key] == nil { out[key] = NSNull() }
    return out
}

extension StudioModel {
    /// Changes several layers in one undo step. Layers that stay the same are left out.
    func restyle(_ layers: [StudioState.LayerInfo], _ change: (inout Layer) -> Void) {
        let styles: [[String: Any]] = layers.compactMap { info in
            guard !info.locked, let old = info.style else { return nil }
            var new = old
            change(&new)
            let values = styleChanges(from: old, to: new)
            return values.isEmpty ? nil : ["layer": info.id, "values": values]
        }
        if !styles.isEmpty { send("styleLayers", ["styles": styles]) }
    }

    /// Colors already used in this carousel, most used first.
    func usedColors(limit: Int = 8) -> [String] {
        var counts: [String: Int] = [:]
        func add(_ hex: String) {
            guard let c = HexColor.components(hex), c.a > 0.99 else { return }
            counts[hex.lowercased(), default: 0] += 1
        }
        for layer in layers {
            if let text = layer.style?.text { add(text.fill) }
            if let shape = layer.style?.shape { add(shape.fill) }
        }
        for slide in slides {
            if case .solid(let hex) = slide.background { add(hex) }
        }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(limit).map(\.key)
    }
}

/// Colors taken from a photo.
struct PhotoColors: Equatable, Sendable {
    var solids: [String]
    var gradients: [Gradient]

    @MainActor private static var found: [String: PhotoColors] = [:]

    @MainActor static func of(_ path: String, video: Bool) async -> PhotoColors? {
        if let known = found[path] { return known }
        let colors = await Task.detached(priority: .userInitiated) { () -> PhotoColors? in
            guard let image = Images.load(path, video: video, edge: 256)?.cg else { return nil }
            return PhotoColors(image)
        }.value
        if let colors { found[path] = colors }
        return colors
    }

    private typealias RGB = SIMD3<Double>
    private static func luma(_ c: RGB) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    private static func chroma(_ c: RGB) -> Double { c.max() - c.min() }
    private static func hex(_ c: RGB) -> String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(c.x), byte(c.y), byte(c.z))
    }
    private static func far(_ a: RGB, _ b: RGB) -> Double {
        let d = a - b
        return (d * d).sum()
    }

    /// Groups the photo's colors around a few of them. The same photo always gives the same ones.
    init?(_ image: CGImage) {
        let side = 48
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let cg = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                     space: HexColor.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            cg.interpolationQuality = .medium
            cg.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drew else { return nil }
        let pixels: [RGB] = stride(from: 0, to: bytes.count, by: 4).compactMap { i in
            bytes[i + 3] < 128 ? nil : RGB(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / 255
        }
        guard !pixels.isEmpty else { return nil }
        var centers = [pixels.reduce(RGB.zero, +) / Double(pixels.count)]
        while centers.count < 6 {
            // The next one starts at the color least like those so far.
            let next = pixels.max { a, b in
                centers.map { Self.far(a, $0) }.min()! < centers.map { Self.far(b, $0) }.min()!
            }!
            if centers.map({ Self.far(next, $0) }).min()! < 0.002 { break }
            centers.append(next)
        }
        var counts = [Int](repeating: 0, count: centers.count)
        for _ in 0..<8 {
            var sums = [RGB](repeating: .zero, count: centers.count)
            counts = [Int](repeating: 0, count: centers.count)
            for p in pixels {
                let near = centers.indices.min { Self.far(p, centers[$0]) < Self.far(p, centers[$1]) }!
                sums[near] += p
                counts[near] += 1
            }
            for i in centers.indices where counts[i] > 0 { centers[i] = sums[i] / Double(counts[i]) }
        }
        let ranked = centers.indices.filter { counts[$0] > 0 }.sorted { counts[$0] > counts[$1] }.map { centers[$0] }
        let main = ranked[0]
        let accent = ranked.max { Self.chroma($0) < Self.chroma($1) }!
        let darkest = ranked.min { Self.luma($0) < Self.luma($1) }!
        let lightest = ranked.max { Self.luma($0) < Self.luma($1) }!
        let l = Self.luma(darkest)
        let deep = l > 0.16 ? darkest * (0.16 / l) : darkest
        let tint = lightest + (RGB(repeating: 1) - lightest) * 0.65
        var picked: [RGB] = []
        for c in [main, accent] + ranked + [deep, tint] where picked.allSatisfy({ Self.far($0, c) > 0.006 }) { picked.append(c) }
        solids = picked.prefix(6).map(Self.hex)
        gradients = [
            .twoColor(Self.hex(main), Self.hex(deep), angle: 160),
            .twoColor(Self.hex(tint), Self.hex(accent), angle: 135),
        ]
    }
}

extension Gradient {
    var reversed: Gradient {
        Gradient(type: type, angle: angle, stops: sortedStops.reversed().map { GradientStop(offset: 1 - $0.offset, color: $0.color) })
    }
    func turned(_ degrees: Double) -> Gradient {
        Gradient(type: type, angle: Geometry.normalizedDegrees(angle + degrees), stops: stops)
    }
}
