import AppKit
import CoreImage
import Observation

/// The editor's workspace. Like the web app's Konva stage it is viewport-sized and draws the
/// visible part of the slide deck itself, so memory stays flat at any zoom level. It renders
/// with the shared GPU composition used for export, then draws selection chrome on top.
/// Offscreen drawing and machines without Metal keep the Core Graphics renderer.
final class CanvasView: NSView {
    // MARK: State

    weak var controller: EditorController?
    var contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) {
        didSet { if !NSEdgeInsetsEqual(oldValue, contentInsets) { needsLayout = true } }
    }

    /// View position of deck coordinate (0, 0).
    var origin = CGPoint(x: 40, y: 40)
    let padding: CGFloat = 40
    var renderedZoom: CGFloat = 0
    var handledFocusRequest = -1
    var didInitialFit = false

    enum Handle: Equatable {
        case resize(dx: Int, dy: Int)
        case rotate
    }

    enum Drag {
        case none
        /// Mouse is down on a selected layer. `narrow` narrows the selection to it on a plain click.
        case pending(id: String, start: CGPoint, narrow: Bool)
        /// Moves every unlocked selected layer; `union` is their slide-local bounds at the start.
        case move(ids: [String], slide: Int, bases: [Layer], union: CGRect, start: CGPoint, others: [Layer], duplicated: Bool)
        case resize(id: String, slide: Int, base: Layer, handle: Handle, others: [Layer])
        case rotate(id: String, base: Layer, center: CGPoint, startAngle: Double)
        /// Scales a multi-layer selection from its slide-local bounds `from`.
        case groupResize(slide: Int, bases: [Layer], from: CGRect, handle: Handle, others: [Layer])
        /// Rotates a multi-layer selection around `center` (deck coordinates).
        case groupRotate(slide: Int, bases: [Layer], center: CGPoint, startAngle: Double)
        case crop(id: String, base: Layer, start: CGPoint)
        case pan(start: CGPoint, origin: CGPoint)
        /// Rubber-band selection on one slide, starting at `start` (deck coordinates).
        case marquee(start: CGPoint, slide: Int, base: [String])
        case slideButton(SlideButton)
    }

    var drag: Drag = .none
    var guides: [SnapGuide] = []
    var guideSlideOffset: Double = 0
    /// Equal gaps for the current snap. Clearing them fades the last set out briefly.
    var gapMarkers: [GapMarker] = [] {
        didSet {
            if !gapMarkers.isEmpty { stopGapFade() } else if !oldValue.isEmpty { beginGapFade(oldValue) }
        }
    }
    var fadingGaps: (markers: [GapMarker], offset: Double, start: CFTimeInterval)?
    var gapFadeLink: CADisplayLink?
    var seams: [CGRect] = []
    var hoverLayerID: String?
    var hoverSlideIndex: Int?
    var hoverSlideButton: SlideButton?
    var dropTargetLayerID: String?
    var isDropTargeted = false
    var spaceDown = false
    var textEditor: CanvasTextView?
    let textUndoManager = UndoManager()
    var playbacks: [String: MediaPlayback] = [:]
    var displayLink: CADisplayLink?
    var trackingArea: NSTrackingArea?
    var lastMouseLocation: CGPoint?
    var styledZoom: CGFloat = 0
    /// The rubber band in deck coordinates while dragging on empty canvas.
    var marqueeRect: CGRect?
    /// Guides the current drag last snapped to, so the trackpad taps once per new snap.
    var lastSnapSignature: Set<String> = []
    private var metalSurface: CanvasMetalSurface?
    private let chromeOverlay = CanvasChromeOverlay(frame: .zero)
    /// Internal rendering-state observability for native integration checks.
    var isPresentingMetal: Bool {
        guard let surface = metalSurface else { return false }
        return !surface.isHidden && surface.canPresent && surface.hasPresented
    }
    var completedMetalFrameCount: Int { metalSurface?.completedFrameCount ?? 0 }

    static let guideColor = NSColor(srgbRed: 1, green: 0.231, blue: 0.541, alpha: 1)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        registerForDraggedTypes(Self.dropTypes)
        if let renderer = GPUSceneRenderer.shared {
            let surface = CanvasMetalSurface(renderer: renderer)
            surface.onUnavailable = { [weak self] in
                DispatchQueue.main.async {
                    self?.chromeOverlay.isHidden = true
                    self?.needsDisplay = true
                }
            }
            surface.onReady = { [weak self] in self?.needsDisplay = true }
            metalSurface = surface
            addSubview(surface)
            chromeOverlay.drawChrome = { [weak self] cg in
                guard let self, let controller = self.controller else { return }
                withObservationTracking {
                    _ = controller.document.canvasRevision
                    self.drawAffordances(cg, controller: controller)
                } onChange: { [weak self] in
                    DispatchQueue.main.async { self?.needsDisplay = true }
                }
            }
            addSubview(chromeOverlay)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Coordinates

    var zoom: CGFloat { controller?.zoom ?? 1 }

    func viewPoint(_ m: CGPoint) -> CGPoint { CGPoint(x: origin.x + m.x * zoom, y: origin.y + m.y * zoom) }
    func modelPoint(_ v: CGPoint) -> CGPoint { CGPoint(x: (v.x - origin.x) / zoom, y: (v.y - origin.y) / zoom) }
    func viewRect(_ m: CGRect) -> CGRect {
        CGRect(x: origin.x + m.minX * zoom, y: origin.y + m.minY * zoom, width: m.width * zoom, height: m.height * zoom)
    }

    /// The part of the view not covered by the toolbar, sidebar, inspector or filmstrip.
    var availableRect: CGRect {
        let r = bounds
        return CGRect(x: r.minX + contentInsets.left, y: r.minY + contentInsets.top,
                      width: max(1, r.width - contentInsets.left - contentInsets.right),
                      height: max(1, r.height - contentInsets.top - contentInsets.bottom))
    }

    func deckSize(_ project: Project) -> CGSize {
        CGSize(width: project.deckSize.width * zoom, height: project.deckSize.height * zoom)
    }

    func fitZoom(for project: Project) -> CGFloat {
        let avail = availableRect
        let w = (avail.width - padding * 2) / project.format.width
        let h = (avail.height - padding * 2) / project.format.height
        return clamp(min(w, h), EditorController.minZoom, EditorController.maxZoom)
    }

    func clampOrigin() {
        guard let project = controller?.project else { return }
        let avail = availableRect
        let deck = deckSize(project)
        if deck.width + padding * 2 <= avail.width {
            origin.x = (avail.minX + (avail.width - deck.width) / 2).rounded()
        } else {
            origin.x = clamp(origin.x, avail.maxX - padding - deck.width, avail.minX + padding)
        }
        if deck.height + padding * 2 <= avail.height {
            origin.y = (avail.minY + (avail.height - deck.height) / 2).rounded()
        } else {
            origin.y = clamp(origin.y, avail.maxY - padding - deck.height, avail.minY + padding)
        }
    }

    func centerOnSlide(_ index: Int) {
        guard let project = controller?.project else { return }
        let avail = availableRect
        origin.x = avail.midX - (CGFloat(index) + 0.5) * project.format.width * zoom
        origin.y = avail.midY - project.format.height * zoom / 2
        clampOrigin()
    }

    /// Zooms while keeping the deck point under `anchor` (view coordinates) fixed.
    func zoom(to value: CGFloat, anchor: CGPoint) {
        guard let controller else { return }
        let new = clamp(value, EditorController.minZoom, EditorController.maxZoom)
        let m = modelPoint(anchor)
        controller.setZoom(new)
        renderedZoom = new
        origin = CGPoint(x: anchor.x - m.x * new, y: anchor.y - m.y * new)
        clampOrigin()
        layoutTextEditor()
        needsDisplay = true
    }

    // MARK: Layout & state sync

    override func layout() {
        super.layout()
        if let surface = metalSurface, surface.frame != bounds { surface.frame = bounds }
        if chromeOverlay.frame != bounds { chromeOverlay.frame = bounds }
        guard let controller else { return }
        let project = controller.project
        let fit = fitZoom(for: project)
        if abs(controller.fitZoom - fit) > 0.0001 { controller.fitZoom = fit }
        if controller.zoomFollowsFit || !didInitialFit {
            didInitialFit = bounds.width > 10
            if abs(controller.zoom - fit) > 0.0001 { controller.zoom = fit }
            renderedZoom = fit
            centerOnSlide(controller.selectedSlideIndex)
        } else {
            clampOrigin()
        }
        layoutTextEditor()
        needsDisplay = true
    }

    /// Reacts to editor state changes that need imperative work (called from SwiftUI updates).
    func syncWithController() {
        guard let controller else { return }
        if renderedZoom != controller.zoom {
            let avail = availableRect
            let m = modelPoint(CGPoint(x: avail.midX, y: avail.midY))
            let old = renderedZoom
            renderedZoom = controller.zoom
            if old > 0 {
                origin = CGPoint(x: avail.midX - m.x * controller.zoom, y: avail.midY - m.y * controller.zoom)
            }
            clampOrigin()
            needsDisplay = true
        }
        if handledFocusRequest != controller.slideFocusRequest {
            handledFocusRequest = controller.slideFocusRequest
            if bounds.width > 10 { revealSlide(controller.selectedSlideIndex) }
        }
        syncTextEditor()
        syncPlayback()
        layoutTextEditor()
        // Zooming or revealing a slide moves the deck under a still pointer.
        updateSlideHover(lastMouseLocation)
        needsDisplay = true
    }

    /// Scrolls just enough to show the slide; centers it when it doesn't fit.
    func revealSlide(_ index: Int) {
        guard let project = controller?.project else { return }
        let rect = viewRect(project.viewport(ofSlide: index))
        let avail = availableRect.insetBy(dx: padding / 2, dy: padding / 2)
        if rect.width > avail.width || rect.minX < avail.minX || rect.maxX > avail.maxX {
            centerOnSlide(index)
        }
        clampOrigin()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else { return }
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        metalSurface?.resetAvailability()
        if window != nil { needsLayout = true }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        metalSurface?.resetAvailability()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        guard let controller else {
            metalSurface?.clear()
            chromeOverlay.isHidden = true
            NSColor.underPageBackgroundColor.setFill()
            bounds.fill()
            return
        }
        withObservationTracking {
            _ = controller.document.canvasRevision
            render(cg, controller: controller)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.needsDisplay = true }
        }
    }

    private var workspaceColor: CGColor {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? CGColor(srgbRed: 0.105, green: 0.105, blue: 0.118, alpha: 1)
            : CGColor(srgbRed: 0.905, green: 0.905, blue: 0.918, alpha: 1)
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    /// Core Graphics shadow parameters, in points. A flipped view's shadow offset is not
    /// flipped, so the shadow falls toward the top of the deck.
    static let deckShadowOffset: CGFloat = 10
    static let deckShadowBlur: CGFloat = 30
    private var deckShadowColor: CGColor { CGColor(gray: 0, alpha: isDark ? 0.6 : 0.22) }

    /// What the GPU frame paints around and beneath the slides.
    struct Backdrop {
        var workspace: CGColor
        var shadow: CGColor
        /// Output pixels per view point, for the shadow's offset and blur.
        var pixelsPerPoint: CGFloat
    }

    private func backdrop(pixelsPerPoint: CGFloat) -> Backdrop {
        Backdrop(workspace: workspaceColor, shadow: deckShadowColor, pixelsPerPoint: pixelsPerPoint)
    }

    private func render(_ cg: CGContext, controller: EditorController) {
        let project = controller.project
        let document = controller.document
        let z = zoom
        let accent = NSColor.controlAccentColor.cgColor
        cg.setFillColor(workspaceColor)
        cg.fill(bounds)
        guard !project.slides.isEmpty else {
            metalSurface?.clear()
            chromeOverlay.isHidden = true
            return
        }

        let W = project.format.width
        let deckRect = CGRect(origin: origin, size: deckSize(project))
        let visibleModel = CGRect(x: (bounds.minX - origin.x) / z, y: (bounds.minY - origin.y) / z, width: bounds.width / z, height: bounds.height / z)

        let options = renderOptions(controller, accent: accent)
        let assets = project.assetsByID
        let images = document.images

        // Real windows present the viewport through Metal. Snapshot/printing contexts draw
        // synchronously with Core Graphics, so native offscreen checks remain meaningful.
        // The GPU frame includes the workspace and deck shadow: nothing beneath it moves, so
        // a frame still in flight can't uncover the deck at a newer position.
        if NSGraphicsContext.current?.isDrawingToScreen == true,
           let surface = metalSurface, surface.canPresent,
           let composition = metalComposition(project, viewport: visibleModel, images: images, options: options,
                                              scale: z * surface.pixelsPerPoint, backdrop: backdrop(pixelsPerPoint: surface.pixelsPerPoint)) {
            // The chrome only changes in the transaction that shows the matching photos.
            if surface.present(composition) {
                chromeOverlay.isHidden = false
                chromeOverlay.needsDisplay = true
                return
            }
            // A busy GPU keeps the previous frame until it calls back; a failure draws below.
            if surface.canPresent { return }
        }
        metalSurface?.clear()
        chromeOverlay.isHidden = true

        // Deck shadow
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: Self.deckShadowOffset), blur: Self.deckShadowBlur, color: deckShadowColor)
        cg.setFillColor(.white)
        cg.fill(deckRect)
        cg.restoreGState()

        // Content that hangs off the deck is shown faintly so it can still be found and grabbed.
        drawOverflow(cg, project: project, deckRect: deckRect, assets: assets, images: images, options: options)

        let first = max(0, Int(floor(visibleModel.minX / W)))
        let last = min(project.slides.count - 1, Int(floor(visibleModel.maxX / W)))
        if first <= last {
            for index in first...last {
                cg.saveGState()
                cg.translateBy(x: origin.x + CGFloat(index) * W * z, y: origin.y)
                cg.scaleBy(x: z, y: z)
                Renderer.drawSlide(project, index: index, cg: cg, images: images, options: options, assets: assets)
                cg.restoreGState()
            }
        }

        drawAffordances(cg, controller: controller)
    }

    private func renderOptions(_ controller: EditorController, accent: CGColor) -> RenderOptions {
        var options = RenderOptions(editor: true)
        options.accent = accent
        options.interpolation = isInteracting ? .medium : .high
        if let id = controller.editingTextLayerID { options.hiddenLayerIDs.insert(id) }
        if let id = dropTargetLayerID { options.highlightedSlotIDs.insert(id) }
        if let layer = controller.selectedLayer, layer.isEmptyImageSlot { options.highlightedSlotIDs.insert(layer.id) }
        return options
    }

    private func drawAffordances(_ cg: CGContext, controller: EditorController) {
        let project = controller.project
        guard !project.slides.isEmpty else { return }
        let accent = NSColor.controlAccentColor.cgColor
        let W = project.format.width
        let first = max(0, Int(floor((bounds.minX - origin.x) / zoom / W)))
        let last = min(project.slides.count - 1, Int(floor((bounds.maxX - origin.x) / zoom / W)))
        drawSlideChrome(cg, project: project, controller: controller, first: first, last: last, accent: accent)
        if let cropID = controller.cropLayerID, let item = sceneItem(cropID, in: project) {
            drawCropOverlay(cg, item: item, project: project, assets: project.assetsByID, images: controller.document.images, accent: accent)
        }
        drawSelection(cg, project: project, controller: controller, accent: accent)
        drawGuides(cg)
        drawGapMarkers(cg)
        drawMarquee(cg, accent: accent)
    }

    /// CI coordinates run upward. The logical viewport is the portion of the deck beneath
    /// this view, keeping allocations constant as the user zooms or adds more slides.
    /// With a `backdrop` the result is opaque: the workspace, the deck's shadow and the white
    /// deck are painted as the Core Graphics canvas paints them.
    func metalComposition(_ project: Project, viewport: CGRect, images: ImageProviding,
                          options: RenderOptions, scale: CGFloat, backdrop: Backdrop? = nil) -> CIImage? {
        guard let renderer = GPUSceneRenderer.shared, scale.isFinite, scale > 0 else { return nil }
        let target = CGRect(x: 0, y: 0, width: viewport.width * scale, height: viewport.height * scale)
        let assets = project.assetsByID
        func outputRect(_ logical: CGRect) -> CGRect {
            CGRect(x: (logical.minX - viewport.minX) * scale,
                   y: (viewport.maxY - logical.maxY) * scale,
                   width: logical.width * scale, height: logical.height * scale)
        }
        let deckModel = CGRect(origin: .zero, size: project.deckSize)
        // An opaque frame covers every drawable pixel, including a fractional last row and
        // column; a partly covered edge pixel would show as a dark line on an opaque layer.
        let frame = backdrop == nil ? target : target.integral
        let deck = outputRect(deckModel).intersection(frame)
        let hasDeck = !deck.isNull && !deck.isEmpty
        // The parts of the frame around the visible deck.
        let outside = hasDeck ? [CGRect(x: 0, y: 0, width: frame.width, height: deck.minY),
                                 CGRect(x: 0, y: deck.maxY, width: frame.width, height: frame.maxY - deck.maxY),
                                 CGRect(x: 0, y: deck.minY, width: deck.minX, height: deck.height),
                                 CGRect(x: deck.maxX, y: deck.minY, width: frame.maxX - deck.maxX, height: deck.height)]
            .filter { $0.width > 0 && $0.height > 0 } : [frame]
        var result = CIImage(color: .clear).cropped(to: frame)
        if let backdrop {
            result = CIImage(color: CIColor(cgColor: backdrop.workspace)).cropped(to: frame)
            // Only blur where the shadow can show: the opaque deck covers the rest.
            let points = backdrop.pixelsPerPoint
            let shadow = CIImage(color: CIColor(cgColor: backdrop.shadow))
                .cropped(to: outputRect(deckModel).offsetBy(dx: 0, dy: Self.deckShadowOffset * points))
                .applyingGaussianBlur(sigma: Self.deckShadowBlur / 2 * points)
            for rect in outside { result = shadow.cropped(to: rect).composited(over: result) }
            // Translucent slide backgrounds show white beneath them, as on the Core Graphics canvas.
            if hasDeck { result = CIImage(color: .white).cropped(to: deck).composited(over: result) }
        }
        let first = max(0, Int(floor(viewport.minX / project.format.width)))
        let last = min(project.slides.count - 1, Int(floor(viewport.maxX / project.format.width)))
        if first <= last {
            for index in first...last {
                let rect = outputRect(project.viewport(ofSlide: index))
                let visible = rect.intersection(frame)
                guard !visible.isNull, !visible.isEmpty else { continue }
                guard let background = renderer.background(project.slides[index].background, in: rect,
                                                           assets: assets, images: images, options: options, scale: Double(scale)) else { return nil }
                result = background.cropped(to: visible).composited(over: result)
            }
        }
        // A layer's frame can be offscreen while its shadow, glyphs or stroke remain visible.
        // Cull by visual bounds and retain seam partners without decoding distant slides.
        let items = CanvasSceneVisibility.items(in: project, intersecting: viewport, options: options, scale: scale)
        guard let content = renderer.scene(items, viewport: viewport, assets: assets, images: images,
                                           options: options, scale: Double(scale)) else { return nil }
        if hasDeck { result = content.cropped(to: deck).composited(over: result) }

        // Keep the same faint off-deck preview as the original canvas. Only overflowing
        // layers enter this scene; clipping excludes the already-composited deck interior.
        let overflowing = items.filter {
            !deckModel.contains(Geometry.rotatedBounds(of: $0.globalFrame, degrees: $0.layer.rotation).insetBy(dx: 0.5, dy: 0.5))
        }
        if !overflowing.isEmpty {
            guard let overflow = renderer.scene(overflowing, viewport: viewport, assets: assets, images: images,
                                                options: options, scale: Double(scale)) else { return nil }
            let faint = overflow.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.28)])
            for rect in outside { result = faint.cropped(to: rect).composited(over: result) }
        }
        return result.cropped(to: frame)
    }

    var isInteracting: Bool {
        switch drag {
        case .none, .pending, .marquee, .slideButton: false
        default: true
        }
    }

    func sceneItem(_ id: String, in project: Project) -> SceneItem? {
        guard let loc = project.locate(layer: id) else { return nil }
        let layer = project.slides[loc.slide].layers[loc.index]
        return SceneItem(layer: layer, slideIndex: loc.slide, origin: CGPoint(x: layer.x + Double(loc.slide) * project.format.width, y: layer.y))
    }

    private func drawOverflow(_ cg: CGContext, project: Project, deckRect: CGRect, assets: [String: MediaAsset], images: ImageProviding, options: RenderOptions) {
        let deckModel = CGRect(origin: .zero, size: project.deckSize)
        let overflowing = project.scene().filter {
            !deckModel.contains(Geometry.rotatedBounds(of: $0.globalFrame, degrees: $0.layer.rotation).insetBy(dx: 0.5, dy: 0.5))
        }
        guard !overflowing.isEmpty else { return }
        cg.saveGState()
        cg.addRect(bounds)
        cg.addRect(deckRect)
        cg.clip(using: .evenOdd)
        cg.setAlpha(0.28)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.translateBy(x: origin.x, y: origin.y)
        cg.scaleBy(x: zoom, y: zoom)
        Renderer.drawScene(overflowing, cg: cg, assets: assets, images: images, options: options)
        cg.endTransparencyLayer()
        cg.restoreGState()
    }

    private func drawSlideChrome(_ cg: CGContext, project: Project, controller: EditorController, first: Int, last: Int, accent: CGColor) {
        let W = project.format.width * zoom
        let H = project.format.height * zoom
        let scale = window?.backingScaleFactor ?? 2
        // Seams between slides.
        if project.slides.count > 1 {
            cg.saveGState()
            cg.setStrokeColor(CGColor(gray: 0.5, alpha: 0.45))
            cg.setLineWidth(1 / scale)
            for index in 1..<project.slides.count {
                let x = (origin.x + CGFloat(index) * W).rounded() + 0.5 / scale
                cg.move(to: CGPoint(x: x, y: origin.y))
                cg.addLine(to: CGPoint(x: x, y: origin.y + H))
            }
            cg.strokePath()
            cg.restoreGState()
        }
        // Selected slide outline.
        let selected = controller.selectedSlideIndex
        if project.slides.count > 1 || controller.selectedLayerID == nil {
            let rect = CGRect(x: origin.x + CGFloat(selected) * W, y: origin.y, width: W, height: H).insetBy(dx: -1, dy: -1)
            cg.setStrokeColor(accent)
            cg.setLineWidth(2)
            cg.stroke(rect)
        }
        // Slide numbers above each slide, with buttons on the selected and hovered ones.
        guard first <= last else { return }
        for index in first...last {
            drawSlideHeader(cg, index: index, selected: index == selected)
        }
    }

    private func drawCropOverlay(_ cg: CGContext, item: SceneItem, project: Project, assets: [String: MediaAsset], images: ImageProviding, accent: CGColor) {
        guard let props = item.layer.image, let asset = assets.placed(props) else { return }
        let layer = item.layer
        let box = CGSize(width: layer.width, height: layer.height)
        let media = Geometry.mediaRect(mediaSize: asset.pixelSize, box: box, image: props)
        cg.saveGState()
        cg.translateBy(x: origin.x, y: origin.y)
        cg.scaleBy(x: zoom, y: zoom)
        cg.translateBy(x: item.origin.x + layer.width / 2, y: item.origin.y + layer.height / 2)
        cg.rotate(by: Geometry.radians(layer.rotation))
        cg.translateBy(x: -layer.width / 2, y: -layer.height / 2)
        // Dim the rest of the canvas, then show the hidden part of the photo faintly.
        cg.saveGState()
        cg.addRect(media.insetBy(dx: -100_000, dy: -100_000))
        cg.addPath(Renderer.roundedRect(CGRect(origin: .zero, size: box), radius: props.cornerRadius))
        cg.clip(using: .evenOdd)
        cg.setFillColor(CGColor(gray: 0, alpha: 0.35))
        cg.fill(media.insetBy(dx: -100_000, dy: -100_000))
        if let image = images.image(for: asset, pixelEdge: max(media.width, media.height) * zoom * 2) {
            cg.setAlpha(0.45)
            Renderer.drawImageFlipped(image, in: media, cg: cg)
        }
        cg.restoreGState()
        cg.setStrokeColor(accent)
        cg.setLineWidth(1.5 / zoom)
        cg.setLineDash(phase: 0, lengths: [6 / zoom, 4 / zoom])
        cg.stroke(media)
        cg.restoreGState()
    }

    // MARK: Selection chrome

    func handlePositions(for item: SceneItem) -> [(Handle, CGPoint)] {
        let layer = item.layer
        let rect = item.globalFrame
        var handles: [(Handle, CGPoint)] = []
        let viewSize = CGSize(width: layer.width * zoom, height: layer.height * zoom)
        let isText = layer.text != nil
        for dy in [-1, 0, 1] {
            for dx in [-1, 0, 1] where !(dx == 0 && dy == 0) {
                let isEdge = dx == 0 || dy == 0
                if isEdge {
                    if dx == 0 && (isText || viewSize.width < 36) { continue }
                    if dy == 0 && viewSize.height < 36 { continue }
                }
                let local = CGPoint(x: CGFloat(dx + 1) / 2 * layer.width, y: CGFloat(dy + 1) / 2 * layer.height)
                handles.append((.resize(dx: dx, dy: dy), viewPoint(Geometry.parentPoint(local, in: rect, degrees: layer.rotation))))
            }
        }
        handles.append((.rotate, rotationHandlePoint(for: item)))
        return handles
    }

    func rotationHandlePoint(for item: SceneItem) -> CGPoint {
        let rect = item.globalFrame
        let top = viewPoint(Geometry.parentPoint(CGPoint(x: item.layer.width / 2, y: 0), in: rect, degrees: item.layer.rotation))
        let center = viewPoint(rect.center)
        let d = top - center
        let len = max(0.001, d.length)
        return top + d * (24 / len)
    }

    private func outlinePath(_ item: SceneItem) -> CGPath {
        let pts = Geometry.corners(of: item.globalFrame, degrees: item.layer.rotation).map(viewPoint)
        let path = CGMutablePath()
        path.addLines(between: pts)
        path.closeSubpath()
        return path
    }

    /// Deck-space bounds of a multi-layer selection (several layers or one group).
    func selectionBox(_ controller: EditorController) -> (slide: Int, rect: CGRect, locked: Bool)? {
        guard controller.isMultiSelection, let slide = controller.selectedLayerLocation?.slide else { return nil }
        let layers = controller.selectedLayers
        guard let bounds = Geometry.unionBounds(of: layers) else { return nil }
        return (slide, bounds.offsetBy(dx: Double(slide) * controller.project.format.width, dy: 0), layers.allSatisfy(\.locked))
    }

    /// Handles around a multi-layer selection's box: axis-aligned, with rotation above the top edge.
    func selectionHandlePositions(_ rect: CGRect) -> [(Handle, CGPoint)] {
        let v = viewRect(rect)
        var handles: [(Handle, CGPoint)] = []
        for dy in [-1, 0, 1] {
            for dx in [-1, 0, 1] where !(dx == 0 && dy == 0) {
                if (dx == 0 && v.width < 36) || (dy == 0 && v.height < 36) { continue }
                handles.append((.resize(dx: dx, dy: dy), CGPoint(x: v.midX + CGFloat(dx) * v.width / 2, y: v.midY + CGFloat(dy) * v.height / 2)))
            }
        }
        handles.append((.rotate, CGPoint(x: v.midX, y: v.minY - 24)))
        return handles
    }

    private func drawHandles(_ cg: CGContext, _ handles: [(Handle, CGPoint)], rotateFrom top: CGPoint, accent: CGColor) {
        if let rotate = handles.first(where: { $0.0 == .rotate })?.1 {
            cg.setStrokeColor(accent)
            cg.setLineWidth(1)
            cg.move(to: top)
            cg.addLine(to: rotate)
            cg.strokePath()
            let r = CGRect(x: rotate.x - 5, y: rotate.y - 5, width: 10, height: 10)
            cg.setFillColor(accent)
            cg.fillEllipse(in: r)
            cg.setStrokeColor(.white)
            cg.setLineWidth(1.5)
            cg.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
        }
        for (handle, point) in handles where handle != .rotate {
            let r = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
            let path = CGPath(roundedRect: r, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: CGColor(gray: 0, alpha: 0.25))
            cg.addPath(path)
            cg.setFillColor(.white)
            cg.fillPath()
            cg.restoreGState()
            cg.addPath(path)
            cg.setStrokeColor(accent)
            cg.setLineWidth(1.25)
            cg.strokePath()
        }
    }

    private func drawLockBadge(_ cg: CGContext, at corner: CGPoint, accent: CGColor) {
        guard let lock = Renderer.symbolImage("lock.fill", pointSize: 11) else { return }
        let badge = CGRect(x: corner.x - 9, y: corner.y - 9, width: 18, height: 18)
        cg.setFillColor(accent)
        cg.fillEllipse(in: badge)
        let iconH: CGFloat = 9, iconW = iconH * CGFloat(lock.width) / CGFloat(lock.height)
        let iconRect = CGRect(x: badge.midX - iconW / 2, y: badge.midY - iconH / 2, width: iconW, height: iconH)
        Self.fillSymbol(lock, in: iconRect, color: .white, cg: cg)
    }

    /// Every selected layer gets a thin outline; the selection as a whole gets a dashed box
    /// with handles that scale and rotate everything together.
    private func drawMultiSelection(_ cg: CGContext, project: Project, controller: EditorController, accent: CGColor) {
        guard let box = selectionBox(controller) else { return }
        cg.saveGState()
        for id in controller.selectedLayerIDs {
            guard let item = sceneItem(id, in: project) else { continue }
            cg.addPath(outlinePath(item))
        }
        cg.setStrokeColor(accent)
        cg.setLineWidth(1)
        cg.strokePath()
        let rect = viewRect(box.rect).integral.insetBy(dx: 0.5, dy: 0.5)
        cg.setLineWidth(1.25)
        cg.setLineDash(phase: 0, lengths: [5, 3])
        cg.stroke(rect)
        cg.restoreGState()
        if box.locked {
            drawLockBadge(cg, at: CGPoint(x: rect.maxX, y: rect.minY), accent: accent)
            return
        }
        guard controller.editingTextLayerID == nil, !isInteracting || isResizingOrRotating else { return }
        drawHandles(cg, selectionHandlePositions(box.rect), rotateFrom: CGPoint(x: rect.midX, y: rect.minY), accent: accent)
    }

    private func drawMarquee(_ cg: CGContext, accent: CGColor) {
        guard let marqueeRect else { return }
        let r = viewRect(marqueeRect).integral.insetBy(dx: 0.5, dy: 0.5)
        cg.saveGState()
        cg.setFillColor(accent.copy(alpha: 0.12) ?? accent)
        cg.fill(r)
        cg.setStrokeColor(accent.copy(alpha: 0.85) ?? accent)
        cg.setLineWidth(1)
        cg.stroke(r)
        cg.restoreGState()
    }

    private func drawSelection(_ cg: CGContext, project: Project, controller: EditorController, accent: CGColor) {
        if let hover = hoverLayerID, !controller.selectedLayerIDs.contains(hover), !isInteracting, let item = sceneItem(hover, in: project), item.layer.visible {
            cg.saveGState()
            cg.addPath(outlinePath(item))
            cg.setStrokeColor(accent.copy(alpha: 0.7) ?? accent)
            cg.setLineWidth(1)
            cg.strokePath()
            cg.restoreGState()
        }
        if controller.isMultiSelection {
            drawMultiSelection(cg, project: project, controller: controller, accent: accent)
            return
        }
        guard let id = controller.selectedLayerID, let item = sceneItem(id, in: project) else { return }
        let layer = item.layer
        let editing = controller.editingTextLayerID == id || controller.cropLayerID == id
        cg.saveGState()
        cg.addPath(outlinePath(item))
        cg.setStrokeColor(accent)
        cg.setLineWidth(1.5)
        if layer.locked || editing || !layer.visible { cg.setLineDash(phase: 0, lengths: [5, 3]) }
        cg.strokePath()
        cg.restoreGState()

        if layer.locked {
            drawLockBadge(cg, at: viewPoint(Geometry.parentPoint(CGPoint(x: layer.width, y: 0), in: item.globalFrame, degrees: layer.rotation)), accent: accent)
            return
        }
        guard !editing, !isInteracting || isResizingOrRotating else { return }
        let top = viewPoint(Geometry.parentPoint(CGPoint(x: layer.width / 2, y: 0), in: item.globalFrame, degrees: layer.rotation))
        drawHandles(cg, handlePositions(for: item), rotateFrom: top, accent: accent)
    }

    private var isResizingOrRotating: Bool {
        switch drag {
        case .resize, .rotate, .groupResize, .groupRotate: true
        default: false
        }
    }

    private func drawGuides(_ cg: CGContext) {
        let color = Self.guideColor.cgColor
        if !seams.isEmpty {
            cg.saveGState()
            for seam in seams {
                let r = viewRect(seam)
                cg.setFillColor(color.copy(alpha: 0.16) ?? color)
                cg.fill(CGRect(x: r.midX - 6, y: r.minY, width: 12, height: r.height))
                cg.setStrokeColor(color)
                cg.setLineWidth(1.5)
                cg.setLineDash(phase: 0, lengths: [8, 5])
                cg.move(to: CGPoint(x: r.midX, y: r.minY))
                cg.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                cg.strokePath()
            }
            cg.restoreGState()
        }
        guard !guides.isEmpty else { return }
        cg.saveGState()
        cg.setStrokeColor(color)
        cg.setLineWidth(1)
        for guide in guides {
            switch guide.orientation {
            case .vertical:
                let a = viewPoint(CGPoint(x: guideSlideOffset + guide.position, y: guide.start))
                let b = viewPoint(CGPoint(x: guideSlideOffset + guide.position, y: guide.end))
                cg.move(to: CGPoint(x: a.x.rounded() + 0.5, y: a.y))
                cg.addLine(to: CGPoint(x: b.x.rounded() + 0.5, y: b.y))
            case .horizontal:
                let a = viewPoint(CGPoint(x: guideSlideOffset + guide.start, y: guide.position))
                let b = viewPoint(CGPoint(x: guideSlideOffset + guide.end, y: guide.position))
                cg.move(to: CGPoint(x: a.x, y: a.y.rounded() + 0.5))
                cg.addLine(to: CGPoint(x: b.x, y: b.y.rounded() + 0.5))
            }
        }
        cg.strokePath()
        cg.restoreGState()
    }

    // MARK: Equal-spacing markers

    private static let gapFadeDuration: CFTimeInterval = 0.16

    private func drawGapMarkers(_ cg: CGContext) {
        if !gapMarkers.isEmpty {
            drawGapMarkers(cg, gapMarkers, offset: guideSlideOffset, alpha: 1)
        } else if let fade = fadingGaps {
            let progress = min(1, (CACurrentMediaTime() - fade.start) / Self.gapFadeDuration)
            drawGapMarkers(cg, fade.markers, offset: fade.offset, alpha: 1 - progress * progress)
        }
    }

    /// A measure across each equal gap, with end ticks and a pill showing its size in points.
    private func drawGapMarkers(_ cg: CGContext, _ markers: [GapMarker], offset: Double, alpha: CGFloat) {
        guard alpha > 0 else { return }
        let color = Self.guideColor.withAlphaComponent(alpha)
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)]
        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(1)
        let tick = 4.0
        for marker in markers {
            let horizontal = marker.axis == .horizontal
            let a = viewPoint(horizontal ? CGPoint(x: offset + marker.start, y: marker.position) : CGPoint(x: offset + marker.position, y: marker.start))
            let b = viewPoint(horizontal ? CGPoint(x: offset + marker.end, y: marker.position) : CGPoint(x: offset + marker.position, y: marker.end))
            if horizontal {
                let y = a.y.rounded() + 0.5
                cg.move(to: CGPoint(x: a.x, y: y)); cg.addLine(to: CGPoint(x: b.x, y: y))
                for x in [a.x, b.x] { cg.move(to: CGPoint(x: x, y: y - tick)); cg.addLine(to: CGPoint(x: x, y: y + tick)) }
            } else {
                let x = a.x.rounded() + 0.5
                cg.move(to: CGPoint(x: x, y: a.y)); cg.addLine(to: CGPoint(x: x, y: b.y))
                for y in [a.y, b.y] { cg.move(to: CGPoint(x: x - tick, y: y)); cg.addLine(to: CGPoint(x: x + tick, y: y)) }
            }
        }
        cg.strokePath()
        for marker in markers {
            let horizontal = marker.axis == .horizontal
            let mid = (marker.start + marker.end) / 2
            let center = viewPoint(horizontal ? CGPoint(x: offset + mid, y: marker.position) : CGPoint(x: offset + marker.position, y: mid))
            let label = "\(Int(marker.size.rounded()))" as NSString
            let size = label.size(withAttributes: attributes)
            let pill = CGRect(x: center.x - size.width / 2 - 5, y: center.y - 8, width: size.width + 10, height: 16)
            cg.setFillColor(color.cgColor)
            cg.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
            cg.fillPath()
            label.draw(at: CGPoint(x: pill.minX + 5, y: pill.midY - size.height / 2), withAttributes: attributes)
        }
        cg.restoreGState()
    }

    private func beginGapFade(_ markers: [GapMarker]) {
        stopGapFade()
        needsDisplay = true
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        fadingGaps = (markers, guideSlideOffset, CACurrentMediaTime())
        let link = displayLink(target: self, selector: #selector(stepGapFade))
        link.add(to: .main, forMode: .common)
        gapFadeLink = link
    }

    private func stopGapFade() {
        gapFadeLink?.invalidate()
        gapFadeLink = nil
        if fadingGaps != nil { fadingGaps = nil; needsDisplay = true }
    }

    @objc private func stepGapFade() {
        guard let fade = fadingGaps else { stopGapFade(); return }
        if CACurrentMediaTime() - fade.start >= Self.gapFadeDuration { stopGapFade() } else { needsDisplay = true }
    }

    // MARK: Playback of animated media

    func syncPlayback() {
        guard let controller else { return }
        let project = controller.project
        var connected = Set(controller.selectedLayerID.map { [$0] } ?? [])
        let layers = project.slides.flatMap(\.layers).filter { $0.visible }
        var changed = true
        while changed {
            changed = false
            for layer in layers {
                if let target = layer.image?.seamBlend?.targetLayerID,
                   project.layer(target)?.visible == true, connected.contains(layer.id) || connected.contains(target) {
                    if connected.insert(layer.id).inserted { changed = true }
                    if connected.insert(target).inserted { changed = true }
                }
            }
        }
        // The trimmer plays its own copy of the video.
        let wanted = Preferences.playAnimatedMedia && controller.trimmingLayerID == nil ? Dictionary(layers.filter { connected.contains($0.id) }.compactMap { layer -> (String, MediaAsset)? in
            guard let asset = project.placedAsset(layer.image), asset.mediaKind.isAnimated else { return nil }
            return (asset.renderKey, asset)
        }, uniquingKeysWith: { a, _ in a }) : [:]
        if Set(playbacks.keys) == Set(wanted.keys) { return }
        for (id, playback) in playbacks {
            playback.stop()
            controller.document.images.playbackFrames[id] = nil
            controller.document.images.gpuPlaybackFrames[id] = nil
        }
        playbacks = [:]
        displayLink?.invalidate()
        displayLink = nil
        guard !wanted.isEmpty else { needsDisplay = true; return }
        let epoch = CACurrentMediaTime()
        for (id, asset) in wanted { playbacks[id] = MediaPlayback(asset: asset, media: controller.document.media, maxPixel: 1280, startTime: epoch) }
        let link = displayLink(target: self, selector: #selector(stepPlayback))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func stepPlayback() {
        guard let controller else { return }
        for (id, playback) in playbacks {
            if let frame = playback.currentGPUFrame(), controller.document.images.gpuPlaybackFrames[id] !== frame {
                controller.document.images.gpuPlaybackFrames[id] = frame
                controller.document.images.playbackFrames[id] = nil
                needsDisplay = true
            }
        }
    }

    func teardown() {
        for (id, playback) in playbacks {
            playback.stop()
            controller?.document.images.playbackFrames[id] = nil
            controller?.document.images.gpuPlaybackFrames[id] = nil
        }
        displayLink?.invalidate()
        displayLink = nil
        stopGapFade()
        playbacks = [:]
        metalSurface?.clear()
        chromeOverlay.isHidden = true
    }
}
