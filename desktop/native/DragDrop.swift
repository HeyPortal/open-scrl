import AppKit
import CoreTransferable
import ObjectiveC.runtime
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let studioMediaReference = UTType("com.heyportal.openscrl.media-reference") ?? .data
    static let studioSlideReference = UTType("com.heyportal.openscrl.slide") ?? .data
}

extension NSPasteboard.PasteboardType {
    static let studioMedia = NSPasteboard.PasteboardType(UTType.studioMediaReference.identifier)
}

/// Drag payload for media tiles dragged from the sidebar onto the canvas.
struct StudioMediaDragItem: Transferable {
    let assetID: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .studioMediaReference) { item in
            Data(item.assetID.utf8)
        } importing: { data in
            StudioMediaDragItem(assetID: String(decoding: data, as: UTF8.self))
        }
    }
}

/// Drag payload for reordering slides in the filmstrip.
struct StudioSlideDragItem: Identifiable, Transferable {
    var id: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .studioSlideReference) { item in
            Data(item.id.utf8)
        } importing: { data in
            StudioSlideDragItem(id: String(decoding: data, as: UTF8.self))
        }
    }
}

/// Installs `NSDraggingDestination` handlers directly on GPUI's canvas `NSView` (`GPUIView`),
/// which AppKit already hit-tests whenever the pointer is over the bare canvas (outside panels).
/// Sidebar, filmstrip, and inspector panels sit above it in `StudioHost` and receive their own drops.
@MainActor
final class CanvasDropHandler {
    static let shared = CanvasDropHandler()

    static let dropTypes: [NSPasteboard.PasteboardType] = [
        .studioMedia,
        .fileURL,
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    private var installed = false
    private var lastHover: CGPoint?

    func install(on canvas: NSView) {
        canvas.registerForDraggedTypes(Self.dropTypes)
        guard !installed, let cls: AnyClass = object_getClass(canvas) else { return }
        installed = true

        let enterBlock: @convention(block) (NSView, NSDraggingInfo) -> NSDragOperation = { view, sender in
            MainActor.assumeIsolated { CanvasDropHandler.shared.draggingEntered(sender, in: view) }
        }
        let updateBlock: @convention(block) (NSView, NSDraggingInfo) -> NSDragOperation = { view, sender in
            MainActor.assumeIsolated { CanvasDropHandler.shared.draggingUpdated(sender, in: view) }
        }
        let exitBlock: @convention(block) (NSView, NSDraggingInfo?) -> Void = { _, _ in
            MainActor.assumeIsolated { CanvasDropHandler.shared.clearHover() }
        }
        let performBlock: @convention(block) (NSView, NSDraggingInfo) -> Bool = { view, sender in
            MainActor.assumeIsolated { CanvasDropHandler.shared.performDragOperation(sender, in: view) }
        }
        let concludeBlock: @convention(block) (NSView, NSDraggingInfo?) -> Void = { _, _ in
            MainActor.assumeIsolated { CanvasDropHandler.shared.clearHover() }
        }

        class_addMethod(cls, #selector(NSDraggingDestination.draggingEntered(_:)), imp_implementationWithBlock(enterBlock), "Q@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.draggingUpdated(_:)), imp_implementationWithBlock(updateBlock), "Q@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.draggingExited(_:)), imp_implementationWithBlock(exitBlock), "v@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.performDragOperation(_:)), imp_implementationWithBlock(performBlock), "B@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.concludeDragOperation(_:)), imp_implementationWithBlock(concludeBlock), "v@:@")
    }

    private func topLeftPoint(_ sender: NSDraggingInfo, in view: NSView) -> CGPoint {
        let loc = view.convert(sender.draggingLocation, from: nil)
        return CGPoint(x: loc.x, y: view.isFlipped ? loc.y : view.bounds.height - loc.y)
    }

    private func isOverCanvas(_ p: CGPoint) -> Bool {
        let model = StudioModel.shared
        return model.canvas.contains(p) && !model.floating.values.contains(where: { $0.contains(p) })
    }

    private func updateHover(_ sender: NSDraggingInfo, in view: NSView) -> NSDragOperation {
        let p = topLeftPoint(sender, in: view)
        guard isOverCanvas(p) else {
            clearHover()
            return []
        }
        if lastHover != p {
            lastHover = p
            StudioModel.shared.send("dropHover", ["x": Double(p.x), "y": Double(p.y)])
        }
        return .copy
    }

    func clearHover() {
        if lastHover != nil {
            lastHover = nil
            StudioModel.shared.send("dropExit")
        }
    }

    func draggingEntered(_ sender: NSDraggingInfo, in view: NSView) -> NSDragOperation {
        updateHover(sender, in: view)
    }

    func draggingUpdated(_ sender: NSDraggingInfo, in view: NSView) -> NSDragOperation {
        updateHover(sender, in: view)
    }

    func performDragOperation(_ sender: NSDraggingInfo, in view: NSView) -> Bool {
        let p = topLeftPoint(sender, in: view)
        clearHover()
        guard isOverCanvas(p) else { return false }
        let model = StudioModel.shared
        let pasteboard = sender.draggingPasteboard

        // 1. Media tiles dragged from the sidebar library.
        if let items = pasteboard.pasteboardItems {
            let ids = items.compactMap { $0.data(forType: .studioMedia).map { String(decoding: $0, as: UTF8.self) } }
                .filter { !$0.isEmpty }
            if !ids.isEmpty {
                model.send("dropMedia", ["media": ids, "x": Double(p.x), "y": Double(p.y)])
                model.focusEditor()
                return true
            }
        }

        // 2. Files dragged from Finder or other apps.
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            if urls.count == 1,
               urls[0].pathExtension.lowercased() == "openscrl",
               FileManager.default.fileExists(atPath: urls[0].appending(path: "project.json").path) {
                model.send("openPath", ["path": urls[0].path])
                model.focusEditor()
                return true
            }
            let paths = urls.map(\.path)
            model.send("dropFiles", ["paths": paths, "x": Double(p.x), "y": Double(p.y)])
            model.focusEditor()
            return true
        }

        // 3. Raw image data (e.g. dragged out of a browser).
        let rawTypes: [(NSPasteboard.PasteboardType, String)] = [
            (.png, "png"),
            (NSPasteboard.PasteboardType(UTType.jpeg.identifier), "jpg"),
            (NSPasteboard.PasteboardType(UTType.heic.identifier), "heic"),
            (.tiff, "tiff"),
        ]
        for (type, ext) in rawTypes {
            if let data = pasteboard.data(forType: type) {
                let dir = FileManager.default.temporaryDirectory.appending(path: "OpenSCRL-Dropped-\(UUID().uuidString)")
                let file = dir.appending(path: "Dropped Image.\(ext)")
                if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
                   (try? data.write(to: file, options: .atomic)) != nil {
                    model.send("dropFiles", ["paths": [file.path], "x": Double(p.x), "y": Double(p.y)])
                    model.focusEditor()
                    return true
                }
            }
        }
        return false
    }
}
