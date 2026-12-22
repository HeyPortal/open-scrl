import AppKit
import CoreTransferable
import ObjectiveC.runtime
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let studioMediaReference = UTType("com.heyportal.openscrl.media-reference") ?? .data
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

/// A slide dragged from the filmstrip: moving it along the strip reorders the slides, and other
/// apps get it as a full-size PNG. Moving slides show their first frame.
struct StudioSlideDragItem: Identifiable, Transferable {
    var id: String
    /// Describes the slide's pixels, as `StudioState.SlideInfo` does.
    var request: String
    /// The file's name without its extension, such as `Trip-03`. The system adds `.png`.
    var fileName: String

    static var transferRepresentation: some TransferRepresentation {
        // Nothing else belongs here: Finder and others would save it as the slide's file.
        FileRepresentation(exportedContentType: .png) { item in
            let folder = FileManager.default.temporaryDirectory.appending(path: "OpenSCRL-Drag-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: item.fileName + ".png")
            try await StudioRenderer.png(item.request, to: url)
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.fileName }
    }
}

/// Installs `NSDraggingDestination` handlers directly on GPUI's canvas `NSView` (`GPUIView`),
/// which AppKit already hit-tests whenever the pointer is over the bare canvas (outside panels).
/// Sidebar, filmstrip, and inspector panels sit above it in `StudioHost` and receive their own drops.
@MainActor
enum CanvasDropHandler {
    private static let dropTypes: [NSPasteboard.PasteboardType] = [
        .studioMedia,
        .fileURL,
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    private static var installed = false

    /// GPUI's views share one class, so the methods are added once and find the window from the view.
    static func install(on canvas: NSView) {
        canvas.registerForDraggedTypes(dropTypes)
        guard !installed, let cls: AnyClass = object_getClass(canvas) else { return }
        installed = true

        let enterBlock: @convention(block) (NSView, NSDraggingInfo) -> NSDragOperation = { view, sender in
            MainActor.assumeIsolated { StudioModel.of(view)?.hover(sender, in: view) ?? [] }
        }
        let updateBlock: @convention(block) (NSView, NSDraggingInfo) -> NSDragOperation = { view, sender in
            MainActor.assumeIsolated { StudioModel.of(view)?.hover(sender, in: view) ?? [] }
        }
        let exitBlock: @convention(block) (NSView, NSDraggingInfo?) -> Void = { view, _ in
            MainActor.assumeIsolated { StudioModel.of(view)?.endHover() }
        }
        let performBlock: @convention(block) (NSView, NSDraggingInfo) -> Bool = { view, sender in
            MainActor.assumeIsolated { StudioModel.of(view)?.drop(sender, in: view) ?? false }
        }
        let concludeBlock: @convention(block) (NSView, NSDraggingInfo?) -> Void = { view, _ in
            MainActor.assumeIsolated { StudioModel.of(view)?.endHover() }
        }

        class_addMethod(cls, #selector(NSDraggingDestination.draggingEntered(_:)), imp_implementationWithBlock(enterBlock), "Q@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.draggingUpdated(_:)), imp_implementationWithBlock(updateBlock), "Q@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.draggingExited(_:)), imp_implementationWithBlock(exitBlock), "v@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.performDragOperation(_:)), imp_implementationWithBlock(performBlock), "B@:@")
        class_addMethod(cls, #selector(NSDraggingDestination.concludeDragOperation(_:)), imp_implementationWithBlock(concludeBlock), "v@:@")
    }
}

private extension StudioModel {
    func point(_ sender: NSDraggingInfo, in view: NSView) -> CGPoint {
        let loc = view.convert(sender.draggingLocation, from: nil)
        return CGPoint(x: loc.x, y: view.isFlipped ? loc.y : view.bounds.height - loc.y)
    }

    func hover(_ sender: NSDraggingInfo, in view: NSView) -> NSDragOperation {
        let p = point(sender, in: view)
        // From this app only the library's media goes on the canvas. The picture a slide brings
        // along is for other apps.
        let slide = sender.draggingSource != nil && sender.draggingPasteboard.availableType(from: [.studioMedia]) == nil
        guard overCanvas(p), !slide else {
            endHover()
            return []
        }
        if hoverPoint != p {
            hoverPoint = p
            send("dropHover", ["x": Double(p.x), "y": Double(p.y)])
        }
        return .copy
    }

    func endHover() {
        guard hoverPoint != nil else { return }
        hoverPoint = nil
        send("dropExit")
    }

    func drop(_ sender: NSDraggingInfo, in view: NSView) -> Bool {
        let p = point(sender, in: view)
        endHover()
        guard overCanvas(p) else { return false }
        let pasteboard = sender.draggingPasteboard

        // 1. Media tiles dragged from the sidebar library.
        if let items = pasteboard.pasteboardItems {
            let ids = items.compactMap { $0.data(forType: .studioMedia).map { String(decoding: $0, as: UTF8.self) } }
                .filter { !$0.isEmpty }
            if !ids.isEmpty {
                send("dropMedia", ["media": ids, "x": Double(p.x), "y": Double(p.y)])
                focusEditor()
                return true
            }
        }

        // 2. Files dragged from Finder or other apps.
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            if urls.count == 1,
               urls[0].pathExtension.lowercased() == "openscrl",
               FileManager.default.fileExists(atPath: urls[0].appending(path: "project.json").path) {
                send("openPath", ["path": urls[0].path])
                focusEditor()
                return true
            }
            let paths = urls.map(\.path)
            send("dropFiles", ["paths": paths, "x": Double(p.x), "y": Double(p.y)])
            focusEditor()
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
                    send("dropFiles", ["paths": [file.path], "x": Double(p.x), "y": Double(p.y)])
                    focusEditor()
                    return true
                }
            }
        }
        return false
    }
}
