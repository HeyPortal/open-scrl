import AppKit
import CoreImage
import SwiftUI
@testable import OpenSCRL

/// What this process has used. Time alone misleads, because efficiency cores take longer to do the
/// same work with less energy.
struct Usage {
    let cpu = Double(clock()) / Double(CLOCKS_PER_SEC) * 1000
    let counters: rusage_info_v6 = {
        var info = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        return info
    }()
    func per(_ count: Double) -> String {
        let now = Usage()
        return String(format: "CPU %.2f ms, %.2f M instructions, %.3f mJ", (now.cpu - cpu) / count,
                      Double(now.counters.ri_instructions - counters.ri_instructions) / 1e6 / count,
                      Double(now.counters.ri_energy_nj - counters.ri_energy_nj) / 1e6 / count)
    }
}

/// Measures native mouse events and their full SwiftUI-hosted canvas display work.
/// Run the same workload against the before/after app builds; this is not export FPS.
@main @MainActor struct CanvasInteractionPerformance {
    static func canvas(in view: NSView) -> CanvasView? {
        if let canvas = view as? CanvasView { return canvas }
        return view.subviews.lazy.compactMap { canvas(in: $0) }.first
    }
    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Preferences.register()
        let doc = ProjectDocument(format: .default)
        let c = EditorController(document: doc)
        var target = "p0"
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--project") {
            guard args.indices.contains(i + 2) else { throw CocoaError(.fileReadInvalidFileName) }
            let url = URL(fileURLWithPath: args[i + 1])
            let start = CACurrentMediaTime()
            let snapshot = try ProjectDocument.makeSnapshot(from: FileWrapper(url: url, options: []))
            try await doc.apply(snapshot: snapshot, previous: nil)
            print("Read and apply: \((CACurrentMediaTime() - start) * 1000) ms; \(doc.project.slides.count) slides; \(doc.project.assets.count) assets")
            target = args[i + 2]
            guard let slide = doc.project.slides.first(where: { $0.layers.contains { $0.id == target } }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            c.focusSlide(slide.id)
        } else {
            let cg = CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                               space: HexColor.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            cg.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.8, alpha: 1))
            cg.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
            let png = ImageDecoding.pngData(cg.makeImage()!)!
            let asset = MediaAsset(id: "photo", name: "photo", fileName: "photo.png", mime: "image/png", contentType: "public.png",
                                   width: 1600, height: 1200, size: png.count, hash: "fixture", mediaKind: .image, duration: 0)
            doc.media.register(asset.id, wrapper: FileWrapper(regularFileWithContents: png))
            doc.perform("Fixture", undoManager: nil) { p in
                p.assets = [asset]
                p.slides[0].layers = (0..<6).map { i in
                    var layer = Layer(id: "p\(i)", name: "Photo \(i)", x: Double(i % 2) * 430 + 40, y: Double(i / 2) * 390 + 40,
                                      width: 400, height: 300, content: .image(ImageProperties(assetID: asset.id)))
                    layer.image?.mask = .rect
                    layer.image?.cornerRadius = 36
                    layer.image?.stroke = "#FFFFFF"
                    layer.image?.strokeWidth = 4
                    layer.shadow = Shadow(opacity: 0.5, blur: 20, offsetX: 8, offsetY: 12)
                    return layer
                }
                if CommandLine.arguments.contains("--seam") {
                    p.slides[0].layers[1].x = 300
                    p.slides[0].layers[1].image?.seamBlend = SeamBlend(targetLayerID: "p0", edge: .left, width: 80)
                }
            }
            _ = doc.images.imageNow(for: asset, pixelEdge: 4096)
        }
        if args.contains("--load") { load(doc, c) } else { measure(c, target: target) }
    }

    /// Milliseconds since the system started this process.
    static func running() -> Double {
        var info = proc_bsdinfo()
        proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return Date().timeIntervalSince1970 * 1000 - Double(info.pbi_start_tvsec) * 1000 - Double(info.pbi_start_tvusec) / 1000
    }

    /// Goes through every slide, timing when its photos are first available at any size and when
    /// they have the detail the canvas needs. This leaves out the frame that then draws them.
    static func load(_ doc: ProjectDocument, _ c: EditorController) {
        let w = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1440, height: 920),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: EditorView(controller: c))
        let scale = w.backingScaleFactor * 0.5, assets = doc.project.assetsByID
        var shown: [Double] = [], sharp: [Double] = []
        let launched = running()
        for (index, slide) in doc.project.slides.enumerated() {
            let start = CACurrentMediaTime()
            c.focusSlide(slide.id)
            if index == 0 { w.contentView = host; w.orderFrontRegardless() }
            let photos = slide.layers.compactMap { layer -> (MediaAsset, CGFloat)? in
                guard layer.visible, let image = layer.image, let asset = image.assetID.flatMap({ assets[$0] }) else { return nil }
                let media = Geometry.mediaRect(mediaSize: asset.pixelSize, box: layer.frame.size, image: image)
                return (asset, max(media.width, media.height) * scale)
            }
            var first: Double?
            while true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
                let images = photos.map { (doc.images.image(for: $0.0, pixelEdge: $0.1), $0) }
                let time = (CACurrentMediaTime() - start) * 1000
                if first == nil, images.allSatisfy({ $0.0 != nil }) { first = time }
                if images.allSatisfy({ image, want in
                    image.map { CGFloat(max($0.width, $0.height)) + 1 >= min(want.1, max(want.0.width, want.0.height)) } ?? false
                }) {
                    shown.append(first ?? time); sharp.append(time)
                    break
                }
                precondition(time < 20_000, "Slide \(index + 1) never finished")
            }
        }
        print(String(format: "Slide 1 after opening: shows in %.0f ms, sharp in %.0f ms; shows %.0f ms after launch", shown[0], sharp[0], launched + shown[0]))
        for (name, times) in [("show", Array(shown.dropFirst())), ("sharp", Array(sharp.dropFirst()))] {
            print(String(format: "Other slides: %@ in median %.3f / p95 %.3f ms", name, percentile(times, 0.5), percentile(times, 0.95)))
        }
    }

    static func measure(_ c: EditorController, target: String) {
        c.selectLayer(target)
        let w = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1440, height: 920),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Open-SCRL drag benchmark"
        let host = NSHostingView(rootView: EditorView(controller: c))
        w.contentView = host
        w.orderFrontRegardless()
        for _ in 0..<60 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let v = canvas(in: host)!
        let index = c.project.locate(layer: target)!.slide
        v.centerOnSlide(index)
        print("PID \(ProcessInfo.processInfo.processIdentifier); canvas \(v.bounds.size); GPU \(GPUSceneRenderer.shared!.device.name)")
        fflush(stdout)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: v.convert(v.viewPoint(point), to: nil), modifierFlags: type == .leftMouseDragged ? [.command] : [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        if CommandLine.arguments.contains("--idle") {
            RunLoop.main.run(until: Date().addingTimeInterval(3))
            let frames = v.completedMetalFrameCount, used = Usage(), start = CACurrentMediaTime()
            RunLoop.main.run(until: Date().addingTimeInterval(5))
            let seconds = CACurrentMediaTime() - start
            print("Idle on slide \(index + 1): \(v.completedMetalFrameCount - frames) frames; per second \(used.per(seconds))")
            v.teardown()
            return
        }
        if CommandLine.arguments.contains("--type") {
            c.addText()
            c.editingTextLayerID = c.selectedLayerID
            RunLoop.main.run(until: Date().addingTimeInterval(2))
            let editor = v.textEditor!, text = "The quick brown fox jumps over the lazy dog, then naps."
            var handled: [Double] = []
            let used = Usage()
            for letter in text {
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                let start = CACurrentMediaTime()
                editor.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
                handled.append((CACurrentMediaTime() - start) * 1000)
            }
            let spent = used.per(Double(text.count))
            precondition(c.project.layer(c.selectedLayerID)?.text?.text == text, "The letters must reach the project")
            print(String(format: "Typing: each letter handled in median %.3f / p95 %.3f ms", percentile(handled, 0.5), percentile(handled, 0.95)))
            print("Typing: per letter \(spent)")
            v.teardown()
            return
        }
        if CommandLine.arguments.contains("--playback") {
            RunLoop.main.run(until: Date().addingTimeInterval(2))
            let frames = v.completedMetalFrameCount, used = Usage(), start = CACurrentMediaTime()
            RunLoop.main.run(until: Date().addingTimeInterval(5))
            let seconds = CACurrentMediaTime() - start
            let played = v.completedMetalFrameCount - frames
            precondition(played > 0, "Videos must play")
            print(String(format: "Playback of slide %d: %.2f GPU frames/s; per frame %@", index + 1, Double(played) / seconds,
                         used.per(Double(played))))
            v.teardown()
            return
        }
        for resize in [false, true] {
            let layer = c.project.layer(target)!
            let frame = c.project.globalFrame(of: layer, slide: index)
            let start = resize ? CGPoint(x: frame.maxX, y: frame.maxY) : frame.center
            v.mouseDown(with: event(.leftMouseDown, start))
            if resize {
                guard case .resize = v.drag else { preconditionFailure("Benchmark must hit a resize handle") }
            } else {
                guard case .pending = v.drag else { preconditionFailure("Benchmark must begin a photo drag") }
            }
            var input: [Double] = [], display: [Double] = [], wall: [Double] = []
            let initialFrames = v.completedMetalFrameCount
            var used = Usage()
            for i in 0..<180 {
                if i == 20 { used = Usage() }
                let time = CACurrentMediaTime()
                let delta = 35 * sin(Double(i) * 0.09)
                v.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: start.x + delta, y: start.y + delta * 0.6)))
                let afterInput = CACurrentMediaTime()
                host.layoutSubtreeIfNeeded()
                w.displayIfNeeded()
                let afterDisplay = CACurrentMediaTime()
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
                if i >= 20 {
                    input.append((afterInput - time) * 1000)
                    display.append((afterDisplay - afterInput) * 1000)
                    wall.append((CACurrentMediaTime() - time) * 1000)
                }
            }
            let spent = used.per(160)
            let delta = 35 * sin(179.0 * 0.09)
            v.mouseUp(with: event(.leftMouseUp, CGPoint(x: start.x + delta, y: start.y + delta * 0.6)))
            let changed = c.project.layer(target)!
            precondition(resize ? changed.frame.size != layer.frame.size : changed.frame.origin != layer.frame.origin,
                         "Benchmark must change the selected photo geometry")
            let renderedFrames = v.completedMetalFrameCount - initialFrames
            precondition(renderedFrames > 20, "Canvas must continue rendering throughout the gesture")
            print(String(format: "%@: input median %.2f / p95 %.2f ms; synchronous display median %.2f / p95 %.2f ms; loop median %.2f / p95 %.2f ms",
                         resize ? "Resize" : "Drag", percentile(input,0.5), percentile(input,0.95), percentile(display,0.5), percentile(display,0.95), percentile(wall,0.5), percentile(wall,0.95)))
            fflush(stdout)
            print(String(format: "Completed GPU frames during gesture: %d; per event %@", renderedFrames, spent))
        }
        precondition(v.isPresentingMetal, "Benchmark must present through the GPU")
        v.teardown()
        w.orderOut(nil)
        w.contentView = nil
    }
}
