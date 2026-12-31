import AppKit
import SwiftUI

// MARK: - Toolbar

struct StudioToolbar: ToolbarContent {
    var model: StudioModel

    var body: some ToolbarContent {
        let state = model.state
        let canBlend = !model.selectedLayers.isEmpty && model.selectedLayers.allSatisfy(\.isMedia)
        let noSlides = model.slides.isEmpty

        ToolbarItem(placement: .navigation) {
            ZoomMenu(model: model)
        }

        ToolbarItemGroup(placement: .principal) {
            Button { model.send("addText") } label: { Label("Text", systemImage: "textformat") }
                .help("Add a text box")

            Menu {
                Button { model.send("addShape", ["value": "rect"]) } label: {
                    Label("Rectangle", systemImage: "rectangle.fill")
                }
                Button { model.send("addShape", ["value": "ellipse"]) } label: {
                    Label("Ellipse", systemImage: "oval.fill")
                }
            } label: {
                Label("Shape", systemImage: "square.on.circle")
            } primaryAction: {
                model.send("addShape", ["value": "rect"])
            }
            .help("Add a shape")

            Button { model.send("import") } label: { Label("Media", systemImage: "photo.badge.plus") }
                .help("Import photos, GIFs or videos into this slide")

            Menu {
                let templates = Dictionary(grouping: GridTemplate.all, by: { min($0.count, 7) })
                ForEach(templates.keys.sorted(), id: \.self) { count in
                    Section(count > 6 ? "More photos" : "\(count) photo\(count == 1 ? "" : "s")") {
                        ForEach(templates[count] ?? []) { template in
                            Button { model.applyGrid(template) } label: {
                                Label { Text(template.name) } icon: { Image(nsImage: GridIcon.image(template, ratio: model.canvasFormat.aspectRatio)) }
                            }
                        }
                    }
                }
                Divider()
                Button("Show All Grids") { model.show("grids") }
            } label: {
                Label("Grid", systemImage: "square.grid.2x2")
            } primaryAction: {
                model.show("grids")
            }
            .help("Replace this slide’s layers with a photo grid")

            Menu {
                Button { model.send("blend") } label: { Label("Blend at the Seam", systemImage: "rectangle.split.2x1") }
                Button { model.send("doubleExpose") } label: { Label("Double Exposure", systemImage: "square.2.layers.3d") }
            } label: {
                Label("Blend", systemImage: "rectangle.split.2x1")
            } primaryAction: {
                model.send("blend")
            }
            .help("Blend photos, or separate a blend (⌘B). Hold for a double exposure (⌥⌘B).")
            .disabled(!canBlend)

            Button { model.send("play") } label: {
                Label(state.playing ? "Pause" : "Play", systemImage: state.playing ? "pause.fill" : "play.fill")
            }
            .help(state.playing ? "Play only the selected video" : "Play every video in view")
            .disabled(!state.hasVideo)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button { StudioPhonePreviewWindow.show(model) } label: {
                Label("Preview", systemImage: "iphone")
            }
            .help("Preview the carousel on a phone (P)")
            .disabled(noSlides)

            Button { model.send("share") } label: {
                Label("Share", systemImage: "square.and.arrow.up")
                    .background { ShareAnchor(model: model) }
            }
            .help("Share every slide with AirDrop, Messages, Mail and more")
            .disabled(state.busy || model.export.isExporting || noSlides)

            Menu {
                Button("Save") { model.send("save") }
                Button("Save a Copy…") { model.send("saveCopy") }
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
            } primaryAction: {
                model.send("save")
            }
            .help("Save this project (⌘S)")
            .disabled(state.busy || noSlides)

            Button { model.send("export") } label: {
                Label("Export", systemImage: "square.and.arrow.down.on.square")
            }
            .buttonStyle(.glassProminent)
            .help("Export slides as PNG, JPEG, HEIC or MP4 (⇧⌘E)")
            .disabled(state.busy || model.export.isExporting || noSlides)
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button { withAnimation { model.showsInspector.toggle() } } label: {
                Label(model.showsInspector ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.trailing")
            }
            .help("Show or hide the inspector (⌥⌘I)")
        }
    }
}

/// Marks where the share menu opens.
private struct ShareAnchor: NSViewRepresentable {
    var model: StudioModel
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.shareAnchor = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Small template images of grid layouts for menus.
@MainActor private enum GridIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(_ template: GridTemplate, ratio: Double) -> NSImage {
        let key = "\(template.id)@\(ratio)"
        if let cached = cache[key] { return cached }
        let h: CGFloat = 16, w = max(10, min(22, h * ratio))
        let image = NSImage(size: NSSize(width: 22, height: h), flipped: true) { _ in
            NSColor.black.setFill()
            for cell in template.cells(Double(w), Double(h), 1.2) {
                NSBezierPath(roundedRect: cell.offsetBy(dx: (22 - w) / 2, dy: 0), xRadius: 0.8, yRadius: 0.8).fill()
            }
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }
}

private struct ZoomMenu: View {
    var model: StudioModel

    var body: some View {
        let percent = Int((model.zoom * 100).rounded())
        Menu {
            Button("Zoom In") { model.send("zoomIn") }
            Button("Zoom Out") { model.send("zoomOut") }
            Button("Zoom to Fit") { model.send("fit") }
            Divider()
            ForEach([0.25, 0.5, 1.0, 2.0], id: \.self) { value in
                Button("\(Int(value * 100))%") { model.send("zoom", ["value": value]) }
            }
        } label: {
            Text("\(percent)%")
                .monospacedDigit()
                .frame(minWidth: 44)
        }
        .menuIndicator(.visible)
        .help("Zoom")
        .accessibilityLabel("Zoom \(percent) percent")
    }
}

// MARK: - Sidebar

struct StudioSidebar: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $model.sidebarTab) {
                ForEach(StudioSidebarTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbol).tag(tab).help(tab.title)
                }
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            switch model.sidebarTab {
            case .media:
                StudioMediaSidebar(model: model)
            case .grids:
                StudioGridsSidebar(model: model)
            case .text:
                StudioTextSidebar(model: model)
            case .shapes:
                StudioShapesSidebar(model: model)
            case .background:
                StudioBackgroundSidebar(model: model)
            }
        }
    }
}

private struct StudioGridsSidebar: View {
    @Bindable var model: StudioModel
    private let columns = [GridItem(.adaptive(minimum: 68, maximum: 110), spacing: 8)]

    var body: some View {
        let format = model.canvasFormat
        let marginMax = GridTemplate.maxMargin(width: format.width, height: format.height)
        let sharedMax = min(GridTemplate.maxInset, marginMax)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo Grids").font(.headline)
                    Text("Replaces the current slide’s layers with empty photo slots. Undo with ⌘Z.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(alignment: .center, spacing: 8) {
                    VStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Gap between photos").foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(model.gridGap)) px").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            Slider(
                                value: Binding(
                                    get: { min(model.gridGap, model.gridLinked ? sharedMax : 120) },
                                    set: {
                                        model.gridGap = $0.rounded()
                                        if model.gridLinked { model.gridMargin = model.gridGap }
                                    }
                                ),
                                in: 0...(model.gridLinked ? sharedMax : 120)
                            )
                            .controlSize(.small)
                            .labelsHidden()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Outer margin").foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(model.gridMargin)) px").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            Slider(
                                value: Binding(
                                    get: { model.gridMargin },
                                    set: {
                                        model.gridMargin = $0.rounded()
                                        if model.gridLinked { model.gridGap = model.gridMargin }
                                    }
                                ),
                                in: 0...marginMax
                            )
                            .controlSize(.small)
                            .labelsHidden()
                        }
                    }

                    Button {
                        let next = !model.gridLinked
                        if next {
                            model.gridGap = min(model.gridGap, sharedMax)
                            model.gridMargin = model.gridGap
                            model.send("linkGrid")
                        }
                        model.gridLinked = next
                    } label: {
                        Image(systemName: "link")
                            .foregroundStyle(model.gridLinked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    }
                    .buttonStyle(.borderless)
                    .help(model.gridLinked ? "Unlink gap and outer margin" : "Link gap and outer margin")
                }

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(GridTemplate.all) { template in
                        let gap = model.gridLinked ? min(model.gridGap, template.linkedMax(format: format)) : model.gridGap
                        let margin = model.gridLinked ? gap : model.gridMargin
                        Button {
                            model.applyGrid(template)
                        } label: {
                            VStack(spacing: 6) {
                                StudioGridPreview(template: template, ratio: format.aspectRatio, gap: gap, margin: margin)
                                    .frame(height: 64)
                                Text(template.name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.45)))
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Apply the \(template.name) grid")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }
}

private struct StudioGridPreview: View {
    var template: GridTemplate
    var ratio: Double
    var gap: Double
    var margin: Double

    var body: some View {
        Canvas { context, size in
            let h = size.height
            let w = min(size.width, h * ratio)
            let originX = (size.width - w) / 2
            let previewGap = max(2, gap / 120 * 6)
            let previewMargin = margin / 120 * 6
            context.fill(Path(roundedRect: CGRect(x: originX, y: 0, width: w, height: h), cornerRadius: 3), with: .color(.secondary.opacity(0.15)))
            for cell in template.cells(w - 2 * previewMargin, h - 2 * previewMargin, previewGap) {
                let r = CGRect(x: originX + previewMargin + cell.minX, y: previewMargin + cell.minY, width: cell.width, height: cell.height)
                context.fill(Path(roundedRect: r, cornerRadius: 2), with: .style(.tint.opacity(0.75)))
            }
        }
    }
}

// MARK: - Filmstrip

struct StudioFilmstrip: View {
    var slides: [StudioState.SlideInfo]
    var active: Int
    /// The project's name, for slides dragged to other apps.
    var name: String
    var aspectRatio: Double
    var send: (String, [String: Any]) -> Void
    private let thumbHeight: CGFloat = 62

    var body: some View {
        let thumbWidth = thumbHeight * aspectRatio
        let count = slides.count
        let activeSlideID = slides.indices.contains(active) ? slides[active].id : nil

        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(Array(slides.enumerated()), id: \.element.id) { index, slide in
                            SlideCellView(
                                slide: slide,
                                index: index,
                                slideCount: count,
                                selected: index == active,
                                size: CGSize(width: thumbWidth, height: thumbHeight),
                                onSelect: { send("slide", ["value": index]) },
                                onAction: { command, arguments in
                                    if index != active { send("slide", ["value": index]) }
                                    send(command, arguments)
                                }
                            )
                            .id(slide.id)
                        }
                        // Accepting files on the strip or its slides stops macOS from delivering these drags.
                        .reorderable()

                        Button { send("addSlide", [:]) } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.25, dash: [4, 3]))
                                    .frame(width: max(thumbWidth, 40), height: thumbHeight)
                                    .overlay { Image(systemName: "plus").font(.title3).foregroundStyle(.secondary) }
                                Text(" ").font(.caption2)
                            }
                            // Without this, only the plus and the dashed outline take clicks.
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("New Slide (⇧⌘N)")
                        .accessibilityLabel("New Slide")
                    }
                    .reorderContainer(for: StudioSlideDragItem.self) { difference in
                        var order = slides.map(\.id)
                        let moving = order.filter { difference.sources.contains($0) }
                        order.removeAll { difference.sources.contains($0) }
                        switch difference.destination.position {
                        case .before(let id):
                            order.insert(contentsOf: moving, at: order.firstIndex(of: id) ?? order.count)
                        case .end:
                            order.append(contentsOf: moving)
                        }
                        send("reorderSlides", ["order": order])
                    }
                    .dragContainer(for: StudioSlideDragItem.self) { (ids: [String]) in
                        ids.compactMap { id in
                            slides.firstIndex { $0.id == id }.map {
                                StudioSlideDragItem(id: id, request: slides[$0].request, fileName: "\(CarouselExporter.safeFileName(name))-\(String(format: "%02d", $0 + 1))")
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.never)
                .onChange(of: activeSlideID) { _, id in
                    if let id { withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) } }
                }
            }

            Divider().padding(.vertical, 12)

            VStack(alignment: .leading, spacing: 6) {
                Text(count > 0 ? "Slide \(active + 1) of \(count)" : "No slides")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                HStack(spacing: 2) {
                    Button { send("moveSlide", ["value": -1]) } label: { Image(systemName: "chevron.left") }
                        .disabled(active <= 0)
                        .help("Move Slide Left")
                        .accessibilityLabel("Move Slide Left")
                    Button { send("moveSlide", ["value": 1]) } label: { Image(systemName: "chevron.right") }
                        .disabled(active >= count - 1)
                        .help("Move Slide Right")
                        .accessibilityLabel("Move Slide Right")
                    Button { send("duplicateSlide", [:]) } label: { Image(systemName: "plus.square.on.square") }
                        .disabled(count == 0)
                        .help("Duplicate Slide (⇧⌘D)")
                        .accessibilityLabel("Duplicate Slide")
                    Button { send("deleteSlide", [:]) } label: { Image(systemName: "trash") }
                        .disabled(count <= 1)
                        .help("Delete Slide")
                        .accessibilityLabel("Delete Slide")
                }
                .buttonStyle(.borderless)
                .controlSize(.large)
            }
            .padding(.horizontal, 14)
            .fixedSize()
        }
        .frame(height: thumbHeight + 40)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct SlideCellView: View {
    var slide: StudioState.SlideInfo
    var index: Int
    var slideCount: Int
    var selected: Bool
    var size: CGSize
    var onSelect: () -> Void
    var onAction: (String, [String: Any]) -> Void

    var body: some View {
        VStack(spacing: 5) {
            SlideThumbView(slide: slide)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.14)),
                            lineWidth: selected ? 2.5 : 1
                        )
                }
                .overlay(alignment: .bottomTrailing) {
                    if slide.animated {
                        Image(systemName: "play.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(3)
                            .help("Exports as MP4")
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            Text("\(index + 1)")
                .font(.caption2.weight(selected ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(selected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
        .help("Drag to reorder")
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Slide \(index + 1)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .contextMenu {
            Button("New Slide After", systemImage: "plus.rectangle") {
                onAction("addSlide", [:])
            }
            Button("Duplicate Slide", systemImage: "plus.rectangle.on.rectangle") {
                onAction("duplicateSlide", [:])
            }
            Button("Delete Slide", systemImage: "trash", role: .destructive) {
                onAction("deleteSlide", [:])
            }
            .disabled(slideCount <= 1)
            Divider()
            Button("Move Left", systemImage: "arrow.left") {
                onAction("moveSlide", ["value": -1])
            }
            .disabled(index == 0)
            Button("Move Right", systemImage: "arrow.right") {
                onAction("moveSlide", ["value": 1])
            }
            .disabled(index >= slideCount - 1)
            Divider()
            Button("Export Slide…", systemImage: "square.and.arrow.up") {
                onAction("exportSlide", [:])
            }
        }
    }
}

// MARK: - Banner

/// Caps a view's proposed width without expanding shorter content beyond its intrinsic width.
private struct MaxWidthLayout: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        return child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let width = min(bounds.width, maxWidth)
        child.place(at: bounds.origin, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

struct StudioBanner: View {
    var message: String
    var busy: Bool
    var isError = false
    var symbol: String? = nil
    var autoDismiss = true
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    var onDismiss: () -> Void

    var body: some View {
        if !message.isEmpty {
            MaxWidthLayout(maxWidth: 520) {
                HStack(spacing: 10) {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else if let symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                            .imageScale(.large)
                    } else {
                        Image(systemName: isError ? "exclamationmark.triangle.fill" : (actionTitle != nil ? "checkmark.circle.fill" : "info.circle.fill"))
                            .foregroundStyle(isError ? AnyShapeStyle(.red) : (actionTitle != nil ? AnyShapeStyle(.green) : AnyShapeStyle(.tint)))
                            .imageScale(.large)
                    }
                    Text(message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if let actionTitle, let onAction {
                        Button(actionTitle) {
                            onAction()
                            onDismiss()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    Button(action: onDismiss) {
                        Image(systemName: "xmark").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
            }
            // Goes away by itself, unless it's about something still going on. What can't be
            // dismissed yet, such as during a drag, is tried again.
            .task(id: "\(busy)\(message)\(autoDismiss)") {
                guard autoDismiss, !busy, !message.hasSuffix("…") else { return }
                let long = isError || actionTitle != nil || message.count > 60
                while (try? await Task.sleep(for: .seconds(long ? 6 : 3.2))) != nil { onDismiss() }
            }
        }
    }
}
