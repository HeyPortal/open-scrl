import SwiftUI

// MARK: - Slide thumbnails

/// The minimum needed to draw one slide, so thumbnails only redraw when their slide changes.
struct SlideScene: Equatable {
    var format: CanvasFormat
    var background: Background
    var items: [SceneItem]
    var assets: [String: MediaAsset]

    init(project: Project, index: Int) {
        format = project.format
        background = project.slides.indices.contains(index) ? project.slides[index].background : .white
        let viewport = project.viewport(ofSlide: index)
        items = project.scene(intersecting: viewport).map { item in
            var local = item
            local.origin.x -= viewport.minX
            return local
        }
        var ids = Set(items.compactMap { $0.layer.image?.assetID })
        if let id = background.imageAssetID { ids.insert(id) }
        assets = project.assetsByID.filter { ids.contains($0.key) }
    }
}

struct SlideThumbnail: View, Equatable {
    let scene: SlideScene
    let images: ImageCache
    let revision: Int
    var editorPlaceholders = true

    static func == (a: SlideThumbnail, b: SlideThumbnail) -> Bool {
        a.revision == b.revision && a.scene == b.scene && a.editorPlaceholders == b.editorPlaceholders
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            context.withCGContext { cg in
                let scale = size.width / scene.format.width
                cg.scaleBy(x: scale, y: scale)
                let rect = CGRect(origin: .zero, size: scene.format.size)
                cg.clip(to: rect)
                Renderer.drawBackground(scene.background, in: rect, cg: cg, images: images, assets: scene.assets, checkerboard: editorPlaceholders)
                var options = RenderOptions(editor: editorPlaceholders)
                options.interpolation = .medium
                Renderer.drawScene(scene.items, cg: cg, assets: scene.assets, images: images, options: options)
            }
        }
        .aspectRatio(scene.format.aspectRatio, contentMode: .fit)
    }
}

// MARK: - Format glyph

/// A small rectangle showing a canvas format's proportions.
struct FormatGlyph: View {
    var format: CanvasFormat
    var maxSize = CGSize(width: 28, height: 34)
    var selected = false

    var body: some View {
        let ratio = format.aspectRatio
        let size = ratio >= maxSize.width / maxSize.height
            ? CGSize(width: maxSize.width, height: maxSize.width / ratio)
            : CGSize(width: maxSize.height * ratio, height: maxSize.height)
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary.opacity(0.45)))
            .frame(width: size.width, height: size.height)
            .frame(width: maxSize.width, height: maxSize.height)
    }
}

// MARK: - Backgrounds

extension Gradient {
    /// A SwiftUI fill matching the renderer: CSS-style angles, radial reaching the farthest corner.
    var shapeStyle: AnyShapeStyle {
        let stops = sortedStops.map { SwiftUI.Gradient.Stop(color: HexColor.color($0.color), location: $0.offset) }
        if type == .radial {
            return AnyShapeStyle(EllipticalGradient(stops: stops, center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5.squareRoot()))
        }
        let r = Geometry.radians(angle)
        let d = CGPoint(x: sin(r), y: -cos(r))
        return AnyShapeStyle(LinearGradient(stops: stops,
                                            startPoint: UnitPoint(x: 0.5 - d.x / 2, y: 0.5 - d.y / 2),
                                            endPoint: UnitPoint(x: 0.5 + d.x / 2, y: 0.5 + d.y / 2)))
    }
}

extension Background {
    /// A SwiftUI fill matching the renderer's CSS-style gradient angle.
    var shapeStyle: AnyShapeStyle {
        switch self {
        case .solid(let hex):
            return AnyShapeStyle(HexColor.color(hex))
        case .gradient(let gradient):
            return gradient.shapeStyle
        case .image(let image):
            return AnyShapeStyle(HexColor.color(image.color))
        case .transparent:
            return AnyShapeStyle(Color.white)
        }
    }

    var accessibilityName: String {
        switch self {
        case .solid(let hex): "Solid \(hex)"
        case .gradient(let gradient): "Gradient from \(gradient.firstColor) to \(gradient.lastColor)"
        case .image: "Photo"
        case .transparent: "Transparent"
        }
    }
}

struct SwatchButton: View {
    var background: Background
    var selected: Bool
    var shape: AnyShape = AnyShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    var action: () -> Void
    @State private var hovering = false

    private var check: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(3)
            .background(Circle().fill(.tint))
    }

    private var swatch: some View {
        let fill = shape.fill(background.shapeStyle)
        let bordered = fill.overlay { shape.stroke(.primary.opacity(0.12), lineWidth: 1) }
        let checked = bordered.overlay { if selected { check } }
        return checked
            .padding(2)
            .overlay { if selected { shape.stroke(.tint, lineWidth: 2) } }
            .scaleEffect(hovering ? 1.06 : 1)
            .animation(.snappy(duration: 0.15), value: hovering)
    }

    var body: some View {
        Button(action: action) { swatch }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(background.accessibilityName)
        .accessibilityLabel(background.accessibilityName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Numeric input

/// A compact number field with a label you can drag to scrub the value (like pro design apps).
struct ScrubField: View {
    var label: String
    var systemImage: String?
    @Binding var value: Double
    var range: ClosedRange<Double> = -100_000...100_000
    var step: Double = 1
    var suffix: String?
    var fractionDigits = 0
    var onScrubBegan: () -> Void = {}
    var onScrubEnded: () -> Void = {}

    @State private var scrubStart: Double?
    @State private var hoveringLabel = false

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if let systemImage { Image(systemName: systemImage).imageScale(.small) } else { Text(label) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(hoveringLabel ? .primary : .secondary)
            .frame(minWidth: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                hoveringLabel = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        if scrubStart == nil { scrubStart = value; onScrubBegan() }
                        let delta = (drag.translation.width / 2).rounded() * step
                        value = clamp((scrubStart ?? value) + delta, range.lowerBound, range.upperBound)
                    }
                    .onEnded { _ in
                        scrubStart = nil
                        onScrubEnded()
                    }
            )
            .help("Drag to adjust \(label)")
            TextField(label, value: Binding(get: { value }, set: { value = clamp($0, range.lowerBound, range.upperBound) }),
                      format: .number.precision(.fractionLength(0...fractionDigits)))
                .textFieldStyle(.plain)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .labelsHidden()
            if let suffix { Text(suffix).font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.6)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

// MARK: - Angle dial

struct AngleDial: View {
    @Binding var degrees: Double
    var size: CGFloat = 28
    var onBegan: () -> Void = {}
    var onEnded: () -> Void = {}
    @State private var dragging = false

    var body: some View {
        let shown = Geometry.normalizedDegrees(degrees)
        ZStack {
            Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1)
            Capsule()
                .fill(.tint)
                .frame(width: 2, height: size / 2 - 3)
                .offset(y: -(size / 4 - 1.5))
                .rotationEffect(.degrees(shown))
            Circle().fill(.tint).frame(width: 5, height: 5)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !dragging { dragging = true; onBegan() }
                    let c = CGPoint(x: size / 2, y: size / 2)
                    var angle = atan2(drag.location.y - c.y, drag.location.x - c.x) * 180 / .pi + 90
                    if NSEvent.modifierFlags.contains(.shift) { angle = (angle / 15).rounded() * 15 }
                    degrees = Geometry.normalizedDegrees(angle.rounded())
                }
                .onEnded { _ in dragging = false; onEnded() }
        )
        .help("Drag to rotate · Shift snaps to 15°")
        .accessibilityElement()
        .accessibilityLabel("Angle")
        .accessibilityValue("\(Int(shown)) degrees")
        .accessibilityAdjustableAction { direction in
            degrees += direction == .increment ? 1 : -1
        }
    }
}

// MARK: - Section header

struct PanelHeader<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                trailing
            }
            if let subtitle {
                Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension PanelHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - Layer bindings

extension EditorController {
    /// A binding to a layer property. Discrete edits each get an undo step; edits made between
    /// `beginGesture` and `endGesture` (sliders, scrubbing) become one step; `coalesce` merges
    /// rapid edits such as color well changes.
    func layerBinding<T>(_ id: String, name: String, coalesce: Bool = false, fallback: T,
                         get: @escaping (Layer) -> T?, set: @escaping (inout Layer, T) -> Void) -> Binding<T> {
        Binding(
            get: { [weak self] in self?.project.layer(id).flatMap(get) ?? fallback },
            set: { [weak self] value in
                self?.updateLayer(id, name, coalesce: coalesce ? "\(name):\(id)" : nil) { set(&$0, value) }
            }
        )
    }
}

/// Slider that groups a drag into a single undo step.
struct GestureSlider: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double? = nil
    var display: String
    var controller: EditorController
    var undoName: String
    /// Runs after a drag that changed the project, once its undo step is registered.
    var onEnd: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(display).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            Group {
                if let step {
                    Slider(value: $value, in: range, step: step) { editing in edit(editing) }
                } else {
                    Slider(value: $value, in: range) { editing in edit(editing) }
                }
            }
            .controlSize(.small)
            .labelsHidden()
            .accessibilityLabel(title)
        }
    }

    private func edit(_ editing: Bool) {
        if editing { controller.beginGesture() } else if controller.endGesture(undoName) { onEnd?() }
    }
}

/// Two stacked sliders joined by a bracket on their right edge, with a link toggle at the bracket's midpoint.
/// The bracket runs from the middle of the top track to the middle of the bottom track and is tinted while
/// linked, faded otherwise. The insets assume a title row plus a small slider, as in `GestureSlider`.
struct LinkedSliders<Top: View, Bottom: View>: View {
    @Binding var linked: Bool
    private let top: Top
    private let bottom: Bottom

    /// Space for the bracket column; anything the bracket, connector and button don't use becomes the gap beside the sliders.
    private let columnWidth: CGFloat = 60

    init(linked: Binding<Bool>, @ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) {
        _linked = linked
        self.top = top()
        self.bottom = bottom()
    }

    var body: some View {
        let line: Color = linked ? .accentColor : .secondary.opacity(0.35)
        VStack(spacing: 2) {
            top
            bottom
        }
        .padding(.trailing, columnWidth)
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                LinkBracket().stroke(line, lineWidth: 1).frame(width: 7)
                Rectangle().fill(line).frame(width: 5, height: 1)
                Toggle(isOn: $linked) {
                    Label("Link gap and outer margin", systemImage: "link")
                }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .help(linked ? "Unlink gap and outer margin" : "Link gap and outer margin")
                .padding(.leading, 4)
            }
            .frame(width: columnWidth, alignment: .trailing)
            .padding(.top, 25)
            .padding(.bottom, 8)
        }
    }
}

/// A `]` shape: top edge, right edge, bottom edge.
private struct LinkBracket: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return p
    }
}
