import AppKit
import SwiftUI

/// A shape as fractions of the slide, which may reach onto the next one.
private struct ShapeItem {
    var shape = ShapeKind.rect
    var frame: CGRect
    var fill = "#7c5cff"
    var stroke = "transparent"
    /// The stroke, corners and shadow, as fractions of the slide's width.
    var strokeWidth = 0.0
    var radius = 0.0
    var shadow = false

    func layer(_ name: String, _ f: CanvasFormat) -> Layer {
        Layer(id: "new", name: name, x: frame.minX * f.width, y: frame.minY * f.height, width: frame.width * f.width, height: frame.height * f.height,
              shadow: shadow ? Shadow(color: "#000000", opacity: 0.28, blur: 0.033 * f.width, offsetX: 0, offsetY: 0.016 * f.width) : nil,
              content: .shape(ShapeProperties(shape: shape, fill: fill, stroke: stroke, strokeWidth: (strokeWidth * f.width).rounded(),
                                              cornerRadius: (radius * f.width).rounded())))
    }
}

private struct ShapePick: Identifiable {
    enum Spot { case front, behindText }
    var name: String
    var help: String
    var spot = Spot.front
    var item: (CanvasFormat) -> ShapeItem
    var id: String { name }

    /// A square or circle, centered at a point of the slide.
    private static func round(_ size: Double, at: CGPoint, _ f: CanvasFormat) -> CGRect {
        let h = size * f.width / f.height
        return CGRect(x: at.x - size / 2, y: at.y - h / 2, width: size, height: h)
    }

    static let blocks: [ShapePick] = [
        ShapePick(name: "Caption Card", help: "A dark card for a caption, behind the slide’s text", spot: .behindText) { _ in
            ShapeItem(frame: CGRect(x: 0.06, y: 0.72, width: 0.88, height: 0.21), fill: "#111827cc", radius: 0.03)
        },
        ShapePick(name: "Half Panel", help: "Covers the lower half, behind the slide’s text", spot: .behindText) { _ in
            ShapeItem(frame: CGRect(x: 0, y: 0.56, width: 1, height: 0.44), fill: "#f5f4f0")
        },
        ShapePick(name: "Dim", help: "Darkens the whole slide, behind its text", spot: .behindText) { _ in
            ShapeItem(frame: CGRect(x: 0, y: 0, width: 1, height: 1), fill: "#00000066")
        },
        ShapePick(name: "Frame", help: "A thin line inside the slide’s edges") { f in
            let inset = 0.05, down = inset * f.width / f.height
            return ShapeItem(frame: CGRect(x: inset, y: down, width: 1 - 2 * inset, height: 1 - 2 * down),
                             fill: "transparent", stroke: "#ffffff", strokeWidth: 0.006)
        },
        ShapePick(name: "Pill", help: "A label, such as for a date or a place") { f in
            ShapeItem(frame: CGRect(x: 0.32, y: 0.06, width: 0.36, height: 0.075 * f.width / f.height), fill: "#111827e6", radius: 0.0375)
        },
        ShapePick(name: "Ring", help: "An outlined circle") { f in
            ShapeItem(shape: .ellipse, frame: round(0.4, at: CGPoint(x: 0.5, y: 0.5), f), fill: "transparent", stroke: "#ffffff", strokeWidth: 0.009)
        },
    ]
    static let joins: [ShapePick] = [
        ShapePick(name: "Circle", help: "A circle over the edge between two slides") { f in
            ShapeItem(shape: .ellipse, frame: round(0.5, at: CGPoint(x: 1, y: 0.3), f), fill: "#fb7185")
        },
        ShapePick(name: "Ribbon", help: "A band over the edge between two slides") { _ in
            ShapeItem(frame: CGRect(x: 0.55, y: 0.78, width: 0.9, height: 0.11), fill: "#111827eb", radius: 0.025)
        },
        ShapePick(name: "Line", help: "A line from one slide to the next") { f in
            ShapeItem(frame: CGRect(x: 0.6, y: 0.5 - 0.004 * f.width / f.height, width: 0.8, height: 0.008 * f.width / f.height),
                      fill: "#ffffff", radius: 0.004)
        },
    ]
}

/// The original app's six shapes, whose sizes the editor knows.
private let basicShapes: [(name: String, preview: CGSize, radius: Double, tinted: Bool)] = [
    ("Rectangle", CGSize(width: 44, height: 32), 4, true), ("Ellipse", CGSize(width: 44, height: 32), 999, true),
    ("Rounded", CGSize(width: 34, height: 34), 10, true), ("Circle", CGSize(width: 34, height: 34), 999, true),
    ("Banner", CGSize(width: 52, height: 14), 2, false), ("Divider", CGSize(width: 52, height: 4), 2, false),
]

struct StudioShapesSidebar: View {
    var model: StudioModel
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        let chosen = model.selectedLayers
        let shapes = chosen.filter { $0.kind == "shape" && $0.style?.shape != nil }
        let format = model.canvasFormat

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PanelTitle(title: "Shapes", subtitle: "Use shapes as color blocks, frames, and text backgrounds.")

                PanelSection(title: "Basic", note: "Click to add") {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(basicShapes, id: \.name) { shape in
                            Button { model.send("addShape", ["value": shape.name.lowercased()]) } label: {
                                VStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: min(shape.radius, min(shape.preview.width, shape.preview.height) / 2), style: .continuous)
                                        .fill(shape.tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                        .frame(width: shape.preview.width, height: shape.preview.height)
                                        .frame(height: 40)
                                    caption(shape.name)
                                }
                            }
                            .buttonStyle(PanelTileStyle())
                        }
                    }
                }

                // Below the basic shapes, so they stay put while several are added.
                if !shapes.isEmpty, shapes.count == chosen.count {
                    ShapeCard(model: model, layers: shapes, first: shapes.first { $0.id == model.state.selected } ?? shapes[0])
                } else if !chosen.isEmpty {
                    backdrops(chosen)
                }

                PanelSection(title: "Blocks", note: "Click to add") {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(ShapePick.blocks) { pick in tile(pick, format, slides: 1) { add(pick, format) } }
                    }
                }

                let count = model.slides.count
                PanelSection(title: "Across Two Slides", note: count > 1 ? joinNote : "Needs two slides") {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(ShapePick.joins) { pick in tile(pick, format, slides: 2) { add(pick, format) } }
                    }
                }
                .disabled(count < 2)

                EverySlideSection(model: model)

                PanelTip(text: "Press R for a rectangle or O for an ellipse while the canvas is focused.", symbol: "keyboard")
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// The last slide joins the one before it.
    private var joinStart: Int { min(model.state.active, max(0, model.slides.count - 2)) }
    private var joinNote: String { "Slides \(joinStart + 1) and \(joinStart + 2)" }

    private func tile(_ pick: ShapePick, _ format: CanvasFormat, slides: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                SlideSketch(layer: pick.item(format).layer("", format), format: format, slides: slides).frame(height: 40)
                caption(pick.name)
            }
        }
        .buttonStyle(PanelTileStyle())
        .help(pick.help)
    }

    private func add(_ pick: ShapePick, _ format: CanvasFormat) {
        let across = pick.item(format).frame.maxX > 1.0001
        let layer = pick.item(format).layer(across ? "Join \(pick.name)" : pick.name, format)
        var arguments: [String: Any] = [:]
        if pick.spot == .behindText {
            let words = model.layers.filter { $0.slide == model.state.active && $0.kind == "text" && $0.visible }.map(\.id)
            if !words.isEmpty { arguments = ["spot": "under", "under": words] }
        }
        arguments["layers"] = [shapeItem(layer, slide: across ? joinStart : model.state.active)]
        model.send("addLayers", arguments)
    }

    // MARK: Behind a selection

    private func backdrops(_ chosen: [StudioState.LayerInfo]) -> some View {
        let photo = chosen.allSatisfy(\.isMedia)
        let w = model.canvasFormat.width
        let looks: [(name: String, fill: String, shadow: Bool)] = [("White", "#ffffff", true), ("Light", "#ffffffcc", false), ("Dark", "#111827cc", false)]
        let blend = chosen.contains { $0.style?.groupKind == .blend }
        return PanelCard(title: photo ? "Behind the Photo" : "Behind the Selection", symbol: "square.2.layers.3d.bottom.filled") {
            if blend {
                Text("Photos in a blend group can’t have a shape between them.").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    ForEach(looks, id: \.name) { look in
                        Button {
                            var values: [String: Any] = ["fill": look.fill, "cornerRadius": photo ? 0 : (w * 0.025).rounded()]
                            if look.shadow, let shadow = encodeJSONValue(studioShadowPresets[0].shadow) { values["shadow"] = shadow }
                            model.send("backdrop", ["padding": (w * (photo ? 0.03 : 0.035)).rounded(), "values": values])
                        } label: {
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(HexColor.color(look.fill))
                                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.15)))
                                    .frame(height: 24)
                                caption(look.name)
                            }
                        }
                        .buttonStyle(PanelTileStyle())
                        .help("Put a \(look.name.lowercased()) shape behind what’s selected")
                    }
                }
            }
        }
    }
}

/// A layer described for the `addLayers` and `furnish` commands.
private func shapeItem(_ layer: Layer, slide: Int, contrast: Bool = false) -> [String: Any] {
    ["kind": layer.text == nil ? "shape" : "text", "name": layer.name, "slide": slide, "contrast": contrast,
     "frame": [layer.x, layer.y, layer.width, layer.height], "values": encodeJSONValue(layer) ?? [:]]
}

/// A layer on one small slide, or over the edge between two.
private struct SlideSketch: View {
    var layer: Layer
    var format: CanvasFormat
    var slides: Int

    var body: some View {
        Canvas { context, size in
            let gap = 1.5
            let k = min(size.height / format.height, (size.width - gap * Double(slides - 1)) / (format.width * Double(slides)))
            let w = format.width * k, h = format.height * k
            let left = (size.width - w * Double(slides)) / 2, top = (size.height - h) / 2
            for i in 0..<slides {
                let slide = CGRect(x: left + Double(i) * w + (i > 0 ? gap / 2 : 0), y: top, width: w - (slides > 1 ? gap / 2 : 0), height: h)
                context.fill(Path(roundedRect: slide, cornerRadius: 2), with: .color(Color(white: 0.55)))
            }
            guard let props = layer.shape else { return }
            let rect = CGRect(x: left + layer.x * k, y: top + layer.y * k, width: layer.width * k, height: max(1.5, layer.height * k))
            let path = props.shape == .ellipse ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: min(props.cornerRadius * k, rect.height / 2))
            if !HexColor.isTransparent(props.fill) { context.fill(path, with: .color(HexColor.color(props.fill))) }
            if props.strokeWidth > 0 { context.stroke(path, with: .color(HexColor.color(props.stroke)), lineWidth: max(1, props.strokeWidth * k)) }
        }
        .accessibilityHidden(true)
    }
}

/// Looks, corners and colors for selected shapes.
private struct ShapeCard: View {
    var model: StudioModel
    var layers: [StudioState.LayerInfo]
    var first: StudioState.LayerInfo

    private enum Form: String, CaseIterable { case square = "Square", soft = "Soft", pill = "Pill", ellipse = "Ellipse" }

    private static func form(_ info: StudioState.LayerInfo) -> Form {
        let props = info.shapeProperties, half = min(info.width, info.height) / 2
        if props.shape == .ellipse { return .ellipse }
        return props.cornerRadius < 1 ? .square : props.cornerRadius >= half - 1 ? .pill : .soft
    }

    private struct Look {
        var name: String
        var change: (inout Layer, String) -> Void
    }
    /// Each look keeps the shape's own color where it can.
    private let looks: [Look] = [
        Look(name: "Solid") { layer, color in
            layer.shape?.fill = color
            layer.shape?.strokeWidth = 0
            layer.shadow = nil
        },
        Look(name: "Glass") { layer, color in
            layer.shape?.fill = color + "a6"
            layer.shape?.strokeWidth = 0
            layer.shadow = nil
        },
        Look(name: "Outline") { layer, color in
            layer.shape?.fill = "transparent"
            layer.shape?.stroke = color
            let width = max(4, (min(layer.width, layer.height) * 0.02).rounded())
            layer.shape?.strokeWidth = width
            layer.shadow = nil
        },
        Look(name: "Raised") { layer, color in
            layer.shape?.fill = color
            layer.shape?.strokeWidth = 0
            layer.shadow = studioShadowPresets[0].shadow
        },
    ]

    /// The color that stands for a shape: its fill, or its line when it has no fill.
    private func color(_ layer: Layer) -> String {
        guard let props = layer.shape else { return "#7c5cff" }
        let hex = HexColor.isTransparent(props.fill) ? props.stroke : props.fill
        return HexColor.isTransparent(hex) ? "#7c5cff" : solidHex(hex)
    }

    var body: some View {
        let locked = layers.allSatisfy(\.locked)
        let own = first.style.map(color) ?? "#7c5cff"
        PanelCard(title: layers.count > 1 ? "\(layers.count) Shapes" : first.name, symbol: layerKindSymbol("shape", shapeKind: first.shapeKind), locked: locked) {
            Picker("Shape", selection: Binding(get: { Self.form(first) }, set: reshape)) {
                ForEach(Form.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                ForEach(looks, id: \.name) { look in
                    let on = layers.allSatisfy { info in
                        guard let old = info.style else { return false }
                        var new = old
                        look.change(&new, color(old))
                        // An outline of any width is an outline.
                        let line = (old.shape?.strokeWidth ?? 0) > 0
                        guard line == ((new.shape?.strokeWidth ?? 0) > 0), !line || old.shape?.stroke == new.shape?.stroke else { return false }
                        return old.shape?.fill == new.shape?.fill && old.shadow == new.shadow
                    }
                    Button { model.restyle(layers) { look.change(&$0, color($0)) } } label: {
                        Text(look.name).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .buttonStyle(PanelTileStyle(selected: on, padding: 5))
                }
            }

            ColorRow(colors: colors, current: own) { hex in paint(hex) }
            HStack {
                ColorPicker("Color", selection: hexColorBinding(own) { hex in paint(hex) }, supportsOpacity: false).labelsHidden()
                Spacer(minLength: 0)
                if model.slides.count > 1 {
                    Button("Copy to Every Slide", systemImage: "square.on.square") { model.send("repeatLayers") }
                        .help("Puts the same shape in the same place on the other slides")
                }
            }
            .controlSize(.small)
        }
    }

    private var colors: [String] {
        var out = ["#ffffff", "#111827"]
        for hex in model.usedColors() + ["#7c5cff", "#fb7185", "#fde68a", "#34d399", "#60a5fa", "#f5f4f0"]
        where !out.contains(hex) && out.count < 8 { out.append(hex) }
        return out
    }

    /// Colors the fill, keeping how see-through it is, or the line of an outline.
    private func paint(_ hex: String) {
        model.restyle(layers) { layer in
            guard let props = layer.shape else { return }
            if HexColor.isTransparent(props.fill) {
                layer.shape?.stroke = hex
            } else {
                let alpha = HexColor.components(props.fill)?.a ?? 1
                layer.shape?.fill = solidHex(hex) + (alpha < 0.998 ? String(format: "%02x", Int((alpha * 255).rounded())) : "")
            }
        }
    }

    private func reshape(_ form: Form) {
        model.restyle(layers) { layer in
            let half = min(layer.width, layer.height) / 2
            layer.shape?.shape = form == .ellipse ? .ellipse : .rect
            switch form {
            case .square: layer.shape?.cornerRadius = 0
            case .soft: layer.shape?.cornerRadius = min(24, (half * 0.6).rounded())
            case .pill: layer.shape?.cornerRadius = half
            case .ellipse: break
            }
        }
    }
}

// MARK: - Every slide

/// Page numbers and the like, placed on every slide at once. A second click replaces them, so
/// they can catch up after slides are added or moved.
private struct EverySlideSection: View {
    var model: StudioModel
    @AppStorage("everySlideTop") private var top = false
    @AppStorage("everySlideSkipsCover") private var skipCover = false
    @AppStorage("everySlideHandle") private var handle = ""

    private enum Extra: String, CaseIterable {
        case numbers = "Page Number", dots = "Page Dots", bar = "Progress Bar", arrow = "Swipe Arrow", handle = "Handle"
        var title: String { self == .numbers ? "Page Numbers" : rawValue }
        var symbol: String {
            switch self {
            case .numbers: "number"
            case .dots: "ellipsis"
            case .bar: "chart.bar.horizontal.page"
            case .arrow: "arrow.right.circle"
            case .handle: "at"
            }
        }
    }

    var body: some View {
        PanelSection(title: "On Every Slide") {
            HStack {
                Picker("Position", selection: $top) {
                    Text("Top").tag(true)
                    Text("Bottom").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Toggle("Skip Cover", isOn: $skipCover).toggleStyle(.checkbox)
            }
            .controlSize(.small)

            VStack(spacing: 6) {
                ForEach(Extra.allCases, id: \.self) { extra in
                    if extra == .handle {
                        TextField("@yourhandle", text: $handle)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Handle")
                            .onSubmit { if !handle.isEmpty { put(extra) } }
                    }
                    row(extra)
                }
            }
        }
        .disabled(model.slides.isEmpty)
    }

    private func row(_ extra: Extra) -> some View {
        let there = model.layers.filter { $0.name == extra.rawValue }
        let fresh = there.isEmpty || signature(pieces(extra)) == signature(there)
        let ready = extra == .handle ? !handle.trimmingCharacters(in: .whitespaces).isEmpty : extra == .numbers || model.slides.count > 1
        return HStack(spacing: 8) {
            Label(extra.title, systemImage: extra.symbol).font(.callout).lineLimit(1)
            if !fresh {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .help("The slides changed since these were added")
                    .accessibilityLabel("Out of date")
            }
            Spacer(minLength: 4)
            if !there.isEmpty {
                Button { model.send("furnish", ["name": extra.rawValue, "layers": [[String: Any]]()]) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Remove from every slide")
                    .accessibilityLabel("Remove \(extra.title)")
            }
            Button(there.isEmpty ? "Add" : "Update") { put(extra) }
                .controlSize(.small)
                .disabled(!ready)
                .help(there.isEmpty ? "Add to every slide" : "Put them back as they should be now")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.45)))
    }

    private func put(_ extra: Extra) {
        let layers = pieces(extra).map { shapeItem($0.layer, slide: $0.slide, contrast: extra != .arrow) }
        if !layers.isEmpty { model.send("furnish", ["name": extra.rawValue, "layers": layers]) }
    }

    private typealias Piece = (slide: Int, layer: Layer)
    private func pieces(_ extra: Extra) -> [Piece] {
        let f = model.canvasFormat, n = model.slides.count
        guard n > 0 else { return [] }
        let w = f.width, side = 0.06 * w, line = 0.05 * w
        // The middle of a line that all of these share.
        let y = top ? 0.055 * w : f.height - 0.055 * w
        func shape(_ kind: ShapeKind = .rect, _ x: Double, _ width: Double, _ height: Double, fill: String = "#ffffff", opacity: Double = 1) -> Layer {
            Layer(id: "new", name: extra.rawValue, x: x, y: y - height / 2, width: width, height: height, opacity: opacity,
                  content: .shape(ShapeProperties(shape: kind, fill: fill, cornerRadius: height / 2)))
        }
        func text(_ words: String, _ x: Double, _ width: Double, _ align: TextAlignment) -> Layer {
            Layer(id: "new", name: extra.rawValue, x: x, y: y - line / 2, width: width, height: line,
                  content: .text(TextProperties(text: words, fontSize: (0.03 * w).rounded(), fontWeight: 600, align: align)))
        }
        return ((skipCover && n > 1 ? 1 : 0)..<n).flatMap { i -> [Piece] in
            switch extra {
            case .numbers:
                return [(i, text("\(i + 1)/\(n)", w - side - 0.12 * w, 0.12 * w, .right))]
            case .handle:
                let name = handle.trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? [] : [(i, text(name, side, 0.5 * w, .left))]
            case .dots:
                guard n > 1 else { return [] }
                let d = min(0.012 * w, 0.44 * w / Double(2 * n + 1)), long = d * 3
                let total = Double(n - 1) * 2 * d + long
                var x = (w - total) / 2
                return (0..<n).map { j in
                    let here = j == i
                    defer { x += (here ? long : d) + d }
                    return (i, shape(.rect, x, here ? long : d, d, opacity: here ? 1 : 0.45))
                }
            case .bar:
                guard n > 1 else { return [] }
                // Closer to the edge than the others, so it can be there along with them.
                let height = 0.007 * w, full = 0.88 * w, edge = 0.022 * w
                var track = shape(.rect, side, full, height, opacity: 0.35), done = shape(.rect, side, full * Double(i + 1) / Double(n), height)
                track.y = (top ? edge : f.height - edge) - height / 2
                done.y = track.y
                return [(i, track), (i, done)]
            case .arrow:
                guard i < n - 1 else { return [] }
                let size = 0.08 * w, x = w - size - 0.035 * w, middle = f.height / 2
                var disc = shape(.ellipse, x, size, size)
                disc.y = middle - size / 2
                disc.shadow = Shadow(color: "#000000", opacity: 0.25, blur: 0.02 * w, offsetX: 0, offsetY: 0.006 * w)
                var arrow = text("→", x, size, .center)
                arrow.y = middle - line / 2
                arrow.text?.fontSize = (0.042 * w).rounded()
                return [(i, disc), (i, arrow)]
            }
        }
    }

    /// What each slide's pieces are, from left to right, wherever they were moved to.
    private func signature(_ pieces: [Piece]) -> [String] {
        pieces.map { slide, layer in (slide, layer.x.rounded(), layer.text?.text ?? "\(Int((layer.width / 4).rounded()))") }
            .sorted { $0 < $1 }
            .map { "\($0.0):\($0.2)" }
    }
    private func signature(_ layers: [StudioState.LayerInfo]) -> [String] {
        signature(layers.compactMap { info in info.style.map { (info.slide, $0) } })
    }
}
