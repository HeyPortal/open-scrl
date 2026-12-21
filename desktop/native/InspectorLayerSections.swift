import SwiftUI

// MARK: - Photo & Video

struct PhotoInspectorSections: View {
    @Environment(StudioModel.self) private var model
    var layer: StudioState.LayerInfo
    var send: (String, [String: Any]) -> Void
    var setField: (String, String, Double) -> Void
    var setStyle: (String, [String: Any]) -> Void

    @State private var swapTargetID = ""

    var body: some View {
        let id = layer.id
        let locked = layer.locked
        let props = layer.imageProperties
        let radiusMax = max(1, min(layer.width, layer.height) / (props.mask == .rect ? 2 : 4))

        Section(layer.kind == "video" ? "Video" : "Photo") {
            if !layer.isEmptyImageSlot {
                // The file, not the layer: replacing a photo keeps the layer's name.
                let media = model.media(for: layer)
                let isVideoClip = model.canTrim(layer)
                HStack(spacing: 10) {
                    MediaThumbView(path: layer.path, video: layer.kind == "video", photo: media?.photo, at: model.clipStart(for: layer))
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media?.name ?? layer.name).lineLimit(1).truncationMode(.middle)
                        Text(media?.storage == "missing" ? "Original not found" : layer.path.isEmpty ? "Loading from Photos…" : layer.kind == "video" ? "Video" : "Photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                let isCropping = model.state.cropping == id
                HStack {
                    Button(isCropping ? "Done Cropping" : "Adjust Crop") {
                        send(isCropping ? "endCrop" : "crop", ["layer": id])
                    }
                    .disabled(layer.path.isEmpty)
                }
                .controlSize(.small)
                if isVideoClip {
                    LabeledContent("Clip") { Text(clipSummary(props.trim, duration: media?.duration ?? 0)).monospacedDigit() }
                    HStack {
                        Button("Trim Video…") { send("beginTrim", ["layer": id]) }
                        if props.trim != nil { Button("Use Full Video") { send("trim", ["layer": id, "trim": NSNull()]) } }
                    }
                    .controlSize(.small)
                }
            } else {
                Label("This slot is empty. Click a photo in Media or drop a file on the slot to fill it.", systemImage: "photo.badge.plus")
                    .font(.callout)
                    .foregroundStyle(.tint)
            }

            Group {
                StudioSlider(
                    title: "Crop Zoom",
                    value: layer.crop,
                    range: 1...max(4, layer.crop),
                    display: { String(format: "%.2f×", $0) },
                    onChange: { setField(id, "crop", $0) }
                )

                HStack(spacing: 12) {
                    StudioSlider(
                        title: "Horizontal",
                        value: layer.cropX,
                        range: -0.5...0.5,
                        display: { "\(Int(($0 * 100).rounded()))%" },
                        onChange: { setField(id, "cropX", $0) }
                    )
                    StudioSlider(
                        title: "Vertical",
                        value: layer.cropY,
                        range: -0.5...0.5,
                        display: { "\(Int(($0 * 100).rounded()))%" },
                        onChange: { setField(id, "cropY", $0) }
                    )
                }

                HStack(alignment: .top, spacing: 12) {
                    FocalPointGrid(x: layer.cropX, y: layer.cropY) { point in
                        setField(id, "cropX", point.x)
                        setField(id, "cropY", point.y)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Focal Point").font(.callout).foregroundStyle(.secondary)
                        Text(StudioFocalPoint.all.first { abs($0.x - layer.cropX) < 0.01 && abs($0.y - layer.cropY) < 0.01 }?.label ?? "Custom")
                        Text("Keeps this part of the photo in view when cropping.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(locked)
        }

        Section {
            MaskPicker(selection: props.mask) { mask in
                setStyle(id, ["mask": mask.rawValue])
            }
            if MaskGeometry.usesCornerRadius(props.mask) {
                StudioSlider(
                    title: "Corner Radius",
                    value: min(props.cornerRadius, radiusMax),
                    range: 0...radiusMax,
                    display: { "\(Int($0.rounded())) px" },
                    onChange: { setStyle(id, ["cornerRadius": $0]) }
                )
            }
        } header: {
            HStack {
                Text("Shape")
                Spacer()
                Button("Reset Photo", systemImage: "arrow.counterclockwise") {
                    setStyle(id, ["mask": ImageMask.rect.rawValue, "cornerRadius": 0.0])
                    setField(id, "crop", 1)
                    setField(id, "cropX", 0)
                    setField(id, "cropY", 0)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .labelStyle(.titleAndIcon)
                .help("Reset photo shape and crop")
                .disabled(locked)
            }
        }
        .disabled(locked)

        if !layer.isEmptyImageSlot, layer.visible, layer.style?.groupKind != .blend {
            let sourceAsset = layer.style?.image?.assetID
            let targets = model.layers.filter { other in
                other.id != id
                    && other.visible
                    && other.isMedia
                    && other.style?.groupKind != .blend
                    && other.style?.image?.assetID != sourceAsset
            }
            if !targets.isEmpty {
                let target = targets.first { $0.id == swapTargetID }
                Section("Move or Swap") {
                    Picker("Other Frame", selection: Binding(get: { target?.id ?? "" }, set: { swapTargetID = $0 })) {
                        Text("Choose a Frame…").tag("")
                        ForEach(targets) { other in
                            Text("Slide \(other.slide + 1) · \(other.name)\(other.isEmptyImageSlot ? " (empty)" : "")")
                                .tag(other.id)
                        }
                    }
                    Button(target?.isEmptyImageSlot == true ? "Move Photo" : "Swap Photos",
                           systemImage: target?.isEmptyImageSlot == true ? "arrow.right" : "arrow.left.arrow.right") {
                        if let target {
                            send("swapPhotos", ["source": id, "target": target.id])
                            swapTargetID = ""
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(target == nil)
                    Text(target?.isEmptyImageSlot == true
                         ? "The photo moves to the empty frame; this one becomes empty."
                         : "Pick another frame to trade photos with, even on a different slide.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        EffectSection(title: "Border", hint: "A frame inside the photo’s outline.", isOn: Binding(
            get: { props.strokeWidth > 0 },
            set: { on in
                let width = max(4, (min(layer.width, layer.height) * 0.02).rounded())
                setStyle(id, ["strokeWidth": on ? width : 0.0])
            }
        )) {
            ColorPicker("Color", selection: hexColorBinding(props.stroke) { hex in
                setStyle(id, ["stroke": hex])
            }, supportsOpacity: false)
            StudioSlider(
                title: "Width",
                value: props.strokeWidth,
                range: 1...max(40, (min(layer.width, layer.height) * 0.1).rounded()),
                display: { "\(Int($0.rounded())) px" },
                onChange: { setStyle(id, ["strokeWidth": max(1, $0.rounded())]) }
            )
        }
        .disabled(locked)

        if !layer.isEmptyImageSlot { SeamBlendSections(layer: layer, send: send) }
    }

    private func clipSummary(_ trim: VideoTrim?, duration: Double) -> String {
        let range = ClipRange(trim, duration: duration)
        guard trim != nil else { return "Full video, \(ClipRange.format(range.length))" }
        return "\(ClipRange.format(range.start)) – \(ClipRange.format(range.end)) (\(ClipRange.format(range.length)))"
    }
}

// MARK: - Text

struct TextInspectorSections: View {
    @Environment(StudioModel.self) private var model
    var layer: StudioState.LayerInfo
    var setStyle: (String, [String: Any]) -> Void

    @State private var textDraft = ""
    @FocusState private var textFocused: Bool

    var body: some View {
        let id = layer.id
        let locked = layer.locked
        let props = layer.textProperties
        let gradient = props.fillGradient.flatMap { $0.stops.count >= 2 ? $0 : nil }
        let highlight = props.highlight

        Section("Text") {
            TextField("Text", text: $textDraft, axis: .vertical)
                .lineLimit(2...8)
                .labelsHidden()
                .focused($textFocused)
                .onAppear { textDraft = props.text }
                .onChange(of: props.text) { _, next in
                    if !textFocused { textDraft = next }
                }
                .onChange(of: textDraft) { _, next in
                    if textFocused, next != props.text {
                        setStyle(id, ["text": next])
                    }
                }
                .onChange(of: textFocused) { _, focused in
                    if !focused {
                        DispatchQueue.main.async {
                            if !model.isEditingText { model.focusEditor() }
                        }
                    }
                }
                .onExitCommand { textFocused = false }
                .disabled(locked)
        }

        Section("Typography") {
            LabeledContent("Font") {
                Menu {
                    Section("Suggested") {
                        ForEach(FontCatalog.suggested, id: \.self) { family in
                            Button { setStyle(id, ["fontFamily": family]) } label: {
                                if family == props.fontFamily {
                                    Label(FontCatalog.displayName(family), systemImage: "checkmark")
                                } else {
                                    Text(FontCatalog.displayName(family))
                                }
                            }
                        }
                    }
                    Menu("All Fonts") {
                        ForEach(FontCatalog.installedFamilies, id: \.self) { family in
                            Button(family) { setStyle(id, ["fontFamily": family]) }
                        }
                    }
                } label: {
                    Text(FontCatalog.displayName(props.fontFamily)).lineLimit(1)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            let nearestWeight = FontCatalog.weights.min { abs($0.value - props.fontWeight) < abs($1.value - props.fontWeight) }?.value ?? 400
            Picker("Weight", selection: Binding(
                get: { nearestWeight },
                set: { setStyle(id, ["fontWeight": $0]) }
            )) {
                ForEach(FontCatalog.weights, id: \.value) { weight in
                    Text(weight.name).tag(weight.value)
                }
            }

            LabeledContent(props.autoFit ? "Largest Size" : "Size") {
                HStack(spacing: 6) {
                    StudioNumberField(
                        label: "Size",
                        systemImage: "textformat.size",
                        value: props.fontSize,
                        range: 4...1000,
                        suffix: "px"
                    ) { size in
                        setStyle(id, ["fontSize": size])
                    }
                    .frame(width: 96)

                    Stepper(
                        "Size",
                        value: Binding(
                            get: { props.fontSize },
                            set: { setStyle(id, ["fontSize": clamp($0, 4, 1000)]) }
                        ),
                        in: 4...1000,
                        step: 2
                    )
                    .labelsHidden()
                }
            }

            HStack {
                Picker("Alignment", selection: Binding(
                    get: { props.align },
                    set: { setStyle(id, ["align": $0.rawValue]) }
                )) {
                    Image(systemName: "text.alignleft")
                        .help("Align Left")
                        .accessibilityLabel("Align Left")
                        .tag(TextAlignment.left)
                    Image(systemName: "text.aligncenter")
                        .help("Center")
                        .accessibilityLabel("Center")
                        .tag(TextAlignment.center)
                    Image(systemName: "text.alignright")
                        .help("Align Right")
                        .accessibilityLabel("Align Right")
                        .tag(TextAlignment.right)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Toggle(isOn: Binding(
                    get: { props.italic },
                    set: { setStyle(id, ["italic": $0]) }
                )) {
                    Image(systemName: "italic")
                }
                .toggleStyle(.button)
                .help("Italic")
                .accessibilityLabel("Italic")
            }

            let box = model.state.textBox ?? (props.autoFit ? "shrink" : "fixed")
            Picker(selection: Binding(get: { box }, set: { model.send("textBox", ["value": $0]) })) {
                Text("Fits Text").tag("auto")
                Text("Fixed Width").tag("fixed")
                Text("Shrinks Text").tag("shrink")
            } label: {
                Text("Box")
                Text(box == "auto" ? "The box grows with its text."
                    : box == "shrink" ? "Text gets smaller to stay inside its box." : "Text wraps at the sides of the box.")
            }
        }
        .disabled(locked)

        Section {
            if let gradient {
                GradientEditor(gradient: gradient) { next in
                    if let encoded = encodeJSONValue(next) {
                        setStyle(id, ["fillGradient": encoded])
                    }
                }
            } else {
                ColorPicker("Color", selection: hexColorBinding(props.fill) { hex in
                    setStyle(id, ["fill": hex])
                })
            }
        } header: {
            HStack {
                Text("Fill")
                Spacer()
                Picker("Fill", selection: Binding(
                    get: { gradient != nil },
                    set: { useGradient in
                        if useGradient {
                            let initial = Gradient.twoColor(String(props.fill.prefix(7)), "#7c5cff", angle: 90)
                            if let encoded = encodeJSONValue(initial) {
                                setStyle(id, ["fillGradient": encoded])
                            }
                        } else {
                            setStyle(id, ["fillGradient": NSNull()])
                        }
                    }
                )) {
                    Text("Solid").tag(false)
                    Text("Gradient").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .disabled(locked)
            }
        }
        .disabled(locked)

        Section("Spacing") {
            StudioSlider(
                title: "Line Height",
                value: props.lineHeight,
                range: 0.8...2.5,
                display: { String(format: "%.2f", $0) },
                onChange: { setStyle(id, ["lineHeight": ($0 * 100).rounded() / 100]) }
            )
            StudioSlider(
                title: "Letter Spacing",
                value: props.letterSpacing,
                range: -10...50,
                display: { "\(Int($0.rounded()))" },
                onChange: { setStyle(id, ["letterSpacing": $0.rounded()]) }
            )
        }
        .disabled(locked)

        EffectSection(title: "Outline", hint: "A stroke around every letter. Great on busy photos.", isOn: Binding(
            get: { props.strokeWidth > 0 },
            set: { on in
                if on {
                    var values: [String: Any] = ["strokeWidth": max(2, (props.fontSize * 0.05).rounded())]
                    if props.stroke.lowercased() == props.fill.lowercased() || HexColor.isTransparent(props.stroke) {
                        values["stroke"] = contrastingColor(props.fill)
                    }
                    setStyle(id, values)
                } else {
                    setStyle(id, ["strokeWidth": 0.0])
                }
            }
        )) {
            ColorPicker("Color", selection: hexColorBinding(props.stroke) { hex in
                setStyle(id, ["stroke": hex])
            }, supportsOpacity: false)
            StudioSlider(
                title: "Width",
                value: props.strokeWidth,
                range: 1...max(24, (props.fontSize * 0.25).rounded()),
                display: { "\(Int($0.rounded())) px" },
                onChange: { setStyle(id, ["strokeWidth": max(1, $0.rounded())]) }
            )
        }
        .disabled(locked)

        EffectSection(title: "Highlight", hint: "A colored box behind the text, around each line or the whole block.", isOn: Binding(
            get: { highlight != nil },
            set: { on in
                if on {
                    let initial = TextHighlight(
                        style: .lines,
                        color: contrastingColor(props.fill),
                        padding: (props.fontSize * 0.25).rounded(),
                        radius: (props.fontSize * 0.16).rounded()
                    )
                    if let encoded = encodeJSONValue(initial) {
                        setStyle(id, ["highlight": encoded])
                    }
                } else {
                    setStyle(id, ["highlight": NSNull()])
                }
            }
        )) {
            if let highlight {
                Picker("Style", selection: Binding(
                    get: { highlight.style },
                    set: { style in
                        var next = highlight
                        next.style = style
                        if let encoded = encodeJSONValue(next) { setStyle(id, ["highlight": encoded]) }
                    }
                )) {
                    Text("Each Line").tag(TextHighlight.Style.lines)
                    Text("One Box").tag(TextHighlight.Style.box)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                ColorPicker("Color", selection: hexColorBinding(highlight.color) { hex in
                    var next = highlight
                    next.color = hex
                    if let encoded = encodeJSONValue(next) { setStyle(id, ["highlight": encoded]) }
                }, supportsOpacity: true)

                HStack(spacing: 12) {
                    StudioSlider(
                        title: "Padding",
                        value: highlight.padding,
                        range: 0...max(60, (props.fontSize * 0.8).rounded()),
                        display: { "\(Int($0.rounded())) px" },
                        onChange: { v in
                            var next = highlight
                            next.padding = v
                            if let encoded = encodeJSONValue(next) { setStyle(id, ["highlight": encoded]) }
                        }
                    )
                    StudioSlider(
                        title: "Corners",
                        value: highlight.radius,
                        range: 0...max(60, (props.fontSize * 0.6).rounded()),
                        display: { "\(Int($0.rounded())) px" },
                        onChange: { v in
                            var next = highlight
                            next.radius = v
                            if let encoded = encodeJSONValue(next) { setStyle(id, ["highlight": encoded]) }
                        }
                    )
                }
            }
        }
        .disabled(locked)
    }
}

// MARK: - Shape

struct ShapeInspectorSection: View {
    var layer: StudioState.LayerInfo
    var setStyle: (String, [String: Any]) -> Void

    var body: some View {
        let id = layer.id
        let locked = layer.locked
        let props = layer.shapeProperties

        Section(props.shape == .ellipse ? "Ellipse" : "Rectangle") {
            ColorPicker("Fill", selection: hexColorBinding(props.fill) { hex in
                setStyle(id, ["fill": hex])
            })

            LabeledContent("Stroke") {
                HStack(spacing: 8) {
                    StudioNumberField(label: "W", value: props.strokeWidth, range: 0...200, suffix: "px") { v in
                        var values: [String: Any] = ["strokeWidth": max(0, v)]
                        if v > 0, HexColor.isTransparent(props.stroke) { values["stroke"] = "#111111" }
                        setStyle(id, values)
                    }
                    .frame(width: 84)

                    let displayedStroke = HexColor.isTransparent(props.stroke) ? "#000000" : props.stroke
                    ColorPicker("Stroke Color", selection: Binding(
                        get: { HexColor.color(displayedStroke) },
                        set: { color in
                            let hex = HexColor.string(from: color)
                            if hex.lowercased() != props.stroke.lowercased() || props.strokeWidth == 0 {
                                var values: [String: Any] = ["stroke": hex]
                                if props.strokeWidth == 0 { values["strokeWidth"] = 4.0 }
                                setStyle(id, values)
                            }
                        }
                    ))
                    .labelsHidden()
                }
            }

            if props.shape == .rect {
                let radiusMax = max(1, min(layer.width, layer.height) / 2)
                StudioSlider(
                    title: "Corner Radius",
                    value: min(props.cornerRadius, radiusMax),
                    range: 0...radiusMax,
                    display: { "\(Int($0.rounded())) px" },
                    onChange: { setStyle(id, ["cornerRadius": $0]) }
                )
            }
        }
        .disabled(locked)
    }
}

// MARK: - Shadow

struct ShadowInspectorSection: View {
    var layer: StudioState.LayerInfo
    var setStyle: (String, [String: Any]) -> Void

    var body: some View {
        let id = layer.id
        let shadow = layer.shadow

        EffectSection(title: "Shadow", hint: "A drop shadow that follows the layer’s outline.", isOn: Binding(
            get: { shadow != nil },
            set: { on in
                if on {
                    if let encoded = encodeJSONValue(studioShadowPresets[0].shadow) {
                        setStyle(id, ["shadow": encoded])
                    }
                } else {
                    setStyle(id, ["shadow": NSNull()])
                }
            }
        )) {
            if let shadow {
                Picker("Style", selection: Binding(
                    get: { studioShadowPresets.firstIndex { $0.shadow == shadow } ?? -1 },
                    set: { i in
                        if studioShadowPresets.indices.contains(i),
                           let encoded = encodeJSONValue(studioShadowPresets[i].shadow) {
                            setStyle(id, ["shadow": encoded])
                        }
                    }
                )) {
                    ForEach(studioShadowPresets.indices, id: \.self) { i in
                        Text(studioShadowPresets[i].name).tag(i)
                    }
                    if !studioShadowPresets.contains(where: { $0.shadow == shadow }) {
                        Text("Custom").tag(-1)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                ColorPicker("Color", selection: hexColorBinding(shadow.color) { hex in
                    var next = shadow
                    next.color = hex
                    if let encoded = encodeJSONValue(next) { setStyle(id, ["shadow": encoded]) }
                }, supportsOpacity: false)

                StudioSlider(
                    title: "Opacity",
                    value: shadow.opacity,
                    range: 0...1,
                    display: { "\(Int(($0 * 100).rounded()))%" },
                    onChange: { v in
                        var next = shadow
                        next.opacity = v
                        if let encoded = encodeJSONValue(next) { setStyle(id, ["shadow": encoded]) }
                    }
                )

                StudioSlider(
                    title: "Blur",
                    value: shadow.blur,
                    range: 0...160,
                    display: { "\(Int($0.rounded())) px" },
                    onChange: { v in
                        var next = shadow
                        next.blur = v
                        if let encoded = encodeJSONValue(next) { setStyle(id, ["shadow": encoded]) }
                    }
                )

                HStack(spacing: 8) {
                    StudioNumberField(label: "X", value: shadow.offsetX, suffix: "px") { v in
                        var next = shadow
                        next.offsetX = v
                        if let encoded = encodeJSONValue(next) { setStyle(id, ["shadow": encoded]) }
                    }
                    StudioNumberField(label: "Y", value: shadow.offsetY, suffix: "px") { v in
                        var next = shadow
                        next.offsetY = v
                        if let encoded = encodeJSONValue(next) { setStyle(id, ["shadow": encoded]) }
                    }
                }
            }
        }
        .disabled(layer.locked)
    }
}

// MARK: - Position & Size

struct PositionInspectorSection: View {
    @Environment(StudioModel.self) private var model
    var layer: StudioState.LayerInfo
    var setField: (String, String, Double) -> Void
    @State private var keepRatio = false

    var body: some View {
        let id = layer.id
        let locked = layer.locked
        let live = model.live
        // Text boxes fit their height to the text unless Shrink to Fit is enabled.
        let isAutoHeightText = layer.kind == "text" && !layer.textProperties.autoFit

        Section {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    LiveNumberField(live: live, keyPath: \.x, label: "X") { setField(id, "x", $0) }
                    LiveNumberField(live: live, keyPath: \.y, label: "Y") { setField(id, "y", $0) }
                    Color.clear.frame(width: 18, height: 1)
                }
                GridRow {
                    LiveNumberField(live: live, keyPath: \.width, label: "W", range: 1...100_000) { next in
                        let value = max(1, next)
                        let ratio = max(1, live.width) / max(1, live.height)
                        setField(id, "width", value)
                        if keepRatio && !isAutoHeightText {
                            setField(id, "height", max(1, value / ratio))
                        }
                    }
                    LiveNumberField(live: live, keyPath: \.height, label: "H", range: 1...100_000) { next in
                        let value = max(1, next)
                        let ratio = max(1, live.width) / max(1, live.height)
                        setField(id, "height", value)
                        if keepRatio {
                            setField(id, "width", max(1, value * ratio))
                        }
                    }
                    .disabled(isAutoHeightText)
                    .help(isAutoHeightText ? "Text boxes size their height to fit the text" : "")

                    Button { keepRatio.toggle() } label: {
                        Image(systemName: "link")
                            .foregroundStyle(keepRatio ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    }
                    .buttonStyle(.borderless)
                    .help(keepRatio ? "Proportions locked" : "Lock proportions")
                    .accessibilityLabel(keepRatio ? "Proportions locked" : "Lock proportions")
                    .disabled(isAutoHeightText)
                }
            }
            .disabled(locked)

            HStack(spacing: 10) {
                LiveNumberField(
                    live: live,
                    keyPath: \.rotation,
                    label: "Rotation",
                    systemImage: "rotate.right",
                    range: -360...360,
                    suffix: "°"
                ) { setField(id, "rotation", $0) }

                LiveAngleDial(live: live) { setField(id, "rotation", $0) }
            }
            .disabled(locked)

            StudioSlider(
                title: "Opacity",
                value: layer.opacity,
                range: 0...1,
                display: { "\(Int(($0 * 100).rounded()))%" },
                onChange: { setField(id, "opacity", $0) }
            )
        } header: {
            HStack {
                Text("Position & Size")
                if locked {
                    Spacer()
                    Label("Locked", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Arrange

struct ArrangeInspectorSection: View {
    var layer: StudioState.LayerInfo
    var index: Int
    var count: Int
    var send: (String, [String: Any]) -> Void

    var body: some View {
        let id = layer.id
        let canBack = index > 0
        let canFront = index + 1 < count

        Section {
            ControlGroup {
                Button { send("order", ["layer": id, "value": "back"]) } label: {
                    Label("Send to Back", systemImage: "square.3.layers.3d.bottom.filled")
                }
                .disabled(!canBack)
                .help("Send to Back (⌥⌘[)")

                Button { send("order", ["layer": id, "value": "backward"]) } label: {
                    Label("Send Backward", systemImage: "square.2.layers.3d.bottom.filled")
                }
                .disabled(!canBack)
                .help("Send Backward (⌘[)")

                Button { send("order", ["layer": id, "value": "forward"]) } label: {
                    Label("Bring Forward", systemImage: "square.2.layers.3d.top.filled")
                }
                .disabled(!canFront)
                .help("Bring Forward (⌘])")

                Button { send("order", ["layer": id, "value": "front"]) } label: {
                    Label("Bring to Front", systemImage: "square.3.layers.3d.top.filled")
                }
                .disabled(!canFront)
                .help("Bring to Front (⌥⌘])")
            }
            .labelStyle(.iconOnly)

            ControlGroup {
                Button { send("align", ["value": "left"]) } label: {
                    Label("Align Left", systemImage: "align.horizontal.left")
                }
                .help("Align to slide left")

                Button { send("align", ["value": "center"]) } label: {
                    Label("Center Horizontally", systemImage: "align.horizontal.center")
                }
                .help("Center horizontally on slide")

                Button { send("align", ["value": "right"]) } label: {
                    Label("Align Right", systemImage: "align.horizontal.right")
                }
                .help("Align to slide right")

                Button { send("align", ["value": "top"]) } label: {
                    Label("Align Top", systemImage: "align.vertical.top")
                }
                .help("Align to slide top")

                Button { send("align", ["value": "middle"]) } label: {
                    Label("Center Vertically", systemImage: "align.vertical.center")
                }
                .help("Center vertically on slide")

                Button { send("align", ["value": "bottom"]) } label: {
                    Label("Align Bottom", systemImage: "align.vertical.bottom")
                }
                .help("Align to slide bottom")
            }
            .labelStyle(.iconOnly)
            .disabled(layer.locked)
        } header: {
            HStack {
                Text("Arrange")
                Spacer()
                Text("\(index + 1) of \(count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}
