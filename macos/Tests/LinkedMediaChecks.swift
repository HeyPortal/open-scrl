import AppKit
import ImageIO
import UniformTypeIdentifiers
import Darwin
@testable import OpenSCRL

/// A stand-in Photos library: identifiers map to files on disk.
final class FakePhotos: PhotosFetching, @unchecked Sendable {
    var library: [String: URL] = [:]
    var access = false
    var fetches = 0

    var hasAccess: Bool { access }
    func exists(_ identifier: String) -> Bool? { access ? library[identifier] != nil : nil }
    func fetch(_ identifier: String, into folder: URL, name: String) async throws -> URL {
        fetches += 1
        try await Task.sleep(nanoseconds: 50_000_000)
        guard let source = library[identifier] else { throw PhotosLinkError.notFound }
        let url = folder.appending(path: "\(name).png")
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }
    func thumbnail(_ identifier: String, edge: Int) async -> CGImage? { nil }
}

@main
@MainActor
struct LinkedMediaChecks {
    static var checks = 0
    static func expect(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        checks += 1
    }

    static func writePNG(_ url: URL, color: (Double, Double, Double), width: Int = 64, height: Int = 48) {
        let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cg.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
    }

    static func layer(_ id: String, asset: String) -> Layer {
        Layer(id: id, name: id, x: 0, y: 0, width: 100, height: 100, content: .image(ImageProperties(assetID: asset)))
    }

    static func workingFiles(_ store: MediaStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.workDirectory.path)) ?? []).sorted()
    }

    /// Saves like the app: snapshot, package wrapper, atomic write over any previous package.
    static func save(_ document: ProjectDocument, to url: URL, previous: FileWrapper? = nil) async throws -> (ProjectSnapshot, FileWrapper) {
        let snapshot = try await document.snapshot(contentType: .openSCRLProject)
        let wrapper = try ProjectDocument.makeFileWrapper(snapshot, previous: previous)
        try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        return (snapshot, wrapper)
    }

    static func open(_ url: URL, photos: FakePhotos) async throws -> (ProjectDocument, FileWrapper) {
        let wrapper = try FileWrapper(url: url, options: [])
        let document = ProjectDocument(format: .default, media: MediaStore(photos: photos))
        try await document.apply(snapshot: ProjectDocument.makeSnapshot(from: wrapper), previous: nil)
        return (document, wrapper)
    }

    static func mediaNames(_ package: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: package.appending(path: "Media").path)) ?? [])
    }

    static func main() async throws {
        setbuf(stdout, nil)
        let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "macos/build/linked-media-check-artifacts", isDirectory: true)
        let root = output.appending(path: "linked-media", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        let originals = root.appending(path: "Originals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let red = originals.appending(path: "red.png"), blue = originals.appending(path: "blue.png")
        let green = originals.appending(path: "green.png"), yellow = originals.appending(path: "yellow.png")
        writePNG(red, color: (1, 0, 0)); writePNG(blue, color: (0, 0, 1))
        writePNG(green, color: (0, 1, 0)); writePNG(yellow, color: (1, 1, 0))
        let temporary = FileManager.default.temporaryDirectory.appending(path: "OpenSCRL-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        // MARK: Importing
        expect(!MediaImporter.isTransient(red), "Files in the user's folders are linked")
        expect(MediaImporter.isTransient(temporary.appending(path: "drop.png")), "Files in temporary folders are copied")
        expect(MediaImporter.isTransient(URL(fileURLWithPath: "/Users/someone/Other.openscrl/Media/a.png")), "Files inside another project are copied")
        let photos = FakePhotos()
        let store = MediaStore(photos: photos)
        let linked = try await MediaImporter.importFile(at: red, into: store)
        expect(linked.origin?.kind == .file && linked.origin?.bookmark != nil && linked.origin?.path == red.path, "A file import links to the original")
        expect(workingFiles(store).isEmpty, "A file import makes no copy")
        expect(store.data(for: linked) != nil && store.readableURL(for: linked) == red, "Linked media reads from the original")
        let duplicate = try await MediaImporter.importFile(at: red, into: store)
        store.discard(duplicate.id)
        expect(FileManager.default.fileExists(atPath: red.path), "Discarding a duplicate import never deletes the original")
        let dropped = temporary.appending(path: "drop.png")
        try FileManager.default.copyItem(at: blue, to: dropped)
        let transient = try await MediaImporter.importFile(at: dropped, into: store)
        expect(transient.origin == .pasted && workingFiles(store).count == 1, "A temporary file is copied and saved only while used")
        let picked = try await MediaImporter.importFile(at: dropped, into: store, photosID: "P-blue")
        expect(picked.origin?.kind == .photos && picked.origin?.photosID == "P-blue", "A Photos import links to the Photos library")
        print("PASS: importing links files and copies Photos, pasted and temporary media")

        // MARK: Save rules
        func decide(_ origin: MediaOrigin?, used: Bool = false, bytes: Bool = true, link: MediaStore.LinkCheck = .found, inPackage: Bool = false) -> MediaSaving {
            var asset = linked
            asset.origin = origin
            return MediaSaving.decide(asset, used: used, hasBytes: bytes, link: link, inPackage: inPackage)
        }
        let file = MediaOrigin.file(red), photo = MediaOrigin.photos("P")
        expect(decide(nil) == .store, "Copies from older versions stay stored")
        expect(decide(.pasted) == .drop && decide(.pasted, used: true) == .store, "Pasted media is saved only while used")
        expect(decide(file, used: true) == .store && decide(file, used: true, bytes: false, link: .missing) == .link, "Used media is stored when readable")
        expect(decide(file) == .link, "Unused media with a confirmed original is only linked")
        expect(decide(file, link: .missing) == .store && decide(file, bytes: false, link: .missing) == .link, "A missing original keeps the only copy")
        expect(decide(photo, link: .unknown) == .link && decide(photo, link: .unknown, inPackage: true) == .store,
               "An unconfirmed Photos item stays stored until Photos confirms it")
        print("PASS: save rules")

        // MARK: Saving and reopening
        let document = ProjectDocument(format: .default, media: MediaStore(photos: photos))
        let media = document.media
        let used = try await MediaImporter.importFile(at: red, into: media)
        let unused = try await MediaImporter.importFile(at: blue, into: media)
        let pastedCopy = temporary.appending(path: "pasted.png")
        try FileManager.default.copyItem(at: green, to: pastedCopy)
        let pastedUsed = try await MediaImporter.importFile(at: pastedCopy, into: media, pasted: true)
        let pastedUnused = try await MediaImporter.importFile(at: pastedCopy, into: media, pasted: true)
        let fromPhotos = try await MediaImporter.importFile(at: pastedCopy, into: media, photosID: "P-green")
        photos.library["P-green"] = green
        var legacy = try await MediaImporter.importFile(at: pastedCopy, into: media, pasted: true)
        legacy.origin = nil
        legacy.hash = try MediaImporter.sha256(of: yellow)
        var project = Project(format: .default)
        project.assets = [used, unused, pastedUsed, pastedUnused, fromPhotos, legacy]
        project.slides[0].layers = [layer("used", asset: used.id), layer("pasted", asset: pastedUsed.id)]
        document.perform("Set Up", undoManager: nil) { $0 = project }
        let package = root.appending(path: "Linked.openscrl")
        let (first, firstWrapper) = try await save(document, to: package)
        expect(first.stored == [used.id, pastedUsed.id, legacy.id], "A save stores used media and older copies only")
        expect(mediaNames(package) == Set([used.fileName, pastedUsed.fileName, legacy.fileName]), "The package's Media folder holds only stored media")
        expect(first.project.assets.map(\.id) == [used.id, unused.id, pastedUsed.id, fromPhotos.id, legacy.id], "Unused pasted media is left out")
        let json = try String(contentsOf: package.appending(path: "project.json"), encoding: .utf8)
        expect(json.contains("\"packageVersion\" : 2") && json.contains("\"bookmark\""), "Links and the package version are saved")
        expect(document.unstoredMediaIDs.isEmpty, "Every used item was stored")
        _ = firstWrapper

        let (reopened, reopenedWrapper) = try await open(package, photos: photos)
        expect(reopened.media.isStored(used.id) && !reopened.media.isStored(unused.id), "Reopening reads stored media from the package")
        expect(reopened.media.data(for: unused) != nil, "Reopening resolves linked originals")
        let moved = originals.appending(path: "blue renamed.png")
        try FileManager.default.moveItem(at: blue, to: moved)
        let (afterMove, _) = try await open(package, photos: photos)
        expect(afterMove.media.originalURL(for: unused)?.lastPathComponent == "blue renamed.png", "A bookmark follows a renamed original")
        let (movedSave, _) = try await save(afterMove, to: root.appending(path: "Moved.openscrl"))
        expect(movedSave.project.asset(unused.id)?.origin?.path == moved.path, "Saving records the original's new location")
        try FileManager.default.moveItem(at: moved, to: blue)
        print("PASS: saving stores used media, links the rest, and reopens links")

        // MARK: Leaving the package
        // Taking a photo off the slides drops its stored copy when the original is confirmed.
        reopened.perform("Remove", undoManager: nil) { $0.slides[0].layers.removeAll { $0.id == "used" } }
        let (second, _) = try await save(reopened, to: package, previous: reopenedWrapper)
        expect(!second.stored.contains(used.id) && !mediaNames(package).contains(used.fileName), "Unused media with a confirmed original leaves the package")
        expect(!reopened.media.isStored(used.id) && reopened.media.data(for: used) != nil && workingFiles(reopened.media).isEmpty,
               "It's read from the original afterwards, without a copy")

        // With the original missing, the stored copy is kept.
        let (missingDocument, missingWrapper) = try await open(root.appending(path: "Moved.openscrl"), photos: photos)
        // A bookmark follows a moved file, so the original is deleted (and restored after).
        let backup = root.appending(path: "red backup.png")
        try FileManager.default.copyItem(at: red, to: backup)
        try FileManager.default.removeItem(at: red)
        missingDocument.perform("Remove", undoManager: nil) { $0.slides[0].layers.removeAll { $0.id == "used" } }
        let (kept, _) = try await save(missingDocument, to: root.appending(path: "Moved.openscrl"), previous: missingWrapper)
        expect(kept.stored.contains(used.id), "A missing original keeps the stored copy")
        try FileManager.default.moveItem(at: backup, to: red)

        // Undo after a save dropped pasted media brings it back intact.
        let undoPackage = root.appending(path: "Undo.openscrl")
        try FileManager.default.copyItem(at: root.appending(path: "Moved.openscrl"), to: undoPackage)
        let (undoDocument, undoWrapper) = try await open(undoPackage, photos: photos)
        let undo = UndoManager(); undo.groupsByEvent = false
        undo.beginUndoGrouping()
        undoDocument.perform("Remove Pasted", undoManager: undo) { $0.slides[0].layers.removeAll { $0.id == "pasted" } }
        undo.endUndoGrouping()
        let (dropped2, droppedWrapper) = try await save(undoDocument, to: undoPackage, previous: undoWrapper)
        expect(!dropped2.stored.contains(pastedUsed.id) && !mediaNames(undoPackage).contains(pastedUsed.fileName), "Unused pasted media leaves the package")
        undo.undo()
        expect(undoDocument.media.data(for: pastedUsed) != nil, "Undo restores pasted media after the package dropped it")
        let (restored, _) = try await save(undoDocument, to: undoPackage, previous: droppedWrapper)
        expect(restored.stored.contains(pastedUsed.id) && mediaNames(undoPackage).contains(pastedUsed.fileName), "The next save stores it again")
        // A copy stored by this session's first save survives when the original disappears.
        let purple = originals.appending(path: "purple.png")
        writePNG(purple, color: (0.5, 0, 0.5))
        let sessionDocument = ProjectDocument(format: .default, media: MediaStore(photos: photos))
        let purpleAsset = try await MediaImporter.importFile(at: purple, into: sessionDocument.media)
        var sessionProject = Project(format: .default)
        sessionProject.assets = [purpleAsset]
        sessionProject.slides[0].layers = [layer("purple", asset: purpleAsset.id)]
        sessionDocument.perform("Set Up", undoManager: nil) { $0 = sessionProject }
        let sessionPackage = root.appending(path: "Session.openscrl")
        _ = try await save(sessionDocument, to: sessionPackage)
        try FileManager.default.removeItem(at: purple)
        let (usedAgain, _) = try await save(sessionDocument, to: sessionPackage, previous: try FileWrapper(url: sessionPackage, options: []))
        expect(usedAgain.retained.contains(purpleAsset.id) && mediaNames(sessionPackage).contains(purpleAsset.fileName),
               "A stored copy survives the next save after its original disappears")
        sessionDocument.perform("Remove", undoManager: nil) { $0.slides[0].layers = [] }
        _ = try await save(sessionDocument, to: sessionPackage, previous: try FileWrapper(url: sessionPackage, options: []))
        expect(mediaNames(sessionPackage).contains(purpleAsset.fileName), "It survives after leaving the slides too")
        print("PASS: media leaving the package stays readable, and missing originals keep their copy")

        // MARK: Links follow the project
        let linkStore = MediaStore(photos: photos)
        var relinkedAsset = linked
        linkStore.register(linked.id, original: red, origin: linked.origin)
        relinkedAsset.origin = .file(green)
        expect(linkStore.cachedOriginal(of: linked) == red && linkStore.cachedOriginal(of: relinkedAsset) == nil,
               "A found original applies only to the link it was found from, so undoing a relink works")
        let movable = originals.appending(path: "movable.png")
        writePNG(movable, color: (0, 1, 1))
        let movableAsset = try await MediaImporter.importFile(at: movable, into: linkStore)
        let movedAway = originals.appending(path: "movable moved.png")
        try FileManager.default.moveItem(at: movable, to: movedAway)
        expect(linkStore.fileURL(for: movableAsset)?.lastPathComponent == "movable moved.png", "File reads find a moved original instead of the stale path")
        print("PASS: links follow the project's assets")

        // MARK: Photos links
        let photosStore = MediaStore(photos: photos)
        expect(photosStore.checkLink(of: fromPhotos) == .unknown, "Photos links can't be checked without access")
        photos.access = true
        expect(photosStore.checkLink(of: fromPhotos) == .found, "Photos links are confirmed with access")
        async let firstFetch = photosStore.prepare(fromPhotos)
        async let secondFetch = photosStore.prepare(fromPhotos)
        let fetched = await (firstFetch, secondFetch)
        expect(fetched.0 && fetched.1 && photos.fetches == 1 && photosStore.data(for: fromPhotos) != nil, "Concurrent reads fetch a Photos original once")
        var gone = fromPhotos; gone.id = "gone"; gone.origin = .photos("P-deleted")
        expect(photosStore.checkLink(of: gone) == .missing, "A deleted Photos item is reported missing")
        let prepared = await photosStore.prepare(gone)
        expect(!prepared, "A deleted Photos item can't be read")
        photos.access = false
        print("PASS: Photos links fetch once and report deleted items")

        // MARK: Older projects
        let legacyDocument = ProjectDocument(format: .default, media: MediaStore(photos: photos))
        var oldCopy = try await MediaImporter.importFile(at: pastedCopy, into: legacyDocument.media, pasted: true)
        oldCopy.origin = nil
        var oldYellow = try await MediaImporter.importFile(at: yellow, into: legacyDocument.media)
        oldYellow.origin = nil
        oldYellow.hash = "no original on this Mac"
        var oldProject = Project(format: .default)
        oldProject.assets = [oldCopy, oldYellow]
        legacyDocument.perform("Set Up", undoManager: nil) { $0 = oldProject }
        let controller = EditorController(document: legacyDocument)
        let legacyUndo = UndoManager(); legacyUndo.groupsByEvent = false; controller.undoManager = legacyUndo
        expect(controller.unusedCopies.count == 2, "Unused copies from older versions are listed")
        // Importing the original of a copy links it, so the copy can leave the package.
        legacyUndo.beginUndoGrouping()
        await controller.importMediaNow([green], placement: .libraryOnly)
        legacyUndo.endUndoGrouping()
        expect(legacyDocument.project.assets.map(\.id) == [oldCopy.id, oldYellow.id], "A re-import adds no duplicate")
        expect(legacyDocument.project.asset(oldCopy.id)?.origin?.kind == .file && legacyDocument.project.asset(oldYellow.id)?.origin == nil,
               "Importing an original again links the matching copy")
        expect(controller.unusedCopies.map(\.id) == [oldYellow.id], "Linked media is no longer an unused copy")
        legacyUndo.beginUndoGrouping()
        controller.removeUnusedCopies(confirm: false)
        legacyUndo.endUndoGrouping()
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(legacyDocument.project.assets.map(\.id) == [oldCopy.id] && !legacyUndo.canUndo, "Remove Unused Copies removes them for good")
        expect(!legacyDocument.media.hasBytes(oldYellow), "Their bytes are released")

        let oldJSON = try ProjectFile(project: oldProject).encoded()
        var oldFile = try ProjectFile.decode(oldJSON)
        oldFile.packageVersion = nil
        let decoded = try ProjectFile.decode(try JSONEncoder().encode(oldFile)).makeProject()
        expect(decoded.assets.allSatisfy { $0.origin == nil }, "Older projects open with their copies")
        oldFile.packageVersion = 3
        let newer = try? ProjectFile.decode(try JSONEncoder().encode(oldFile)).makeProject()
        expect(newer == nil, "A project from a newer package version is refused")
        print("PASS: older projects keep copies until removed, and re-imports link them")

        print("PASS: \(checks) linked media assertions")
    }
}
