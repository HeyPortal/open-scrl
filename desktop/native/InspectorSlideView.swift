import SwiftUI

/// Shown when no layer is selected: the current slide, its background, and canvas details.
struct SlideInspectorView: View {
    var model: StudioModel
    var slide: StudioState.SlideInfo?
    var active: Int
    var slideCount: Int
    var layerCount: Int
    var format: String
    var width: Double
    var height: Double
    var send: (String, [String: Any]) -> Void

    var body: some View {
        let ratio = height > 0 ? width / height : 0.8

        Form {
            Section {
                HStack(spacing: 12) {
                    Group {
                        if let slide {
                            SlideThumbView(slide: slide)
                                .frame(width: ratio >= 1 ? 44 : 44 * ratio, height: ratio >= 1 ? 44 / ratio : 44)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
                        } else {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(.quaternary)
                                .frame(width: 35, height: 44)
                        }
                    }
                    .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(slideCount > 0 ? "Slide \(active + 1)" : "No Slides")
                            .font(.headline)
                        Text("\(slideCount) slide\(slideCount == 1 ? "" : "s") · \(layerCount) layer\(layerCount == 1 ? "" : "s")")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if layerCount == 0 && slideCount > 0 {
                Section("Start This Slide") {
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            quick("Photo Grid", "square.grid.2x2") { model.sidebarTab = .grids }
                            quick("Import Media", "photo.badge.plus") { send("import", [:]) }
                        }
                        GridRow {
                            quick("Text", "textformat") { send("addText", [:]) }
                            quick("Shape", "square.on.circle") { send("addShape", ["value": "rect"]) }
                        }
                    }
                }
            }

            if let live = model.liveGrid(slide: active) {
                let fmt = model.canvasFormat
                let linked = model.gridLinked && live.hasLinkedSpacing(format: fmt)
                let shared = live.template.linkedMax(format: fmt)
                let marginMax = linked ? shared : GridTemplate.maxMargin(width: fmt.width, height: fmt.height)
                let margin = min(live.grid.margin, marginMax)
                let gapMax = max(1, linked ? shared : live.template.maxGap(format: fmt, margin: margin))
                let gap = min(live.grid.gap, gapMax)
                Section {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(spacing: 10) {
                            StudioSlider(
                                title: "Gap",
                                value: gap,
                                range: 0...gapMax,
                                display: { "\(Int($0.rounded())) px" },
                                onChange: { v in
                                    let r = v.rounded()
                                    var args: [String: Any] = ["gap": r]
                                    if linked { args["margin"] = r }
                                    send("setGrid", args)
                                }
                            )
                            StudioSlider(
                                title: "Outer Margin",
                                value: margin,
                                range: 0...max(1, marginMax),
                                display: { "\(Int($0.rounded())) px" },
                                onChange: { v in
                                    let r = v.rounded()
                                    var args: [String: Any] = ["margin": r]
                                    if linked { args["gap"] = r }
                                    send("setGrid", args)
                                }
                            )
                        }
                        Button {
                            let next = !linked
                            if next { send("linkGrid", [:]) }
                            model.gridLinked = next
                        } label: {
                            Image(systemName: "link")
                                .foregroundStyle(linked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        }
                        .buttonStyle(.borderless)
                        .help(linked ? "Unlink gap and outer margin" : "Link gap and outer margin")
                    }
                    if live.movedSlots > 0 {
                        Text("\(live.movedSlots) slot\(live.movedSlots == 1 ? " was" : "s were") moved by hand and won’t follow these sliders.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Re-attach Moved Slots") { send("reattachGrid", [:]) }
                    }
                    let gridSlides = model.gridSlideCount
                    if gridSlides > 1 {
                        Button("Apply to All \(gridSlides) Slides") {
                            send("gridSpacingAll", ["linked": linked])
                        }
                        .accessibilityLabel("Apply grid spacing to all \(gridSlides) slides")
                    }
                } header: {
                    HStack {
                        Text("Photo Grid")
                        Spacer()
                        Text(live.template.name).foregroundStyle(.secondary)
                    }
                }
            }

            if slideCount > 0 {
                Section("Background") {
                    BackgroundControls(model: model, slide: slide)
                }
            }

            Section("Canvas") {
                Picker("Format", selection: Binding(get: { model.canvasFormat }, set: { model.setFormat($0) })) {
                    ForEach(CanvasFormat.presets) { Text($0.name).tag($0) }
                    if !CanvasFormat.presets.contains(model.canvasFormat) {
                        Text(format).tag(model.canvasFormat)
                    }
                }
                LabeledContent("Size", value: "\(Int(width.rounded())) × \(Int(height.rounded())) px")
                    .monospacedDigit()
            }

            let slideFrames = model.activeLayers.filter { $0.visible && $0.isMedia && $0.style?.groupKind != .blend }
            if !slideFrames.isEmpty {
                let distinctPhotos = Set(slideFrames.compactMap { $0.style?.image?.assetID })
                let canShuffle = distinctPhotos.count > 1
                Section("Photos") {
                    Button { send("shufflePhotos", [:]) } label: {
                        Label("Shuffle Photos", systemImage: "shuffle")
                    }
                    .disabled(!canShuffle)
                    Text(canShuffle
                         ? "Photos trade places while every frame stays where it is."
                         : "Add at least two different photos to this slide to shuffle them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Slide") {
                HStack {
                    Button { send("addSlide", [:]) } label: { Label("Add", systemImage: "plus") }
                    Button { send("duplicateSlide", [:]) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                        .disabled(slideCount == 0)
                    Button(role: .destructive) { send("deleteSlide", [:]) } label: { Label("Delete", systemImage: "trash") }
                        .disabled(slideCount <= 1)
                }
                .controlSize(.small)
            }

            Section {
                Label {
                    Text("Click something on the canvas to edit it, Control-click for actions, or press ⌘K to search every command.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "cursorarrow.click.2").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func quick(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.45)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct BackgroundPhotoTile: View {
    var item: StudioState.MediaInfo
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { MediaThumbView(path: item.path, video: false, photo: item.photo) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Circle().fill(.tint))
                            .padding(3)
                    }
                }
                .padding(2)
                .overlay { if selected { RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(.tint, lineWidth: 2) } }
                .scaleEffect(hovering ? 1.04 : 1)
                .animation(.snappy(duration: 0.15), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.name)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
