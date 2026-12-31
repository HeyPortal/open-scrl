import SwiftUI

// The command palette, after the original's `Editor/CommandPalette.swift`.

struct PaletteCommand: Identifiable {
    enum Group: String, CaseIterable {
        case insert = "Insert", edit = "Edit", arrange = "Arrange", slide = "Slide", view = "View", panels = "Panels", export = "Export", app = "App", grids = "Grids"
    }

    var id: String
    var title: String
    var group: Group
    var symbol: String
    var shortcut: String? = nil
    var keywords: String = ""
    var isEnabled = true
    var run: () -> Void
}

/// An open palette: what's typed and which result is highlighted.
@MainActor @Observable final class StudioPalette {
    @ObservationIgnored private weak var model: StudioModel?
    var query = "" { didSet { if query != oldValue { active = 0 } } }
    var active = 0

    init(_ model: StudioModel) { self.model = model }

    func run(_ command: PaletteCommand) { model?.run(command) }
    func close() { model?.closePalette() }

    var results: [PaletteCommand] {
        let all = (model?.paletteCommands() ?? []).filter(\.isEnabled)
        let tokens = query.lowercased().split(separator: " ").map(String.init)
        let found = tokens.isEmpty
            ? all.filter { $0.group != .grids }
            : all.filter { command in
                let text = "\(command.title) \(command.group.rawValue) \(command.keywords)".lowercased()
                return tokens.allSatisfy { text.contains($0) }
            }
        return PaletteCommand.Group.allCases.flatMap { group in found.filter { $0.group == group } }
    }

    /// Takes the keys that move through the results. The rest are for the search field.
    func take(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 125: active = max(0, min(results.count - 1, active + 1))
        case 126: active = max(0, active - 1)
        case 36, 76:
            let results = results
            if results.indices.contains(active) { run(results[active]) }
        case 53: close()
        default: return false
        }
        return true
    }
}

extension StudioModel {
    func openPalette() {
        guard !slides.isEmpty, state.trimming == nil, !export.isExporting else { return }
        palette = StudioPalette(self)
    }

    func closePalette() {
        palette = nil
        // Its search field had the keyboard.
        focusEditor()
    }

    func run(_ command: PaletteCommand) {
        closePalette()
        DispatchQueue.main.async { command.run() }
    }

    func paletteCommands() -> [PaletteCommand] {
        let layers = selectedLayers
        let layer = layers.count == 1 ? layers.first : nil
        let any = !layers.isEmpty
        let unlocked = layers.contains { !$0.locked }
        let allLocked = any && !unlocked
        let allVisible = any && layers.allSatisfy(\.visible)
        let target = layers.count > 1 ? "Selection" : "Layer"
        let ids = Set(layers.map(\.id))
        let siblings = self.layers.filter { $0.slide == layers.first?.slide }
        let canRise = siblings.indices.last { ids.contains(siblings[$0].id) }.map { $0 < siblings.count - 1 } ?? false
        let canSink = siblings.firstIndex { ids.contains($0.id) }.map { $0 > 0 } ?? false
        let groups = Set(layers.compactMap { $0.style?.groupID })
        let units = groups.count + layers.filter { $0.style?.groupID == nil }.count
        let grouped = !groups.isEmpty
        let count = slides.count, index = state.active
        let exporting = state.busy || export.isExporting
        func send(_ command: String, _ arguments: [String: Any] = [:]) -> () -> Void {
            { self.send(command, arguments) }
        }

        var commands: [PaletteCommand] = [
            .init(id: "add-text", title: "Add Text", group: .insert, symbol: "textformat", shortcut: "T", run: send("addText")),
            .init(id: "add-rect", title: "Add Rectangle", group: .insert, symbol: "rectangle", shortcut: "R", keywords: "shape box", run: send("addShape", ["value": "rect"])),
            .init(id: "add-ellipse", title: "Add Ellipse", group: .insert, symbol: "oval", shortcut: "O", keywords: "shape circle oval", run: send("addShape", ["value": "ellipse"])),
            .init(id: "import", title: "Import Media…", group: .insert, symbol: "photo.badge.plus", shortcut: "⇧⌘I", keywords: "photo image video gif upload", run: send("import")),

            .init(id: "duplicate", title: "Duplicate \(target)", group: .edit, symbol: "plus.square.on.square", shortcut: "⌘D", isEnabled: any, run: send("duplicate")),
            .init(id: "delete", title: "Delete \(target)", group: .edit, symbol: "trash", shortcut: "⌫", isEnabled: any, run: send("delete")),
            .init(id: "lock", title: allLocked ? "Unlock \(target)" : "Lock \(target)", group: .edit, symbol: "lock", shortcut: "⇧⌘L", isEnabled: any, run: send("lock")),
            .init(id: "hide", title: allVisible ? "Hide \(target)" : "Show \(target)", group: .edit, symbol: "eye.slash", shortcut: "⇧⌘H", isEnabled: any, run: send("hide")),
            .init(id: "edit-text", title: "Edit Text", group: .edit, symbol: "character.cursor.ibeam", shortcut: "↩", isEnabled: layer?.kind == "text", run: send("editText")),
            .init(id: "crop", title: "Adjust Crop", group: .edit, symbol: "crop", shortcut: "↩", isEnabled: layer.map { $0.isMedia && !$0.isEmptyImageSlot } ?? false, run: send("crop")),
            .init(id: "trim", title: "Trim Video…", group: .edit, symbol: "scissors", keywords: "cut shorten clip", isEnabled: layer.map(canTrim) ?? false, run: send("beginTrim")),
            .init(id: "blend-seam", title: "Blend Photos", group: .edit, symbol: "square.on.square", shortcut: "⌘B", keywords: "blend feather join stitch match colors photos video",
                  isEnabled: any && !allLocked && layers.allSatisfy { $0.isMedia && !$0.isEmptyImageSlot && $0.style?.groupKind != .blend }, run: send("blend")),
            .init(id: "double-exposure", title: "Double Exposure", group: .edit, symbol: "square.2.layers.3d", shortcut: "⌥⌘B", keywords: "expose overlay film screen multiply blend mix photos video",
                  isEnabled: any && !allLocked && layers.allSatisfy { $0.isMedia && !$0.isEmptyImageSlot }
                      && !layers.compactMap { $0.imageProperties.seamBlend }.contains(where: \.isExposure), run: send("doubleExpose")),
            .init(id: "shuffle", title: "Shuffle Photos", group: .edit, symbol: "shuffle", keywords: "swap mix random",
                  isEnabled: Set(activeLayers.filter { $0.visible && $0.isMedia }.compactMap { $0.style?.image?.assetID }).count > 1, run: send("shufflePhotos")),
            .init(id: "rename", title: "Rename Layer", group: .edit, symbol: "pencil", isEnabled: layer != nil, run: { self.show("rename") }),

            .init(id: "front", title: "Bring to Front", group: .arrange, symbol: "square.3.layers.3d.top.filled", shortcut: "⌥⌘]", isEnabled: canRise, run: send("order", ["value": "front"])),
            .init(id: "forward", title: "Bring Forward", group: .arrange, symbol: "square.2.layers.3d.top.filled", shortcut: "⌘]", isEnabled: canRise, run: send("order", ["value": "forward"])),
            .init(id: "backward", title: "Send Backward", group: .arrange, symbol: "square.2.layers.3d.bottom.filled", shortcut: "⌘[", isEnabled: canSink, run: send("order", ["value": "backward"])),
            .init(id: "back", title: "Send to Back", group: .arrange, symbol: "square.3.layers.3d.bottom.filled", shortcut: "⌥⌘[", isEnabled: canSink, run: send("order", ["value": "back"])),
        ]
        let aligns = [
            ("left", "Align to Slide Left", "Align Left", "align.horizontal.left"),
            ("center", "Center Horizontally on Slide", "Center Horizontally", "align.horizontal.center"),
            ("right", "Align to Slide Right", "Align Right", "align.horizontal.right"),
            ("top", "Align to Slide Top", "Align Top", "align.vertical.top"),
            ("middle", "Center Vertically on Slide", "Center Vertically", "align.vertical.center"),
            ("bottom", "Align to Slide Bottom", "Align Bottom", "align.vertical.bottom"),
        ]
        commands += aligns.map { edge, title, _, symbol in
            .init(id: "align-\(edge)", title: title, group: .arrange, symbol: symbol, isEnabled: unlocked, run: send("align", ["value": edge, "toSlide": true]))
        }
        commands += aligns.map { edge, _, title, symbol in
            .init(id: "selection-align-\(edge)", title: title, group: .arrange, symbol: symbol, isEnabled: units >= 2 && unlocked, run: send("align", ["value": edge, "toSlide": false]))
        }
        commands += [
            .init(id: "group", title: "Group Layers", group: .arrange, symbol: "square.3.layers.3d", shortcut: "⌘G", isEnabled: units >= 2, run: send("group")),
            .init(id: "ungroup", title: "Ungroup Layers", group: .arrange, symbol: "square.3.layers.3d.slash", shortcut: "⇧⌘G", isEnabled: grouped, run: send("ungroup")),
            .init(id: "distribute-horizontal", title: "Distribute Horizontally", group: .arrange, symbol: "distribute.horizontal", isEnabled: units >= 3 && unlocked, run: send("distribute", ["value": "horizontal"])),
            .init(id: "distribute-vertical", title: "Distribute Vertically", group: .arrange, symbol: "distribute.vertical", isEnabled: units >= 3 && unlocked, run: send("distribute", ["value": "vertical"])),

            .init(id: "new-slide", title: "New Slide", group: .slide, symbol: "plus.rectangle", shortcut: "⇧⌘N", run: send("addSlide")),
            .init(id: "dup-slide", title: "Duplicate Slide", group: .slide, symbol: "plus.rectangle.on.rectangle", shortcut: "⇧⌘D", run: send("duplicateSlide")),
            .init(id: "del-slide", title: "Delete Slide", group: .slide, symbol: "trash", isEnabled: count > 1, run: send("deleteSlide")),
            .init(id: "prev-slide", title: "Previous Slide", group: .slide, symbol: "chevron.left", shortcut: "⌥⌘←", isEnabled: index > 0, run: send("slide", ["value": index - 1])),
            .init(id: "next-slide", title: "Next Slide", group: .slide, symbol: "chevron.right", shortcut: "⌥⌘→", isEnabled: index < count - 1, run: send("slide", ["value": index + 1])),
            .init(id: "move-left", title: "Move Slide Left", group: .slide, symbol: "arrow.left", shortcut: "⌃⌥⌘←", isEnabled: index > 0, run: send("moveSlide", ["value": -1])),
            .init(id: "move-right", title: "Move Slide Right", group: .slide, symbol: "arrow.right", shortcut: "⌃⌥⌘→", isEnabled: index < count - 1, run: send("moveSlide", ["value": 1])),
            .init(id: "bg-all", title: "Apply Background to All Slides", group: .slide, symbol: "square.grid.3x1.below.line.grid.1x2", keywords: "color colour", isEnabled: count > 1, run: send("backgroundAll")),

            .init(id: "zoom-in", title: "Zoom In", group: .view, symbol: "plus.magnifyingglass", shortcut: "⌘+", run: send("zoomIn")),
            .init(id: "zoom-out", title: "Zoom Out", group: .view, symbol: "minus.magnifyingglass", shortcut: "⌘−", run: send("zoomOut")),
            .init(id: "zoom-fit", title: "Zoom to Fit", group: .view, symbol: "arrow.up.left.and.down.right.magnifyingglass", shortcut: "⌘9", run: send("fit")),
            .init(id: "zoom-100", title: "Actual Size", group: .view, symbol: "1.magnifyingglass", shortcut: "⌘0", run: send("zoom", ["value": 1])),
            .init(id: "play", title: state.playing ? "Pause Videos" : "Play Videos", group: .view, symbol: state.playing ? "pause.fill" : "play.fill", isEnabled: state.hasVideo, run: send("play")),
            .init(id: "phone-preview", title: "Phone Preview", group: .view, symbol: "iphone", shortcut: "P", keywords: "feed story profile grid crop", run: send("phonePreview")),
            .init(id: "fullscreen-preview", title: "Full-Screen Preview", group: .view, symbol: "arrow.up.left.and.arrow.down.right", shortcut: "⇧⌥⌘P", run: send("fullScreenPreview")),
            .init(id: "inspector", title: showsInspector ? "Hide Inspector" : "Show Inspector", group: .view, symbol: "sidebar.trailing", shortcut: "⌥⌘I", run: { self.show("inspector") }),
            .init(id: "layers", title: "Show Layers", group: .view, symbol: "square.3.layers.3d", shortcut: "⌥⌘L", run: { self.show("layers") }),

            .init(id: "export-carousel", title: "Export Carousel…", group: .export, symbol: "square.and.arrow.down.on.square", shortcut: "⇧⌘E", keywords: "zip instagram download png mp4", isEnabled: !exporting, run: send("export")),
            .init(id: "export-slide", title: "Export Slide…", group: .export, symbol: "square.and.arrow.down", shortcut: "⌥⇧⌘E", keywords: "image png save", isEnabled: !exporting, run: send("exportSlide")),
            .init(id: "share", title: "Share Carousel…", group: .export, symbol: "square.and.arrow.up", keywords: "airdrop messages", isEnabled: !exporting, run: send("share")),

            .init(id: "check-updates", title: "Check for Updates…", group: .app, symbol: "arrow.down.circle", keywords: "update upgrade version release", run: {
                Preferences.register()
                wireUpdater()
                UpdateController.shared.checkManually()
            }),
        ]
        commands += StudioSidebarTab.allCases.enumerated().map { n, panel in
            .init(id: "panel-\(panel.rawValue)", title: "Show \(panel.title)", group: .panels, symbol: panel.symbol, shortcut: "⌘\(n + 1)", run: { self.show(panel.rawValue) })
        }
        commands += CanvasFormat.presets.filter { $0 != canvasFormat }.map { format in
            .init(id: "format-\(format.name)", title: "Change Format to \(format.name)", group: .slide, symbol: "aspectratio", keywords: "canvas size \(format.dimensions)", run: { self.setFormat(format) })
        }
        commands += GridTemplate.all.map { template in
            .init(id: "grid-\(template.id)", title: "Apply Grid · \(template.name)", group: .grids, symbol: "square.grid.2x2", keywords: "layout template collage", run: { self.applyGrid(template) })
        }
        return commands
    }
}

struct CommandPaletteOverlay: View {
    @Bindable var palette: StudioPalette
    @FocusState private var focused: Bool

    var body: some View {
        let results = palette.results
        ZStack(alignment: .top) {
            Color.black.opacity(0.08)
                .ignoresSafeArea()
                .onTapGesture { palette.close() }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search commands", text: $palette.query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($focused)
                    Text("esc").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .frame(height: 50)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            if results.isEmpty {
                                Text("No matching commands").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 28)
                            }
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, command in
                                if index == 0 || results[index - 1].group != command.group {
                                    Text(command.group.rawValue.uppercased())
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.top, index == 0 ? 4 : 10)
                                        .padding(.bottom, 2)
                                }
                                row(command, highlighted: index == palette.active)
                                    .id(command.id)
                                    .onHover { if $0 { palette.active = index } }
                                    .onTapGesture { palette.run(command) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: palette.active) { _, value in
                        if results.indices.contains(value) { proxy.scrollTo(results[value].id) }
                    }
                }
            }
            .frame(width: 560)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
            .padding(.top, 70)
        }
        .onAppear { focused = true }
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ command: PaletteCommand, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: command.symbol)
                .frame(width: 20)
                .foregroundStyle(highlighted ? .white : .secondary)
            Text(command.title)
            Spacer()
            if let shortcut = command.shortcut {
                Text(shortcut).font(.callout).monospacedDigit().foregroundStyle(highlighted ? .white.opacity(0.85) : .secondary)
            }
        }
        .foregroundStyle(highlighted ? .white : .primary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(highlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)))
        .contentShape(Rectangle())
    }
}
