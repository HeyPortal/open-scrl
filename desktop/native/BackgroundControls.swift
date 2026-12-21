import SwiftUI

/// A slide's background: a color, a gradient, a photo or nothing. The sidebar's Background panel
/// and the slide inspector both show these controls.
struct BackgroundControls: View {
    var model: StudioModel
    var slide: StudioState.SlideInfo?
    /// The sidebar has room for previews and for what the inspector leaves out.
    var full = false

    @State private var mode: Mode = .color
    /// The last background of each kind, so switching back and forth doesn't lose edits.
    @State private var memory: [Mode: Background] = [:]
    @State private var photoColors: PhotoColors?
    @AppStorage("backgroundPalette") private var palette = Palette.studio.rawValue

    private enum Mode: String, CaseIterable, Identifiable {
        case color = "Color", gradient = "Gradient", photo = "Photo", none = "None"
        var id: Self { self }

        init(_ background: Background) {
            switch background {
            case .solid: self = .color
            case .gradient: self = .gradient
            case .image: self = .photo
            case .transparent: self = .none
            }
        }
    }

    private enum Palette: String, CaseIterable {
        case studio = "Studio", paper = "Paper", dark = "Dark", film = "Warm Film", cool = "Cool"

        var colors: [String] {
            switch self {
            case .studio: StudioSwatches.solids
            case .paper: ["#faf8f5", "#f3efe7", "#e8e0d5", "#d6cbb8", "#a89984", "#292524"]
            case .dark: ["#09090b", "#18181b", "#1c1917", "#111827", "#0f172a", "#1e1b4b"]
            case .film: ["#fff7ed", "#fed7aa", "#fb923c", "#c2410c", "#7c2d12", "#2a120a"]
            case .cool: ["#f0f9ff", "#e0e7ff", "#93c5fd", "#1d4ed8", "#0f2942", "#082f49"]
            }
        }
    }

    private static let moreGradients: [Gradient] = [
        Gradient(type: .linear, angle: 160, stops: [
            GradientStop(offset: 0, color: "#09090b"), GradientStop(offset: 0.6, color: "#18181b"), GradientStop(offset: 1, color: "#3f3f46"),
        ]),
        Gradient(type: .linear, angle: 135, stops: [
            GradientStop(offset: 0, color: "#faf8f5"), GradientStop(offset: 0.55, color: "#efe7da"), GradientStop(offset: 1, color: "#dfd3c3"),
        ]),
        Gradient(type: .linear, angle: 145, stops: [
            GradientStop(offset: 0, color: "#1e1b4b"), GradientStop(offset: 0.5, color: "#4c1d95"), GradientStop(offset: 1, color: "#be185d"),
        ]),
        Gradient(type: .linear, angle: 165, stops: [
            GradientStop(offset: 0, color: "#052e16"), GradientStop(offset: 0.55, color: "#115e59"), GradientStop(offset: 1, color: "#0f172a"),
        ]),
    ]

    private let solidColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)
    private let quarters = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    private var current: Background { slide?.background ?? .white }
    private var count: Int { model.slides.count }

    /// Photos on this slide, topmost first. A selected photo comes before the others.
    private var slidePhotos: [StudioState.LayerInfo] {
        let photos = model.activeLayers.filter { $0.isMedia && !$0.path.isEmpty && $0.visible }
        let selected = photos.filter { model.state.selection.contains($0.id) }
        return selected + photos.filter { !model.state.selection.contains($0.id) }
    }
    private func still(_ layer: StudioState.LayerInfo) -> String? {
        if let id = layer.style?.image?.assetID { return model.media.contains { $0.id == id && !$0.video } ? id : nil }
        return model.media.first { !$0.video && $0.path == layer.path }?.id
    }

    var body: some View {
        let photos = slidePhotos
        let source = photos.first

        Picker("Background Type", selection: Binding(get: { mode }, set: { choose($0) })) {
            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(full ? .regular : .small)
        .onAppear { sync(current) }
        .onChange(of: slide?.id) { _, _ in sync(current) }
        .onChange(of: current) { _, next in sync(next) }
        .task(id: source?.path) {
            guard let source else { return photoColors = nil }
            // The last photo's colors stay until these are ready, because clearing them lays out the panel
            // twice. Waiting skips the photos of slides that are only passed on the way to another.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let colors = await PhotoColors.of(source.path, video: source.kind == "video")
            if !Task.isCancelled { photoColors = colors }
        }

        Group {
            switch mode {
            case .color: colorControls
            case .gradient: gradientControls
            case .photo: photoControls(photos.compactMap(still))
            case .none: noneControls
            }
        }
        // A slider held while the slide changes lets go, instead of changing the next slide. Colors have
        // no sliders, and building them again for every slide is slow.
        .id(mode == .gradient || mode == .photo ? slide?.id : nil)

        if count > 1, model.state.continued == nil { applyMenu }
    }

    private func set(_ background: Background) {
        model.setBackground(background, slide: slide?.id)
    }

    private func sync(_ background: Background) {
        mode = Mode(background)
        memory[mode] = background
    }

    private func choose(_ next: Mode) {
        mode = next
        guard next != Mode(current) else { return }
        if let remembered = memory[next] { return set(remembered) }
        let base: String = switch current {
        case .solid(let hex): hex
        case .gradient(let g): g.firstColor
        case .image(let image): image.color
        case .transparent: "#ffffff"
        }
        switch next {
        case .color: set(.solid(base))
        case .gradient: set(.gradient(StudioSwatches.gradientPresets[0]))
        case .none: set(.transparent)
        case .photo:
            // A soft, blurred copy of this slide's photo when there is one.
            let own = slidePhotos.compactMap(still).first
            let assetID = own ?? model.media.first { !$0.video }?.id
            set(.image(BackgroundImage(assetID: assetID, blur: own == nil ? 0 : 48, dim: 0, color: "#111111")))
        }
    }

    // MARK: Color

    private func swatch(_ background: Background, radius: CGFloat = 6) -> some View {
        SwatchButton(
            background: background,
            selected: StudioSwatches.same(current, background),
            shape: AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        ) { set(background) }
        .aspectRatio(1, contentMode: .fit)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var colorControls: some View {
        if full {
            HStack {
                Text("Colors").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("Palette", selection: $palette) {
                    ForEach(Palette.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
        }
        let colors = full ? (Palette(rawValue: palette) ?? .studio).colors : StudioSwatches.solids
        LazyVGrid(columns: solidColumns, spacing: 6) {
            ForEach(colors, id: \.self) { swatch(.solid($0), radius: 5) }
        }

        if let photoColors {
            VStack(alignment: .leading, spacing: 6) {
                heading("From This Slide’s Photo")
                LazyVGrid(columns: solidColumns, spacing: 6) {
                    ForEach(photoColors.solids, id: \.self) { swatch(.solid($0), radius: 5) }
                }
            }
        }
        if full {
            let used = model.usedColors(limit: 6)
            if used.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    heading("In This Carousel")
                    LazyVGrid(columns: solidColumns, spacing: 6) {
                        ForEach(used, id: \.self) { swatch(.solid($0), radius: 5) }
                    }
                }
            }
        }

        let hex: String = if case .solid(let hex) = current { hex } else { "#ffffff" }
        ColorPicker("Custom Color", selection: hexColorBinding(hex) { set(.solid($0)) }, supportsOpacity: false)
    }

    // MARK: Gradient

    @ViewBuilder private var gradientControls: some View {
        // While one gradient runs through every slide, its controls change all of it.
        let whole: Gradient? = if case .gradient(let g)? = model.state.continued { g } else { nil }
        let own: Gradient = if case .gradient(let g) = current { g } else { StudioSwatches.gradientPresets[0] }
        let gradient = whole ?? own
        let update = { (next: Gradient) in
            if whole != nil, let value = encodeJSONValue(Background.gradient(sideways(next))) {
                model.send("continueGradient", ["value": value])
            } else {
                set(.gradient(next))
            }
        }

        if full {
            let aspect = model.state.width / max(1, model.state.height)
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            let preview = shape.fill(gradient.shapeStyle).overlay(shape.strokeBorder(.primary.opacity(0.12)))
            Group {
                if whole == nil {
                    preview.aspectRatio(aspect, contentMode: .fit).frame(maxWidth: .infinity, maxHeight: 120)
                } else {
                    // All the slides, side by side.
                    preview
                        .overlay {
                            Canvas { context, size in
                                for i in 1..<count {
                                    let x = size.width * Double(i) / Double(count)
                                    context.fill(Path(CGRect(x: x, y: 0, width: 0.75, height: size.height)), with: .color(.white.opacity(0.4)))
                                }
                            }
                        }
                        .frame(height: 48)
                }
            }
            .accessibilityHidden(true)
        }

        LazyVGrid(columns: quarters, spacing: 6) {
            ForEach(Array((StudioSwatches.gradientPresets + (full ? Self.moreGradients : [])).enumerated()), id: \.offset) { _, preset in
                SwatchButton(
                    background: .gradient(preset),
                    selected: StudioSwatches.same(.gradient(gradient), .gradient(preset)),
                    shape: AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                ) { update(preset) }
                .aspectRatio(full ? 1.4 : 1, contentMode: .fit)
                .disabled(whole != nil && preset.type == .radial)
                .opacity(whole != nil && preset.type == .radial ? 0.35 : 1)
            }
        }
        if let photoColors {
            VStack(alignment: .leading, spacing: 6) {
                heading("From This Slide’s Photo")
                LazyVGrid(columns: quarters, spacing: 6) {
                    ForEach(Array(photoColors.gradients.enumerated()), id: \.offset) { _, preset in
                        SwatchButton(
                            background: .gradient(preset),
                            selected: StudioSwatches.same(.gradient(gradient), .gradient(preset)),
                            shape: AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        ) { update(preset) }
                        .aspectRatio(full ? 1.4 : 1, contentMode: .fit)
                    }
                }
            }
        }

        GradientEditor(gradient: gradient, linearOnly: whole != nil, update: update)

        HStack {
            Button("Reverse", systemImage: "arrow.left.arrow.right") { update(gradient.reversed) }
            if gradient.type == .linear {
                Button("Turn 45°", systemImage: "rotate.right") {
                    let next = gradient.turned(45)
                    // Straight up or down, a gradient can't run from slide to slide.
                    update(whole != nil && abs(sin(Geometry.radians(next.angle))) < 0.1 ? gradient.turned(90) : next)
                }
            }
        }
        .controlSize(.small)

        if count > 1 {
            Toggle(isOn: Binding(get: { whole != nil }, set: { on in
                if on {
                    if let value = encodeJSONValue(Background.gradient(sideways(gradient))) {
                        model.send("continueGradient", ["value": value])
                    }
                } else if let whole, let value = encodeJSONValue(Background.gradient(whole)) {
                    model.send("backgrounds", ["key": "all", "values": model.slides.indices.map { ["slide": $0, "value": value] }])
                }
            })) {
                Text("Continue Across Slides")
                Text(whole != nil ? "One gradient runs through all \(count) slides."
                    : gradient.type == .radial ? "Turns it into a linear gradient through all \(count) slides."
                    : "Stretches this gradient over all \(count) slides.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    /// A gradient that changes from slide to slide. Straight up or down, it would be the same on
    /// every one, and a radial one can't cross them.
    private func sideways(_ g: Gradient) -> Gradient {
        if g.type == .radial { return Gradient(type: .linear, angle: 90, stops: g.stops) }
        // While the angle is dragged past straight up or down, it stops just short of it.
        let angle = Geometry.normalizedDegrees(g.angle)
        let near = [0.0, 180, 360].first { abs(angle - $0) < 6 }
        return Gradient(type: .linear, angle: near.map { Geometry.normalizedDegrees(angle < $0 ? $0 - 6 : $0 + 6) } ?? angle, stops: g.stops)
    }

    // MARK: Photo

    @ViewBuilder private func photoControls(_ own: [String]) -> some View {
        let image: BackgroundImage = if case .image(let found) = current { found } else { BackgroundImage() }
        let stills = model.media.filter { !$0.video }
        let change = { (edit: (inout BackgroundImage) -> Void) in
            var next = image
            edit(&next)
            set(.image(next))
        }

        if full, let slide {
            SlideThumbView(slide: slide)
                .aspectRatio(model.state.width / max(1, model.state.height), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: 150)
            HStack(spacing: 6) {
                ForEach([("Sharp", 0.0, 0.0), ("Soft", 24, 0.1), ("Backdrop", 60, 0.25), ("Moody", 90, 0.55)], id: \.0) { name, blur, dim in
                    Button { change { $0.blur = blur; $0.dim = dim } } label: {
                        Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .buttonStyle(PanelTileStyle(selected: image.blur == blur && abs(image.dim - dim) < 0.005, padding: 5))
                }
            }
        }

        StudioSlider(title: "Blur", value: image.blur, range: 0...120,
                     display: { $0 > 0.5 ? "\(Int($0.rounded())) px" : "Sharp" },
                     onChange: { v in change { $0.blur = v.rounded() } })
        StudioSlider(title: "Darken", value: image.dim, range: 0...0.8,
                     display: { "\(Int(($0 * 100).rounded()))%" },
                     onChange: { v in change { $0.dim = v } })

        if let first = own.first, !own.contains(image.assetID ?? "") {
            Button { change { $0.assetID = first; $0.blur = max($0.blur, 48) } } label: {
                Label("Blur This Slide’s Photo", systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            .controlSize(full ? .regular : .small)
        }

        if stills.isEmpty {
            Text("Import photos in Media to use one as the background.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVGrid(columns: quarters, spacing: 6) {
                ForEach(stills) { item in
                    BackgroundPhotoTile(item: item, selected: image.assetID == item.id) { change { $0.assetID = item.id } }
                }
            }
        }
        if full {
            ColorPicker(selection: hexColorBinding(image.color) { hex in change { $0.color = hex } }, supportsOpacity: false) {
                Text("Color Behind")
                Text("Shows while the photo loads, or if it goes missing.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: None

    @ViewBuilder private var noneControls: some View {
        if full {
            Checkerboard()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .aspectRatio(model.state.width / max(1, model.state.height), contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 110)
                .accessibilityHidden(true)
        }
        Text("Slides export as PNG with a transparent background. Video slides use white, since MP4 has no transparency.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Other slides

    private var applyMenu: some View {
        let active = model.state.active
        return HStack(spacing: 6) {
            Button("Apply to All \(count) Slides") { model.send("backgroundAll") }
                .frame(maxWidth: .infinity)
            Menu {
                Button("This and Later Slides") { give(Array(active..<count)) }
                    .disabled(active == count - 1)
                Button("Every Other Slide") { give(Array(stride(from: active % 2, to: count, by: 2))) }
                    .disabled(count < 3)
                Divider()
                Button("Copy from Previous Slide") {
                    if active > 0 { set(model.slides[active - 1].background) }
                }
                .disabled(active == 0)
                Divider()
                Button("Blur Each Slide’s Own Photo") { blurOwn() }
                    .disabled(!model.layers.contains { $0.isMedia && still($0) != nil })
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More ways to use this background")
            .accessibilityLabel("More ways to use this background")
        }
    }

    private func give(_ slides: [Int]) {
        guard let value = encodeJSONValue(current) else { return }
        model.send("backgrounds", ["key": "some", "values": slides.map { ["slide": $0, "value": value] }])
    }

    private func blurOwn() {
        let values: [[String: Any]] = model.slides.indices.compactMap { i in
            let own = model.layers.last { $0.slide == i && $0.isMedia && $0.visible && still($0) != nil }
            guard let id = own.flatMap(still),
                  let value = encodeJSONValue(Background.image(BackgroundImage(assetID: id, blur: 60, dim: 0.25, color: "#111111"))) else { return nil }
            return ["slide": i, "value": value]
        }
        model.send("backgrounds", ["key": "own", "values": values])
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell = 10.0
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            for row in 0...Int(size.height / cell) {
                for col in 0...Int(size.width / cell) where (row + col) % 2 == 0 {
                    context.fill(Path(CGRect(x: Double(col) * cell, y: Double(row) * cell, width: cell, height: cell)), with: .color(.gray.opacity(0.28)))
                }
            }
        }
    }
}

struct StudioBackgroundSidebar: View {
    var model: StudioModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PanelTitle(title: "Background", subtitle: model.state.continued == nil
                    ? "Changes apply to slide \(model.state.active + 1)." : "One gradient runs through every slide.")
                BackgroundControls(model: model, slide: model.activeSlide, full: true)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }
}
