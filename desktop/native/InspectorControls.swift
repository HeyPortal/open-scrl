import AppKit
import SwiftUI

// MARK: - Helpers & Presets

/// Encodes a model value (`Shadow`, `Gradient`, `TextHighlight`, `Background`) to a JSON object
/// suitable for `JSONSerialization` in outbound commands.
func encodeJSONValue<T: Encodable>(_ value: T) -> Any? {
    guard let data = try? JSONEncoder().encode(value) else { return nil }
    return try? JSONSerialization.jsonObject(with: data)
}

func layerKindSymbol(_ kind: String, shapeKind: ShapeKind = .rect, emptyPhoto: Bool = false) -> String {
    switch kind {
    case "image": emptyPhoto ? "photo.badge.plus" : "photo"
    case "video": "video"
    case "text": "textformat"
    case "shape": shapeKind == .ellipse ? "circle" : "square"
    default: "square.on.square"
    }
}

/// Text that reads well on `hex`.
func contrastingColor(_ hex: String) -> String {
    HexColor.luminance(hex) > 0.6 ? "#111111" : "#ffffff"
}

func hexColorBinding(_ current: String, set: @escaping (String) -> Void) -> Binding<Color> {
    Binding(
        get: { HexColor.color(current) },
        set: { color in
            let next = HexColor.string(from: color)
            if next.lowercased() != current.lowercased() { set(next) }
        }
    )
}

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

/// Color and gradient swatches matching the original Mac app's `Swatches` and `BackgroundPanel`.
enum StudioSwatches {
    static let solids = [
        "#ffffff", "#f5f4f0", "#fde68a", "#fca5a5", "#fb7185", "#a78bfa",
        "#7c5cff", "#60a5fa", "#34d399", "#111827", "#000000",
    ]

    static let gradientPresets: [Gradient] = [
        .twoColor("#fde68a", "#fb7185", angle: 135),
        .twoColor("#a78bfa", "#7c5cff", angle: 135),
        .twoColor("#60a5fa", "#34d399", angle: 135),
        .twoColor("#fca5a5", "#a78bfa", angle: 90),
        .twoColor("#111827", "#7c5cff", angle: 45),
        .twoColor("#f5f4f0", "#cbd5e1", angle: 180),
        Gradient(type: .radial, angle: 0, stops: [
            GradientStop(offset: 0, color: "#fde68a"), GradientStop(offset: 0.5, color: "#fb7185"), GradientStop(offset: 1, color: "#7c5cff"),
        ]),
        Gradient(type: .linear, angle: 160, stops: [
            GradientStop(offset: 0, color: "#0f172a"), GradientStop(offset: 0.55, color: "#1e3a8a"), GradientStop(offset: 1, color: "#7c3aed"),
        ]),
        Gradient(type: .linear, angle: 120, stops: [
            GradientStop(offset: 0, color: "#fef3c7"), GradientStop(offset: 0.5, color: "#fecaca"), GradientStop(offset: 1, color: "#e9d5ff"),
        ]),
        Gradient(type: .radial, angle: 0, stops: [
            GradientStop(offset: 0, color: "#ffffff"), GradientStop(offset: 1, color: "#c7d2fe"),
        ]),
        Gradient(type: .linear, angle: 180, stops: [
            GradientStop(offset: 0, color: "#f97316"), GradientStop(offset: 0.5, color: "#db2777"), GradientStop(offset: 1, color: "#4c1d95"),
        ]),
        Gradient(type: .radial, angle: 0, stops: [
            GradientStop(offset: 0, color: "#34d399"), GradientStop(offset: 0.6, color: "#0e7490"), GradientStop(offset: 1, color: "#0f172a"),
        ]),
    ]

    static func same(_ a: Background?, _ b: Background) -> Bool {
        switch (a, b) {
        case (.solid(let x)?, .solid(let y)): x.lowercased() == y.lowercased()
        case (.gradient(let x)?, .gradient(let y)):
            x.type == y.type && x.angle == y.angle && x.stops.count == y.stops.count
                && zip(x.sortedStops, y.sortedStops).allSatisfy { $0.offset == $1.offset && $0.color.lowercased() == $1.color.lowercased() }
        case (.image(let x)?, .image(let y)): x == y
        case (.transparent?, .transparent): true
        default: false
        }
    }
}

struct StudioFocalPoint: Identifiable, Hashable {
    var label: String
    var x: Double
    var y: Double
    var id: String { label }

    static let all: [StudioFocalPoint] = [
        .init(label: "Top Left", x: -0.5, y: -0.5), .init(label: "Top", x: 0, y: -0.5), .init(label: "Top Right", x: 0.5, y: -0.5),
        .init(label: "Left", x: -0.5, y: 0), .init(label: "Center", x: 0, y: 0), .init(label: "Right", x: 0.5, y: 0),
        .init(label: "Bottom Left", x: -0.5, y: 0.5), .init(label: "Bottom", x: 0, y: 0.5), .init(label: "Bottom Right", x: 0.5, y: 0.5),
    ]
}

let studioShadowPresets: [(name: String, shadow: Shadow)] = [
    ("Soft", Shadow(color: "#000000", opacity: 0.28, blur: 32, offsetX: 0, offsetY: 14)),
    ("Lifted", Shadow(color: "#000000", opacity: 0.38, blur: 70, offsetX: 0, offsetY: 34)),
    ("Hard", Shadow(color: "#000000", opacity: 0.9, blur: 0, offsetX: 10, offsetY: 10)),
    ("Glow", Shadow(color: "#ffffff", opacity: 0.85, blur: 36, offsetX: 0, offsetY: 0)),
]

// MARK: - Live geometry leaf views (only views that observe StudioLiveGeometry)

/// Shows the selected layer's "W × H" caption with a fixed layout footprint so a new size
/// never triggers a Form relayout. Reads only `width` and `height`.
struct LiveDimensionsCaption: View {
    var live: StudioLiveGeometry
    var locked: Bool
    var visible: Bool

    var body: some View {
        let w = Int(live.width.rounded())
        let h = Int(live.height.rounded())
        Text("\(w) × \(h)\(locked ? " · Locked" : "")\(visible ? "" : " · Hidden")")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, minHeight: 15, maxHeight: 15, alignment: .leading)
    }
}

/// Reads a single property from `StudioLiveGeometry` so an update re-evaluates only
/// this fixed-size leaf field and never propagates layout to the inspector Form.
struct LiveNumberField: View {
    var live: StudioLiveGeometry
    var keyPath: KeyPath<StudioLiveGeometry, Double>
    var label: String
    var systemImage: String?
    var range: ClosedRange<Double> = -100_000...100_000
    var step: Double = 1
    var suffix: String?
    var onCommit: (Double) -> Void

    var body: some View {
        StudioNumberField(
            label: label,
            systemImage: systemImage,
            value: live[keyPath: keyPath],
            range: range,
            step: step,
            suffix: suffix,
            onCommit: onCommit
        )
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
    }
}

/// Reads only `live.rotation` with a fixed circular footprint so rotation drags never relayout the Form.
struct LiveAngleDial: View {
    var live: StudioLiveGeometry
    var size: CGFloat = 28
    var onRotate: (Double) -> Void

    var body: some View {
        AngleDial(degrees: Binding(
            get: { live.rotation },
            set: { angle in
                let signed = angle > 180 ? angle - 360 : angle
                if live.rotation != signed { live.rotation = signed }
                onRotate(signed)
            }
        ), size: size)
        .frame(width: size, height: size)
        .fixedSize()
    }
}

// MARK: - Shared Inspector Controls

/// A section for an optional effect: a switch in the header, its controls only while on.
struct EffectSection<Content: View>: View {
    var title: String
    var hint: String
    @Binding var isOn: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        Section {
            if isOn {
                content()
            } else {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                Toggle(title, isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .help(isOn ? "Remove \(title.lowercased())" : "Add \(title.lowercased())")
            }
        }
    }
}

/// Slider that tracks local drag position for smooth thumb feedback while sending continuous
/// updates to Rust (which merges undo steps within its merge window).
struct StudioSlider: View {
    var title: String
    var value: Double
    var range: ClosedRange<Double>
    var step: Double? = nil
    var display: (Double) -> String
    var onChange: (Double) -> Void
    /// Runs after a drag that changed the value.
    var onEnd: (() -> Void)? = nil

    @State private var dragValue: Double?
    @State private var dragging = false

    var body: some View {
        let shown = min(max(dragValue ?? value, range.lowerBound), range.upperBound)
        let text = display(shown)
        let binding = Binding<Double>(
            get: { shown },
            set: { next in
                // Keyboard and accessibility steps don't end a drag, so they show the real value.
                if dragging { dragValue = next }
                onChange(next)
            }
        )
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(text).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            Group {
                if let step {
                    Slider(value: binding, in: range, step: step, onEditingChanged: edit)
                } else {
                    Slider(value: binding, in: range, onEditingChanged: edit)
                }
            }
            .controlSize(.small)
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue(text)
        }
    }

    private func edit(_ editing: Bool) {
        dragging = editing
        guard !editing else { return }
        if dragValue != nil { onEnd?() }
        dragValue = nil
    }
}

struct StudioNumberField: View {
    @Environment(StudioModel.self) private var model
    var label: String
    var systemImage: String?
    var value: Double
    var range: ClosedRange<Double> = -100_000...100_000
    var step: Double = 1
    var suffix: String?
    var fractionDigits: Int = 0
    var onCommit: (Double) -> Void

    @State private var editingText: String?
    @State private var dirty = false
    @State private var scrubStart: Double?
    @State private var scrubValue: Double?
    @State private var hoveringLabel = false
    @FocusState private var focused: Bool

    var body: some View {
        // When not editing, reads `value` directly so 30 Hz live drags take one body pass with no state write.
        let textBinding = Binding<String>(
            get: { editingText ?? format(scrubValue ?? value) },
            set: { next in
                editingText = next
                if focused { dirty = true }
            }
        )

        HStack(spacing: 4) {
            Group {
                if let systemImage { Image(systemName: systemImage).imageScale(.small) } else { Text(label) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(hoveringLabel ? .primary : .secondary)
            .frame(minWidth: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                guard hoveringLabel != inside else { return }
                hoveringLabel = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                if hoveringLabel {
                    hoveringLabel = false
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        if scrubStart == nil {
                            scrubStart = value
                            editingText = nil
                            dirty = false
                            focused = false
                        }
                        let delta = (drag.translation.width / 2).rounded() * step
                        let next = clamp((scrubStart ?? value) + delta, range.lowerBound, range.upperBound)
                        scrubValue = next
                        onCommit(next)
                    }
                    .onEnded { _ in
                        scrubStart = nil
                        scrubValue = nil
                    }
            )
            .help("Drag to adjust \(label)")

            TextField(label, text: textBinding)
                .textFieldStyle(.plain)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .labelsHidden()
                .focused($focused)
                .onSubmit {
                    commit()
                    focused = false
                }
                .onChange(of: focused) { _, isFocused in
                    if isFocused {
                        editingText = format(value)
                        dirty = false
                    } else {
                        commit()
                        // Keys go back to the canvas unless another field took over.
                        DispatchQueue.main.async {
                            if !model.isEditingText { model.focusEditor() }
                        }
                    }
                }
                .onExitCommand {
                    dirty = false
                    editingText = nil
                    focused = false
                }
                .accessibilityLabel(label)

            if let suffix { Text(suffix).font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.6)))
        .accessibilityElement(children: .contain)
    }

    private func format(_ number: Double) -> String {
        number.formatted(.number.grouping(.never).precision(.fractionLength(0...fractionDigits)))
    }

    private func commit() {
        defer { editingText = nil }
        guard dirty, let raw = editingText else { return }
        dirty = false
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(trimmed) ?? (try? Double(trimmed, format: .number)), parsed.isFinite {
            let clamped = clamp(parsed, range.lowerBound, range.upperBound)
            if abs(clamped - value) > 1e-6 { onCommit(clamped) }
        }
    }
}

struct AngleDial: View {
    @Binding var degrees: Double
    var size: CGFloat = 28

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
                    let c = CGPoint(x: size / 2, y: size / 2)
                    var angle = atan2(drag.location.y - c.y, drag.location.x - c.x) * 180 / .pi + 90
                    if NSEvent.modifierFlags.contains(.shift) { angle = (angle / 15).rounded() * 15 }
                    degrees = Geometry.normalizedDegrees(angle.rounded())
                }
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

// MARK: - Masks, Focal Point, Gradients & Swatches

/// A photo mask outline as a SwiftUI shape, using the renderer's geometry.
struct MaskShape: Shape {
    var mask: ImageMask
    var cornerRadius: Double = 0

    func path(in rect: CGRect) -> Path {
        Path(MaskGeometry.path(mask, size: rect.size, cornerRadius: cornerRadius)).offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

struct MaskPicker: View {
    var selection: ImageMask
    var select: (ImageMask) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ImageMask.allCases, id: \.self) { mask in
                let active = mask == selection
                Button { select(mask) } label: {
                    MaskShape(mask: mask, cornerRadius: mask == .rect ? 3 : 1)
                        .fill(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(width: 18, height: 18)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.5))))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(MaskGeometry.displayName(mask))
                .accessibilityLabel(MaskGeometry.displayName(mask))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

struct FocalPointGrid: View {
    var x: Double
    var y: Double
    var select: (StudioFocalPoint) -> Void

    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { col in
                        let point = StudioFocalPoint.all[row * 3 + col]
                        let active = abs(point.x - x) < 0.01 && abs(point.y - y) < 0.01
                        Button { select(point) } label: {
                            Circle().frame(width: 6, height: 6)
                                .foregroundStyle(active ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                                .frame(width: 22, height: 22)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary.opacity(0.5))))
                        }
                        .buttonStyle(.plain)
                        .help(point.label)
                        .accessibilityLabel(point.label)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// Edits a gradient: drag stops along the bar, click the bar to add one, pick a stop to change its
/// color. Linear gradients also get an angle.
struct GradientEditor: View {
    var gradient: Gradient
    var linearOnly = false
    var update: (Gradient) -> Void
    @State private var selected = 0
    @State private var dragging: Int?

    var body: some View {
        let stops = gradient.stops
        let index = min(selected, max(0, stops.count - 1))
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Gradient(type: .linear, angle: 90, stops: stops).shapeStyle)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            let offset = (clamp(location.x / max(1, width), 0, 1) * 100).rounded() / 100
                            update(Gradient(type: gradient.type, angle: gradient.angle, stops: stops + [GradientStop(offset: offset, color: color(at: offset))]))
                            selected = stops.count
                        }
                        .help("Click to add a color stop")
                    ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                        Circle()
                            .fill(HexColor.color(stop.color))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                            .overlay(Circle().strokeBorder(.tint, lineWidth: 2).padding(-3).opacity(i == index ? 1 : 0))
                            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                            .position(x: stop.offset * width, y: geo.size.height / 2)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { drag in
                                        if dragging == nil { dragging = i; selected = i }
                                        let offset = (clamp(drag.location.x / max(1, width), 0, 1) * 100).rounded() / 100
                                        var next = stops
                                        next[i].offset = offset
                                        update(Gradient(type: gradient.type, angle: gradient.angle, stops: next))
                                    }
                                    .onEnded { _ in dragging = nil }
                            )
                            .accessibilityLabel("Color stop at \(Int((stop.offset * 100).rounded()))%")
                    }
                }
            }
            .frame(height: 24)
            .padding(.horizontal, 8)

            if stops.indices.contains(index) {
                HStack(spacing: 8) {
                    ColorPicker("Stop Color", selection: hexColorBinding(stops[index].color) { hex in
                        var next = stops
                        next[index].color = hex
                        update(Gradient(type: gradient.type, angle: gradient.angle, stops: next))
                    }, supportsOpacity: true)
                    .labelsHidden()
                    StudioNumberField(label: "Position", systemImage: "arrow.left.and.right", value: stops[index].offset * 100,
                                      range: 0...100, suffix: "%") { v in
                        var next = stops
                        next[index].offset = clamp(v, 0, 100) / 100
                        update(Gradient(type: gradient.type, angle: gradient.angle, stops: next))
                    }
                    Button {
                        update(Gradient(type: gradient.type, angle: gradient.angle, stops: stops.enumerated().filter { $0.offset != index }.map(\.element)))
                        selected = max(0, index - 1)
                    } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .disabled(stops.count <= 2)
                        .help("Remove Color Stop")
                        .accessibilityLabel("Remove Color Stop")
                }
            }

            HStack(spacing: 8) {
                Picker("Type", selection: Binding(
                    get: { gradient.type },
                    set: { update(Gradient(type: $0, angle: gradient.angle, stops: stops)) }
                )) {
                    Text("Linear").tag(Gradient.Kind.linear)
                    Text("Radial").tag(Gradient.Kind.radial)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(linearOnly)
                if gradient.type == .linear {
                    StudioNumberField(label: "Angle", systemImage: "angle", value: gradient.angle,
                                      range: -360...720, suffix: "°") { angle in
                        update(Gradient(type: .linear, angle: Geometry.normalizedDegrees(angle), stops: stops))
                    }
                    AngleDial(degrees: Binding(
                        get: { gradient.angle },
                        set: { update(Gradient(type: .linear, angle: $0, stops: stops)) }
                    ), size: 24)
                }
            }
        }
    }

    private func color(at offset: Double) -> String {
        let sorted = gradient.sortedStops
        guard let first = sorted.first, let last = sorted.last else { return "#ffffff" }
        if offset <= first.offset { return first.color }
        for (a, b) in zip(sorted, sorted.dropFirst()) where offset <= b.offset {
            let t = (offset - a.offset) / max(0.0001, b.offset - a.offset)
            guard let x = HexColor.components(a.color), let y = HexColor.components(b.color) else { return a.color }
            func h(_ u: Double, _ v: Double) -> Int { Int(((u + (v - u) * t) * 255).rounded()) }
            return String(format: "#%02x%02x%02x", h(x.r, y.r), h(x.g, y.g), h(x.b, y.b))
        }
        return last.color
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
