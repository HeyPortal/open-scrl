import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let openSCRLProject = UTType(exportedAs: "com.heyportal.openscrl.project", conformingTo: .package)
    static let openSCRLMediaReference = UTType(exportedAs: "com.heyportal.openscrl.media-reference", conformingTo: .data)
    static let openSCRLLayer = UTType(exportedAs: "com.heyportal.openscrl.layer", conformingTo: .data)
}

/// An immutable copy of the document handed to the background reader/writer.
struct ProjectSnapshot: @unchecked Sendable {
    var project: Project
    /// Media file wrappers keyed by their file name in the package's `Media` folder.
    var media: [String: FileWrapper]
    var thumbnailPNG: Data?
    /// Assets whose bytes are saved in `Media`. Everything else in `project.assets` is saved
    /// as a link.
    var stored: Set<String> = []
    /// Assets whose bytes this save can't read, but whose copy in the package being replaced
    /// must survive: used media, or media whose original can't be confirmed.
    var retained: Set<String> = []
}

/// A project package:
///
///     Name.openscrl/
///       project.json            schema v2, compatible with the web app
///       Media/<asset>.<ext>     media used on slides, and copies made by older versions
///       QuickLook/Thumbnail.png first slide, for Finder and the welcome window
///
/// Media that isn't on a slide is saved as a link to its original file or Photos item.
@Observable
@MainActor
final class ProjectDocument: Document {
    nonisolated static let readableContentTypes: [UTType] = [.openSCRLProject]

    private var committedProject: Project
    /// Readers, exports and snapshots see the latest canvas edit. During a canvas gesture,
    /// only the canvas revision changes; publishing the document on every mouse event would
    /// also rebuild the inspector, filmstrip and the rest of the SwiftUI editor.
    private(set) var project: Project {
        get { let committed = committedProject; return gesturePreview ?? committed }
        set { committedProject = newValue }
    }
    private(set) var canvasRevision = 0
    /// True for a brand-new untitled project until the user picks a canvas format.
    var needsFormatChoice: Bool

    @ObservationIgnored let media: MediaStore
    @ObservationIgnored let images: ImageCache
    @ObservationIgnored let urlConfiguration: URLDocumentConfiguration?
    /// Media to turn into slides when the window opens (photos opened with the app).
    @ObservationIgnored var pendingMedia: [URL] = []

    @ObservationIgnored private var gestureBase: Project?
    @ObservationIgnored private var gesturePreview: Project?
    @ObservationIgnored private var coalesceKey: String?
    @ObservationIgnored private var coalesceTime: TimeInterval = 0
    /// Called after undo or redo replaces the project, so UI-only state can follow it.
    @ObservationIgnored var onHistoryStep: (() -> Void)?
    /// Media on slides that the last save couldn't store because its original couldn't be read.
    private(set) var unstoredMediaIDs: Set<String> = []

    convenience init(format: CanvasFormat, media: [URL]) {
        self.init(format: format)
        pendingMedia = media
    }

    init(format: CanvasFormat? = nil, configuration: URLDocumentConfiguration? = nil, media: MediaStore = MediaStore()) {
        self.media = media
        images = ImageCache(media: media)
        committedProject = Project(format: format ?? Preferences.defaultFormat)
        needsFormatChoice = format == nil && configuration?.fileURL == nil
        urlConfiguration = configuration
    }

    var fileURL: URL? { urlConfiguration?.fileURL }

    var displayName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    // MARK: Reading

    nonisolated func reader(configuration: sending ReadConfiguration) -> sending FileWrapperDocumentReader<ProjectSnapshot> {
        FileWrapperDocumentReader(configuration) { wrapper in
            try ProjectDocument.makeSnapshot(from: wrapper)
        }
    }

    nonisolated static func makeSnapshot(from wrapper: FileWrapper) throws -> ProjectSnapshot {
        guard let children = wrapper.fileWrappers, let json = children["project.json"]?.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let project = try ProjectFile.decode(json).makeProject()
        let media = children["Media"]?.fileWrappers ?? [:]
        return ProjectSnapshot(project: project, media: media, thumbnailPNG: nil)
    }

    func apply(snapshot: sending ProjectSnapshot, previous: sending ProjectSnapshot?) async throws {
        gesturePreview = nil
        gestureBase = nil
        media.reset()
        unstoredMediaIDs = []
        for asset in snapshot.project.assets {
            if let wrapper = snapshot.media[asset.fileName] { media.register(asset.id, wrapper: wrapper, fileName: asset.fileName) }
        }
        project = snapshot.project
        needsFormatChoice = false
    }

    // MARK: Writing

    nonisolated func writer(configuration: sending WriteConfiguration) -> sending FileWrapperDocumentWriter<ProjectSnapshot> {
        FileWrapperDocumentWriter(configuration) { snapshot, previous in
            try ProjectDocument.makeFileWrapper(snapshot, previous: previous)
        }
    }

    /// Saves media on slides into the package and links the rest. See `MediaSaving`.
    func snapshot(contentType: UTType) async throws -> sending ProjectSnapshot {
        // Edits made while Photos media is fetched belong to the next save.
        let current = project
        let used = current.usedAssetIDs
        // Linked Photos items on slides are fetched if access was already granted; saving
        // never asks for access.
        for asset in current.assets where used.contains(asset.id) && asset.origin?.kind == .photos
            && media.photos.hasAccess && !media.hasBytes(asset) {
            await media.prepare(asset)
        }
        var wrappers: [String: FileWrapper] = [:]
        var stored = Set<String>()
        var retained = Set<String>()
        var unstored = Set<String>()
        var confirmed = Set<String>()
        var assets: [MediaAsset] = []
        func store(_ asset: MediaAsset) -> Bool {
            guard let wrapper = media.wrapperForSaving(asset) else { return false }
            wrappers[asset.fileName] = wrapper
            stored.insert(asset.id)
            return true
        }
        for var asset in current.assets {
            let isUsed = used.contains(asset.id)
            let link: MediaStore.LinkCheck = asset.isLinked ? media.checkLink(of: asset, fresh: false) : .missing
            if link == .found { confirmed.insert(asset.id) }
            if asset.origin?.kind == .file, link == .found, let original = media.originalURL(for: asset, fresh: false),
               let origin = media.origin(of: asset) {
                let updated = MediaSaving.refreshed(origin, at: original)
                if updated != asset.origin { media.remember(updated, for: asset) }
                asset.origin = updated
            }
            let hasBytes = media.hasBytes(asset)
            var decision = MediaSaving.decide(asset, used: isUsed, hasBytes: hasBytes, link: link, inPackage: media.isStored(asset.id))
            if decision == .store, !store(asset), asset.isLinked { decision = .link }
            if decision == .link {
                if isUsed { unstored.insert(asset.id) }
                // A copy an earlier save stored stays, unless the original was confirmed.
                if link != .found { retained.insert(asset.id) }
            }
            if decision != .drop { assets.append(asset) }
        }
        // The package is about to be replaced, so media this save leaves out stops being read
        // from it. Unless its original was confirmed, a working copy keeps it for undo.
        for id in media.packagedAssetIDs where !stored.contains(id) && !retained.contains(id) {
            guard !media.leavePackage(id, keepCopy: !confirmed.contains(id)), let asset = current.asset(id) else { continue }
            // No copy could be made, so the package keeps storing it.
            if store(asset), !assets.contains(where: { $0.id == id }) { assets.append(asset) }
        }
        var saved = current
        saved.assets = assets
        unstoredMediaIDs = unstored
        media.markSaved(stored.union(retained))
        return ProjectSnapshot(project: saved, media: wrappers, thumbnailPNG: renderThumbnailPNG(current), stored: stored, retained: retained)
    }

    nonisolated static func makeFileWrapper(_ snapshot: ProjectSnapshot, previous: FileWrapper?) throws -> FileWrapper {
        var children: [String: FileWrapper] = [:]
        children["project.json"] = FileWrapper(regularFileWithContents: try ProjectFile(project: snapshot.project).encoded())

        // Reuse unchanged media from the file on disk so saves don't rewrite large videos.
        let existing = previous?.fileWrappers?["Media"]?.fileWrappers ?? [:]
        var media: [String: FileWrapper] = [:]
        for asset in snapshot.project.assets {
            if snapshot.stored.contains(asset.id), let wrapper = existing[asset.fileName] ?? snapshot.media[asset.fileName] {
                media[asset.fileName] = wrapper
            } else if snapshot.retained.contains(asset.id), let wrapper = existing[asset.fileName] {
                media[asset.fileName] = wrapper
            }
        }
        let mediaFolder = FileWrapper(directoryWithFileWrappers: media)
        children["Media"] = mediaFolder

        if let thumbnail = snapshot.thumbnailPNG {
            children["QuickLook"] = FileWrapper(directoryWithFileWrappers: ["Thumbnail.png": FileWrapper(regularFileWithContents: thumbnail)])
        }
        return FileWrapper(directoryWithFileWrappers: children)
    }

    private func renderThumbnailPNG(_ project: Project) -> Data? {
        guard !project.slides.isEmpty else { return nil }
        let edge = 512.0
        let scale = edge / max(project.format.width, project.format.height)
        let w = Int((project.format.width * scale).rounded()), h = Int((project.format.height * scale).rounded())
        guard let cg = ImageDecoding.makeContext(width: w, height: h) else { return nil }
        cg.scaleBy(x: scale, y: scale)
        Renderer.drawSlide(project, index: 0, cg: cg, images: SynchronousImages(cache: images))
        return cg.makeImage().flatMap(ImageDecoding.pngData)
    }

    // MARK: Editing and undo

    /// Applies an edit and registers undo. Edits with the same `coalesce` key within 0.75 s
    /// (slider drags, color wells, nudges) merge into one undo step, like the web app.
    func perform(_ actionName: String, undoManager: UndoManager?, coalesce key: String? = nil, _ body: (inout Project) -> Void) {
        var next = project
        body(&next)
        guard !next.hasSameContent(as: project) else { return }
        let previous = project
        next.updatedAt = Date()
        if gesturePreview != nil {
            gesturePreview = next
            canvasRevision &+= 1
            return
        }
        project = next
        guard gestureBase == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let key, key == coalesceKey, now - coalesceTime < 0.75, undoManager?.canUndo == true {
            coalesceTime = now
            return
        }
        coalesceKey = key
        coalesceTime = now
        registerUndo(restoring: previous, actionName: actionName, undoManager: undoManager)
    }

    /// Starts a continuous gesture (drag, slider); edits apply live and become one undo step.
    func beginGesture(canvasPreview: Bool = false) {
        guard gestureBase == nil else { return }
        gestureBase = project
        if canvasPreview { gesturePreview = project }
    }

    var isInGesture: Bool { gestureBase != nil }

    /// Returns whether the gesture changed the project and registered an undo step.
    @discardableResult
    func endGesture(_ actionName: String, undoManager: UndoManager?) -> Bool {
        guard let base = gestureBase else { return false }
        let final = project
        gesturePreview = nil
        gestureBase = nil
        coalesceKey = nil
        let changed = !base.hasSameContent(as: final)
        if changed {
            project = final
            registerUndo(restoring: base, actionName: actionName, undoManager: undoManager)
        }
        canvasRevision &+= 1
        return changed
    }

    func cancelGesture() {
        guard let base = gestureBase else { return }
        gesturePreview = nil
        gestureBase = nil
        project = base
        canvasRevision &+= 1
    }

    /// Replaces the project without undo (initial format choice for new documents).
    func setInitialFormat(_ format: CanvasFormat) {
        project.format = format
        needsFormatChoice = false
    }

    private func registerUndo(restoring old: Project, actionName: String, undoManager: UndoManager?) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { document in
            MainActor.assumeIsolated {
                let current = document.project
                document.gesturePreview = nil
                document.gestureBase = nil
                document.project = old
                document.coalesceKey = nil
                document.registerUndo(restoring: current, actionName: actionName, undoManager: undoManager)
                document.onHistoryStep?()
            }
        }
        undoManager.setActionName(actionName)
    }
}

/// Decodes images synchronously (used when writing the Finder thumbnail).
private final class SynchronousImages: ImageProviding {
    let cache: ImageCache
    init(cache: ImageCache) { self.cache = cache }
    func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? { cache.imageNow(for: asset, pixelEdge: pixelEdge) }
}
