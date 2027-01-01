import AppKit
import SwiftUI

// The editor's state as Rust last described it. Rust owns the document: panels read this
// and send commands, and never change it themselves. What changes while the user zooms or drags is
// kept apart, so the panels that don't show it stay still.
struct StudioState: Decodable, Equatable {
    struct SlideInfo: Decodable, Equatable, Identifiable {
        var id: String
        /// Describes the slide's pixels. Thumbnails redraw when it changes.
        var request: String
        var animated: Bool
        var layers: Int
        var backgroundValue: Background?
        var grid: SlideGrid?

        private enum CodingKeys: String, CodingKey {
            case id, request, animated, layers, backgroundValue, grid
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            request = try c.decode(String.self, forKey: .request)
            animated = (try? c.decodeIfPresent(Bool.self, forKey: .animated)) ?? false
            layers = (try? c.decodeIfPresent(Int.self, forKey: .layers)) ?? 0
            // Optional so older payloads without backgroundValue still decode.
            backgroundValue = (try? c.decodeIfPresent(Background.self, forKey: .backgroundValue)) ?? nil
            grid = (try? c.decodeIfPresent(SlideGrid.self, forKey: .grid)) ?? nil
        }

        var background: Background { backgroundValue ?? .white }
    }

    struct LayerInfo: Decodable, Equatable, Identifiable {
        struct Blend: Decodable, Equatable {
            /// The overlap as a fraction of the smaller photo, and whether it can change.
            var overlap: Double
            var canOverlap: Bool
        }
        var id: String
        var name: String
        /// "image", "video", "text" or "shape".
        var kind: String
        var path: String
        var slide: Int
        var x, y, width, height, rotation, opacity, crop, cropX, cropY: Double
        var locked: Bool
        var visible: Bool
        var blend: Blend?
        /// Full flat layer JSON decoded with the app's own `Layer` type (nil for old payloads).
        var style: Layer?

        private enum CodingKeys: String, CodingKey {
            case id, name, kind, path, slide, x, y, width, height, rotation, opacity
            case crop, cropX, cropY, locked, visible, blend, style
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "shape"
            path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
            slide = (try? c.decodeIfPresent(Int.self, forKey: .slide)) ?? 0
            x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0
            y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0
            width = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 100
            height = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? 100
            rotation = (try? c.decodeIfPresent(Double.self, forKey: .rotation)) ?? 0
            opacity = (try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? 1
            crop = (try? c.decodeIfPresent(Double.self, forKey: .crop)) ?? 1
            cropX = (try? c.decodeIfPresent(Double.self, forKey: .cropX)) ?? 0
            cropY = (try? c.decodeIfPresent(Double.self, forKey: .cropY)) ?? 0
            // Tolerate missing or unrecognized style JSON so older payloads still decode.
            let decodedStyle = (try? c.decodeIfPresent(Layer.self, forKey: .style)) ?? nil
            style = decodedStyle
            locked = (try? c.decodeIfPresent(Bool.self, forKey: .locked)) ?? decodedStyle?.locked ?? false
            visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? decodedStyle?.visible ?? true
            blend = (try? c.decodeIfPresent(Blend.self, forKey: .blend)) ?? nil
        }

        var isMedia: Bool { kind == "image" || kind == "video" }
        var textProperties: TextProperties { style?.text ?? TextProperties(text: "") }
        var shapeProperties: ShapeProperties { style?.shape ?? ShapeProperties(shape: .rect) }
        var imageProperties: ImageProperties {
            style?.image ?? ImageProperties(cropOffsetX: cropX, cropOffsetY: cropY, cropScale: crop)
        }
        var shadow: Shadow? { style?.shadow }
        var shapeKind: ShapeKind { style?.shape?.shape ?? .rect }
        var isEmptyImageSlot: Bool { isMedia && path.isEmpty && style?.image?.assetID == nil }
    }

    struct MediaInfo: Decodable, Equatable, Identifiable {
        var id: String
        var name: String
        var path: String
        var video: Bool
        /// How many layers and slide backgrounds show it.
        var uses: Int
        var size: [Double] = []
        var mime = ""
        var duration = 0.0
        var bytes = 0
        /// Copied into the project by an older version, with no original to link to.
        var copied = false
        /// Its identifier, when it's linked to the Photos library.
        var photo: String?
        /// The linked file, when it's linked to one.
        var original: String?
        /// "stored", "linked", "missing" or "notSaved".
        var storage = "stored"

        var used: Bool { uses > 0 }
        var pixels: CGSize { size.count == 2 ? CGSize(width: size[0], height: size[1]) : .zero }
        var isVideoClip: Bool {
            video && !mime.hasPrefix("image/") && !mime.contains("gif")
                && (path.isEmpty || !StudioRenderer.isImage(path))
        }
    }

    var name = "Untitled"
    var format = "IG Portrait"
    var width = 1080.0
    var height = 1350.0
    var active = 0
    var selected: String?
    var selection: [String] = []
    var cropping: String?
    var trimming: String?
    var playing = false
    var hasVideo = false
    var canUndo = false
    var canRedo = false
    var busy = false
    var edited = false
    /// The latest message, or empty.
    var message = ""
    /// How the selected text box is sized: "auto", "fixed" or "shrink".
    var textBox: String?
    /// Joins whose photos are being matched.
    var matching: [String] = []
    /// What the selected photo can blend into, nearest first.
    var blendsWith: [String] = []
    /// The gradient that runs through every slide, if their backgrounds make one.
    var continued: Background?
}

private struct StudioUpdate: Decodable {
    var state: StudioState
    var zoom: Double
    /// Missing when the document hasn't changed since the last update, such as while zooming.
    var layers: [StudioState.LayerInfo]?
}

/// The selected layer's position, size and angle. Separate properties ensure SwiftUI only re-evaluates the tiny leaf view showing each number,
/// never the inspector Form, filmstrip, sidebar or toolbar.
@MainActor @Observable final class StudioLiveGeometry {
    var x: Double = 0
    var y: Double = 0
    var width: Double = 0
    var height: Double = 0
    var rotation: Double = 0

    func update(x: Double, y: Double, width: Double, height: Double, rotation: Double) {
        if self.x != x { self.x = x }
        if self.y != y { self.y = y }
        if self.width != width { self.width = width }
        if self.height != height { self.height = height }
        if self.rotation != rotation { self.rotation = rotation }
    }
}

enum StudioSidebarTab: String, CaseIterable, Identifiable {
    case media, grids, text, shapes, background
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle"
        case .grids: "square.grid.2x2"
        case .text: "textformat"
        case .shapes: "square.on.circle"
        case .background: "paintpalette"
        }
    }
}

@MainActor @Observable final class StudioModel {
    /// The model of every open editor window, by the number Rust gave it.
    private(set) static var open: [UInt64: StudioModel] = [:]
    let id: UInt64
    let live = StudioLiveGeometry()
    @ObservationIgnored private(set) lazy var export = StudioExportController(self)
    var state = StudioState()
    var zoom = 1.0
    var layers: [StudioState.LayerInfo] = []
    var slides: [StudioState.SlideInfo] = []
    var media: [StudioState.MediaInfo] = []
    var showsInspector = true
    var columns = NavigationSplitViewVisibility.all
    var sidebarTab: StudioSidebarTab = .media
    enum InspectorTab: Hashable { case design, layers }
    var inspectorTab: InspectorTab = .design
    /// A layer whose name the inspector should start editing.
    var renameRequest: String?
    /// The command palette, while it's open.
    var palette: StudioPalette?
    /// Earlier versions of the project, while they're being shown.
    var versions: [StudioVersion]?
    /// Asking for the project's new name.
    var isRenaming = false
    /// The toolbar's Share button, which the share menu opens from.
    @ObservationIgnored weak var shareAnchor: NSView?
    /// The selected photo frame, which clicking media fills. Kept apart from the layers so the
    /// library only redraws when it changes.
    private(set) var frame: Frame?
    struct Frame: Equatable {
        var id, name: String
        var asset: String?
        var empty: Bool
    }
    /// How the sidebar orders and filters media. The project keeps its own order.
    var mediaSort: MediaSortOrder = .imported
    var mediaOrientations: Set<MediaOrientation> = []
    @ObservationIgnored var order: MediaOrder?
    var gridGap: Double = 0
    var gridMargin: Double = 0
    var gridLinked = false
    /// The part of the canvas no panel covers, and the floating panels over it, in window
    /// points from the top left. Clicks inside the first and outside the rest go to GPUI.
    @ObservationIgnored var canvas = CGRect.zero
    @ObservationIgnored var floating: [String: CGRect] = [:]
    @ObservationIgnored var reported: [CGFloat] = []
    @ObservationIgnored var callback: (@convention(c) (UInt64, UnsafePointer<CChar>) -> Void)?
    /// Where files being dragged over the canvas were last.
    @ObservationIgnored var hoverPoint: CGPoint?
    /// The General settings Rust was last told.
    @ObservationIgnored var preferences: [String: Bool] = [:]
    @ObservationIgnored weak var preview: StudioPhonePreviewWindow?
    @ObservationIgnored private var closing: Any?
    /// Text on the canvas is being typed, so keys are for it.
    @ObservationIgnored var typing = false
    /// Quitting has to wait for something in this window.
    @ObservationIgnored var unfinished = false
    @ObservationIgnored weak var window: NSWindow?
    /// Watches keys for the window the panels are in.
    @ObservationIgnored var keys: Any?
    /// GPUI's own view, which handles the editor's keys.
    @ObservationIgnored weak var editor: NSView?

    private init(_ id: UInt64) { self.id = id }

    /// Starts keeping what one window shows.
    static func make(_ id: UInt64) { open[id] = StudioModel(id) }

    /// The model of the window GPUI's view is in.
    static func of(_ canvas: NSView) -> StudioModel? { open.values.first { $0.editor === canvas } }

    func attach(to window: NSWindow, canvas: NSView, _ callback: @escaping @convention(c) (UInt64, UnsafePointer<CChar>) -> Void) {
        (self.window, editor, self.callback) = (window, canvas, callback)
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .smartMagnify]) { [weak self] event in
            MainActor.assumeIsolated {
                // `take` returns nil for a key it handled. Falling back to the event would type it twice.
                guard let self else { return event }
                return self.take(event)
            }
        }
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// Lets go of everything the window had. Changes that weren't kept go with it, so they don't hold up quitting.
    func close() {
        guard Self.open.removeValue(forKey: id) != nil else { return }
        preview?.close()
        palette = nil
        callback = nil
        if let keys { NSEvent.removeMonitor(keys) }
        if let closing { NotificationCenter.default.removeObserver(closing) }
        (keys, closing) = (nil, nil)
        ThumbnailStore.shared.setPaused(false, for: id)
        if Self.open.isEmpty { StudioRenderer.forget() }
    }

    var selectedLayer: StudioState.LayerInfo? { layers.first { $0.id == state.selected } }
    var trimmingLayer: StudioState.LayerInfo? {
        guard let id = state.trimming, let layer = layers.first(where: { $0.id == id }), canTrim(layer) else { return nil }
        return layer
    }

    func media(for layer: StudioState.LayerInfo) -> StudioState.MediaInfo? {
        let assetID = layer.style?.image?.assetID
        return media.first { assetID != nil && $0.id == assetID }
            ?? media.first { !layer.path.isEmpty && $0.path == layer.path }
    }

    func canTrim(_ layer: StudioState.LayerInfo) -> Bool {
        guard layer.kind == "video", !layer.isEmptyImageSlot else { return false }
        if let item = media(for: layer) { return item.isVideoClip }
        return !layer.path.isEmpty && !StudioRenderer.isImage(layer.path)
    }

    func clipStart(for layer: StudioState.LayerInfo) -> Double {
        guard canTrim(layer), let trim = layer.imageProperties.trim else { return 0 }
        return ClipRange(trim, duration: media(for: layer)?.duration ?? 0).start
    }
    var selectedLayers: [StudioState.LayerInfo] {
        let ids = Set(state.selection)
        return ids.isEmpty ? [] : layers.filter { ids.contains($0.id) }
    }
    var hasMultipleSelection: Bool { selectedLayers.count > 1 }
    /// Front to back, as a layers list shows them.
    var activeLayers: [StudioState.LayerInfo] { layers.filter { $0.slide == state.active }.reversed() }
    var activeSlide: StudioState.SlideInfo? { slides.indices.contains(state.active) ? slides[state.active] : nil }
    var isEditingText: Bool { window?.firstResponder is NSText }
    var canvasFormat: CanvasFormat {
        CanvasFormat(name: state.format, width: state.width, height: state.height)
    }

    func liveGrid(slide index: Int) -> LiveGrid? {
        guard slides.indices.contains(index),
              let grid = slides[index].grid,
              let template = GridTemplate.template(id: grid.templateId) else { return nil }
        let cells = template.layout(format: canvasFormat, gap: grid.gap, margin: grid.margin)
        let detached = Set(grid.detachedSlotIds ?? [])
        let slideLayers = layers.filter { $0.slide == index }
        var live = 0, moved = 0
        for (i, id) in grid.slotIds.enumerated() where i < cells.count {
            guard let layer = slideLayers.first(where: { $0.id == id }) else { continue }
            live += 1
            let matches = abs(layer.x - cells[i].minX) <= 0.5
                && abs(layer.y - cells[i].minY) <= 0.5
                && abs(layer.width - cells[i].width) <= 0.5
                && abs(layer.height - cells[i].height) <= 0.5
            if detached.contains(id) || !matches { moved += 1 }
        }
        return live > 0 ? LiveGrid(grid: grid, template: template, movedSlots: moved) : nil
    }

    var gridSlideCount: Int { slides.indices.filter { liveGrid(slide: $0) != nil }.count }

    func findFrame() {
        let layer = state.selection.count == 1 ? selectedLayer.flatMap { $0.isMedia ? $0 : nil } : nil
        let now = layer.map { Frame(id: $0.id, name: $0.name, asset: $0.imageProperties.assetID, empty: $0.isEmptyImageSlot) }
        if now != frame { frame = now }
    }

    func focusEditor() {
        if let editor, window?.firstResponder !== editor { window?.makeFirstResponder(editor) }
    }

    func send(_ command: String, _ arguments: [String: Any] = [:]) {
        var message = arguments
        message["command"] = command
        guard JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        String(decoding: data, as: UTF8.self).withCString { callback?(id, $0) }
        if !["insets", "dropHover", "dropExit", "dismiss", "beginTrim", "preferences", "editText"].contains(command), !isEditingText { focusEditor() }
    }

    /// Changes one number on a layer. Repeated changes to the same field make one undo step.
    func set(_ layer: String, _ field: String, _ value: Double) {
        guard value.isFinite else { return }
        send("set", ["layer": layer, "field": field, "value": value])
    }

    /// Updates flat Layer JSON style keys on a layer. Use `NSNull()` to remove a key.
    func style(_ layer: String, _ values: [String: Any]) {
        send("style", ["layer": layer, "values": values])
    }

    /// Sets the active slide's background using the app's own `Background` JSON format.
    func setBackground(_ background: Background, slide: String? = nil) {
        guard let encoded = encodeJSONValue(background) else { return }
        var arguments = ["value": encoded]
        if let slide { arguments["slide"] = slide }
        send("background", arguments)
    }

    func setFormat(_ format: CanvasFormat) {
        send("setFormat", ["name": format.name, "width": format.width, "height": format.height])
    }

    func applyGrid(_ template: GridTemplate) {
        send("applyGrid", ["template": template.id, "gap": gridGap, "margin": gridMargin, "linked": gridLinked])
    }

    /// Whether a point, in window points from the top left, is on the canvas and not on a panel over it.
    func overCanvas(_ p: CGPoint) -> Bool {
        canvas.contains(p) && !floating.values.contains { $0.contains(p) }
    }

    func reportInsets() {
        guard let size = window?.contentView?.bounds.size,
              canvas.width > 200, canvas.height > 200 else { return }
        let bottom = floating["filmstrip"].map { size.height - $0.minY + 4 } ?? 0
        guard bottom >= 0, bottom < size.height * 0.5 else { return }
        let insets = [canvas.minX, canvas.minY, size.width - canvas.maxX, bottom].map { $0.rounded() }
        guard insets != reported else { return }
        reported = insets
        send("insets", ["value": insets])
    }
}

private struct StudioRoot: View {
    @Bindable var model: StudioModel

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columns) {
            StudioSidebarContainer(model: model)
                .navigationSplitViewColumnWidth(min: 250, ideal: 276, max: 380)
        } detail: {
            GeometryReader { geometry in
                let insets = geometry.safeAreaInsets
                let frame = geometry.frame(in: .global)
                Color.clear
                    .onChange(of: frame, initial: true) {
                        model.canvas = frame
                        model.reportInsets()
                    }
                    .onChange(of: insets) { model.reportInsets() }
            }
            .overlay(alignment: .bottom) {
                StudioFilmstripContainer(model: model)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        model.floating["filmstrip"] = $0
                        model.reportInsets()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
            .overlay(alignment: .top) {
                StudioBannerContainer(model: model)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.floating["banner"] = $0 }
                    .padding(.top, 10)
            }
            .inspector(isPresented: $model.showsInspector) {
                StudioInspector(model: model)
                    .inspectorColumnWidth(min: 270, ideal: 296, max: 400)
            }
        }
        .overlay {
            if let palette = model.palette { CommandPaletteOverlay(palette: palette) }
        }
        .toolbar { StudioToolbar(model: model) }
        .navigationTitle(model.state.name)
        .navigationSubtitle("\(model.state.format) · \(model.slides.count) slide\(model.slides.count == 1 ? "" : "s")")
        .sheet(isPresented: Binding(
            get: { model.export.state != nil },
            set: { if !$0 { model.export.cancel() } }
        )) {
            StudioExportProgressSheet(controller: model.export)
        }
        .sheet(item: Binding(
            get: { model.trimmingLayer },
            set: { if $0 == nil, model.state.trimming != nil { model.send("endTrim") } }
        )) { layer in
            TrimSheet(model: model, layer: layer)
        }
        .sheet(isPresented: Binding(get: { model.versions != nil }, set: { if !$0 { model.versions = nil } })) {
            VersionsSheet(model: model, versions: model.versions ?? [])
        }
        .sheet(isPresented: Binding(get: { model.isRenaming }, set: { model.isRenaming = $0 })) {
            RenameSheet(model: model)
        }
        .environment(model)
    }
}

// Thin containers isolate each panel's observation to only the values it displays.
private struct StudioSidebarContainer: View {
    var model: StudioModel
    var body: some View {
        StudioSidebar(model: model)
    }
}

private struct StudioFilmstripContainer: View {
    var model: StudioModel
    var body: some View {
        let state = model.state
        let ratio = state.height > 0 ? state.width / state.height : 0.8
        StudioFilmstrip(slides: model.slides, active: state.active, name: state.name, aspectRatio: ratio) { cmd, args in
            model.send(cmd, args)
        }
    }
}

private struct StudioBannerContainer: View {
    var model: StudioModel
    var body: some View {
        let export = model.export
        let updater = UpdateController.shared
        VStack(spacing: 8) {
            if let notice = export.notice {
                StudioBanner(
                    message: notice.message,
                    busy: false,
                    isError: notice.isError,
                    actionTitle: notice.revealURL != nil ? "Show in Finder" : nil,
                    onAction: notice.revealURL.map { url in
                        { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    },
                    onDismiss: { export.dismissNotice() }
                )
            } else if !model.state.message.isEmpty {
                let state = model.state
                StudioBanner(message: state.message, busy: state.busy) { model.send("dismiss") }
            } else if let release = updater.bannerRelease {
                StudioBanner(
                    message: "Open-SCRL \(release.version.description) is available",
                    busy: false,
                    symbol: "arrow.down.circle.fill",
                    autoDismiss: false,
                    actionTitle: "View Update",
                    onAction: {
                        wireUpdater()
                        updater.showWindow()
                    },
                    onDismiss: { updater.dismissBanner() }
                )
            }
            if model.state.cropping != nil {
                HStack(spacing: 8) {
                    Image(systemName: "crop")
                    Text("Drag to reposition · Scroll to zoom · Return to finish")
                    Button("Done") { model.send("endCrop") }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                }
                .font(.callout)
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: model.state.cropping)
    }
}

/// Panels over the GPUI canvas. Mouse events nothing here covers fall through to it.
private final class StudioHost: NSHostingView<StudioRoot> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let model = rootView.model
        let p = CGPoint(x: point.x, y: (superview?.bounds.height ?? bounds.height) - point.y)
        // The palette covers everything, so a click anywhere else closes it.
        if model.palette != nil { return super.hitTest(point) }
        // Leave the split dividers' few points to AppKit.
        if model.canvas.insetBy(dx: 5, dy: 0).contains(p), !model.floating.values.contains(where: { $0.contains(p) }) { return nil }
        return super.hitTest(point)
    }

    // Events come here when no panel used them. NSHostingView would hand them to GPUI, so a
    // click on a label in the sidebar would reach the slide behind it.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseMoved(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
}

/// Configures window appearance and canvas color space right at window creation so attaching
/// SwiftUI panels later doesn't trigger a full window re-theme or titlebar relayout.
@MainActor @_cdecl("studio_prepare_window")
public func studioPrepareWindow(_ id: UInt64, _ view: UnsafeMutableRawPointer) {
    StudioModel.make(id)
    let canvas = Unmanaged<NSView>.fromOpaque(view).takeUnretainedValue()
    (canvas.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    guard let window = canvas.window else { return }
    window.titleVisibility = .visible
    window.titlebarAppearsTransparent = false
    window.appearance = NSAppearance(named: .darkAqua)
}

/// Pauses or resumes panel thumbnail queues so panels can attach populated without competing
/// with the first slide's sharp decode.
@MainActor @_cdecl("studio_thumbnails")
public func studioThumbnails(_ id: UInt64, _ enabled: Bool) {
    ThumbnailStore.shared.setPaused(!enabled, for: id)
}

@MainActor @_cdecl("studio_unfinished")
public func studioUnfinished(_ id: UInt64, _ unfinished: Bool) { StudioModel.open[id]?.unfinished = unfinished }

/// The window closed, or never got as far as showing its panels.
@MainActor @_cdecl("studio_detach")
public func studioDetach(_ id: UInt64) {
    // Closing the phone preview calls back into GPUI, which is still closing the window.
    DispatchQueue.main.async { StudioModel.open[id]?.close() }
}

/// Adds the panels to GPUI's window. `callback` receives the window and each command as JSON, on the main thread.
@MainActor @_cdecl("studio_attach")
public func studioAttach(_ id: UInt64, _ view: UnsafeMutableRawPointer, _ callback: @convention(c) (UInt64, UnsafePointer<CChar>) -> Void) {
    let canvas = Unmanaged<NSView>.fromOpaque(view).takeUnretainedValue()
    guard let model = StudioModel.open[id], let window = canvas.window, let content = window.contentView else { return }
    Preferences.register()
    model.attach(to: window, canvas: canvas, callback)
    // The canvas holds sRGB values. Saying so makes it match the exports on every display.
    (canvas.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    if window.titleVisibility != .visible { window.titleVisibility = .visible }
    if window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = false }
    if window.appearance?.name != .darkAqua { window.appearance = NSAppearance(named: .darkAqua) }
    CanvasDropHandler.install(on: canvas)
    let host = StudioHost(rootView: StudioRoot(model: model))
    host.sceneBridgingOptions = [.toolbars, .title]
    host.sizingOptions = []
    host.frame = content.bounds
    host.autoresizingMask = [.width, .height]
    content.addSubview(host)
    studioInstallQuitGuard()
    PreferenceSync.start(model)
    ExportActivity.shared.configureNotifications()
}

private extension StudioModel {
    /// Handles an event meant for this window or its sheet, or gives it back for the app to handle.
    func take(_ event: NSEvent) -> NSEvent? {
        guard let window else { return event }
        if event.type == .smartMagnify {
            if event.window === window { toggleZoom(event) }
            return event
        }
        if event.window === window { return handle(event) ? nil : event }
        if let sheet = window.attachedSheet, event.window === sheet { return handleSheetKey(event, sheet: sheet, trimming: state.trimming != nil) ? nil : event }
        return event
    }

    /// A two-finger double-tap on the canvas, which GPUI doesn't report.
    func toggleZoom(_ event: NSEvent) {
        guard palette == nil, let height = window?.contentView?.bounds.height else { return }
        let p = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
        guard overCanvas(p) else { return }
        send("zoomToggle", ["x": p.x, "y": p.y])
    }

    /// Runs before menus see a key. They include bare keys such as Delete, which belong to a text
    /// field while one is being edited.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if typing, let editor, window?.firstResponder === editor {
            guard !flags.contains(.command) else { return false }
            editor.keyDown(with: event)
            return true
        }
        let text = window?.firstResponder as? NSText
        if let palette, flags.isEmpty, (text as? NSTextView)?.hasMarkedText() != true, palette.take(event) { return true }
        guard let text else { return false }
        return studioTextKey(event, in: text)
    }
}

/// Gives a text field its keys before menus see them.
@MainActor func studioTextKey(_ event: NSEvent, in text: NSText) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let key = event.charactersIgnoringModifiers?.lowercased()
    guard flags.contains(.command) else {
        text.keyDown(with: event)
        return true
    }
    let action: Selector? = switch (key, flags) {
    case ("x", .command): #selector(NSText.cut(_:))
    case ("c", .command): #selector(NSText.copy(_:))
    case ("v", .command): #selector(NSText.paste(_:))
    case ("a", .command): #selector(NSText.selectAll(_:))
    case ("z", .command): Selector(("undo:"))
    case ("z", [.command, .shift]): Selector(("redo:"))
    default: nil
    }
    guard let action else { return false }
    NSApp.sendAction(action, to: nil, from: nil)
    return true
}

/// Keeps text-field shortcuts in an attached sheet, and blocks canvas shortcuts like Cmd-Z or
/// Delete from leaking to the main menu while the trimmer is open.
@MainActor private func handleSheetKey(_ event: NSEvent, sheet: NSWindow, trimming: Bool) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if sheet.firstResponder is NSText {
        guard flags.contains(.command) else { return false }
        let action: Selector? = switch (key, flags) {
        case ("x", .command): #selector(NSText.cut(_:))
        case ("c", .command): #selector(NSText.copy(_:))
        case ("v", .command): #selector(NSText.paste(_:))
        case ("a", .command): #selector(NSText.selectAll(_:))
        case ("z", .command): Selector(("undo:"))
        case ("z", [.command, .shift]): Selector(("redo:"))
        default: nil
        }
        guard let action else { return false }
        NSApp.sendAction(action, to: nil, from: nil)
        return true
    }
    guard trimming else { return false }
    if (key == "z" && (flags == .command || flags == [.command, .shift]))
        || (flags.isEmpty && (event.keyCode == 51 || event.keyCode == 117)) {
        return true
    }
    return false
}

@MainActor @_cdecl("studio_focus_canvas")
public func studioFocusCanvas(_ id: UInt64) { StudioModel.open[id]?.focusEditor() }

@MainActor @_cdecl("studio_typing")
public func studioTyping(_ id: UInt64, _ on: Bool) { StudioModel.open[id]?.typing = on }

@MainActor @_cdecl("studio_update")
public func studioUpdate(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ length: Int) {
    guard let model = StudioModel.open[id] else { return }
    do {
        let update = try JSONDecoder().decode(StudioUpdate.self, from: Data(bytes: json, count: length))
        if let layers = update.layers, layers != model.layers { model.layers = layers }
        if update.zoom != model.zoom { model.zoom = update.zoom }
        if update.state != model.state { model.state = update.state }
        model.findFrame()
        // Reset live geometry to the committed values from Rust.
        if let selected = update.state.selected,
           let layer = model.layers.first(where: { $0.id == selected }) {
            model.live.update(
                x: layer.x, y: layer.y, width: layer.width, height: layer.height, rotation: layer.rotation
            )
        }
    } catch { NSLog("Studio state: %@", String(describing: error)) }
}

@MainActor @_cdecl("studio_slides")
public func studioSlides(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ length: Int) {
    guard let model = StudioModel.open[id] else { return }
    do {
        let slides = try JSONDecoder().decode([StudioState.SlideInfo].self, from: Data(bytes: json, count: length))
        if slides != model.slides { model.slides = slides }
    } catch { NSLog("Studio slides: %@", String(describing: error)) }
}

@MainActor @_cdecl("studio_media")
public func studioMedia(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ length: Int) {
    guard let model = StudioModel.open[id] else { return }
    do {
        let media = try JSONDecoder().decode([StudioState.MediaInfo].self, from: Data(bytes: json, count: length))
        if media != model.media { model.media = media }
    } catch { NSLog("Studio media: %@", String(describing: error)) }
}

/// Saves the app's own window, panels included, for automated checks.
@MainActor @_cdecl("studio_snapshot")
public func studioSnapshot(_ id: UInt64, _ path: UnsafePointer<CChar>) -> Bool {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let window = StudioModel.open[id]?.window,
          let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
          let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: String(cString: path)))) != nil
}
