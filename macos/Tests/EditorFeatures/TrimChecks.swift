import AppKit
import AVFoundation
import SwiftUI

// Sends real mouse and key events to the slide strip and the trimmer. SwiftUI ignores
// clicks in a window that was never ordered in, so these sit far outside every screen.
@MainActor func runTrimChecks() throws -> Int {
    var checks = 0
    func check(_ c: @autoclosure () -> Bool, _ name: String) { guard c() else { fatalError("FAIL: \(name)") }; checks += 1 }
    func settle(_ seconds: Double = 0.2) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func host<V: View>(_ view: V, size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        settle(0.4)
        return window
    }
    /// Presses at the first point, moves through the rest and lets go. Points are measured from the top left.
    func mouse(_ window: NSWindow, _ points: CGPoint...) {
        func send(_ type: NSEvent.EventType, _ p: CGPoint) {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: window.frame.height - p.y), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            settle(0.03)
        }
        send(.leftMouseDown, points[0])
        for (from, to) in zip(points, points.dropFirst()) {
            for step in 1...8 {
                let t = Double(step) / 8
                send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            }
        }
        send(.leftMouseUp, points.last!)
        settle()
    }
    func save(_ window: NSWindow, _ name: String) throws {
        let view = window.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "out/\(name).png"))
    }

    // The whole New Slide box takes clicks, not just its plus sign.
    for (name, x, y) in [("middle", 0.5, 0.5), ("top left", 0.15, 0.15), ("top right", 0.85, 0.15), ("bottom left", 0.15, 0.85), ("bottom right", 0.85, 0.85)] {
        let document = ProjectDocument(format: .default)
        let c = EditorController(document: document)
        let window = host(FilmstripView(controller: c), size: CGSize(width: 600, height: 102))
        let height = 62.0, width = height * c.project.format.aspectRatio
        mouse(window, CGPoint(x: 12 + width + 10 + width * x, y: 8 + height * y))
        check(c.project.slides.count == 2, "clicking the \(name) of the New Slide box adds a slide")
        check(c.selectedSlideIndex == 1, "clicking the \(name) of the New Slide box opens the new slide")
        window.orderOut(nil)
    }

    // Trim a 30-second video by dragging the trimmer's handles.
    let url = URL(fileURLWithPath: "out/trim-fixture.mp4").absoluteURL
    var done = false
    Task { try! await writeVideo(to: url, seconds: 30); done = true }
    while !done { settle(0.02) }
    let document = ProjectDocument(format: .default)
    let c = EditorController(document: document)
    done = false
    Task { await c.importMediaNow([url], placement: .libraryOnly); done = true }
    while !done { settle(0.02) }
    let asset = document.project.assets[0]
    let clip = Layer(id: "clip", name: "Clip", x: 0, y: 0, width: 1080, height: 608, content: .image(ImageProperties(assetID: asset.id)))
    document.perform("Fixture", undoManager: nil) { $0.slides[0].layers = [clip] }
    let undo = UndoManager(); undo.groupsByEvent = false; c.undoManager = undo
    c.beginTrimming("clip")
    check(c.trimmingLayerID == "clip", "a video opens in the trimmer")

    func openTrimmer() -> NSWindow {
        let window = host(TrimSheet(controller: c, layer: c.project.layer("clip")!, asset: asset), size: CGSize(width: 660, height: 620))
        settle(2.5)
        return window
    }
    func press(_ key: String, _ code: UInt16, in window: NSWindow) {
        undo.beginUndoGrouping(); defer { undo.endUndoGrouping() }
        _ = window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                               context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        settle()
    }
    // Timeline: 22 of padding, the play button and its gap, then 14-point handles around the frames.
    let left = 22.0 + 28 + 10 + 14, width = 660.0 - 22 - 14 - left, y = trimTimelineY
    func at(_ seconds: Double, _ nudge: Double) -> CGPoint { CGPoint(x: left + seconds / 30 * width + nudge, y: y) }

    var window = openTrimmer()
    try save(window, "20-trim-full")
    // Live video doesn't appear in the saved pictures, so check that its layer is in place and showing frames.
    func playerLayer(in layer: CALayer?) -> AVPlayerLayer? {
        (layer as? AVPlayerLayer) ?? layer?.sublayers?.lazy.compactMap { playerLayer(in: $0) }.first
    }
    let preview = playerLayer(in: window.contentView?.layer)
    print("Preview: \(String(describing: preview?.videoRect)), ready \(preview?.isReadyForDisplay == true), at \(preview?.player?.currentTime().seconds ?? -1)")
    check(preview?.isReadyForDisplay == true && abs((preview?.videoRect.height ?? 0) - 340) < 1, "the trimmer shows the video")
    let wasPlaying = preview!.player!.currentTime().seconds
    settle(0.5)
    check(preview!.player!.currentTime().seconds > wasPlaying, "the trimmer plays the video")
    mouse(window, at(30, 7), at(15, 7))
    mouse(window, at(0, -7), at(5, -7))
    try save(window, "21-trim-ten-seconds")
    press("\r", 36, in: window)
    let trim = c.project.layer("clip")?.image?.trim
    print("Dragged trim: \(String(describing: trim))")
    check(trim.map { abs($0.start - 5) < 0.2 && abs($0.end - 15) < 0.2 } == true, "dragging both handles and pressing Return keeps 5 to 15 seconds")
    check(c.trimmingLayerID == nil, "Done closes the trimmer")
    check(abs(VideoSlideRenderer.duration(of: c.project, slide: 0) - 10) < 0.4, "the slide now exports as the shorter clip")
    window.orderOut(nil)

    // Sliding the clip keeps its length, and Escape discards it.
    c.beginTrimming("clip")
    window = openTrimmer()
    mouse(window, at(10, 0), at(20, 0))
    try save(window, "22-trim-moved")
    press("\u{1b}", 53, in: window)
    check(c.project.layer("clip")?.image?.trim == trim && c.trimmingLayerID == nil, "Cancel leaves the trim as it was")
    window.orderOut(nil)
    c.beginTrimming("clip")
    window = openTrimmer()
    mouse(window, at(10, 0), at(20, 0))
    press("\r", 36, in: window)
    let moved = c.project.layer("clip")?.image?.trim
    check(moved.map { abs($0.start - 15) < 0.3 && abs($0.end - $0.start - (trim!.end - trim!.start)) < 0.01 } == true, "sliding the clip keeps its length")
    undo.undo()
    check(c.project.layer("clip")?.image?.trim == trim, "each trim is one undo step")
    window.orderOut(nil)

    print("PASS \(checks) New Slide box and trimmer checks")
    return checks
}

/// Vertical middle of the trimmer's timeline in a 660-point sheet.
private let trimTimelineY = 462.0

/// A 10 fps video whose color and bar move with time.
private func writeVideo(to url: URL, seconds: Int) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: CVPixelBufferCreationAttributes(
        pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA), size: CVImageSize(width: 640, height: 360), compatibility: [.cgBitmapContext]))
    try writer.start(); writer.startSession(atSourceTime: .zero)
    for frame in 0..<seconds * 10 {
        let buffer = try receiver.pixelBufferPool!.makeMutablePixelBuffer()
        buffer.withUnsafeBuffer { pixels in
            CVPixelBufferLockBaseAddress(pixels, []); defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: 640, height: 360, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let t = Double(frame) / Double(seconds * 10)
            context.setFillColor(NSColor(hue: t * 0.8, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            context.setFillColor(.white)
            context.fill(CGRect(x: t * 600, y: 0, width: 40, height: 360))
        }
        try await receiver.append(CVReadOnlyPixelBuffer(buffer), with: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    receiver.finish(); await writer.finishWriting()
}
