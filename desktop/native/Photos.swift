import AppKit
import os
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The Photos library behind linked media, read with the original app's own code.
enum StudioPhotos {
    /// Photos items come from the files in this folder instead, so checks never touch the
    /// user's library. An item's identifier is its file's name.
    static let folder = ProcessInfo.processInfo.environment["SCRL_PHOTOS_FOLDER"].map { URL(fileURLWithPath: $0) }
    static let library: PhotosFetching = folder.map(FolderPhotos.init) ?? PhotosLibraryFetcher()
    /// macOS ends programs that ask for Photos without saying why, such as test runs outside the app.
    static let canAsk = folder != nil || Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil
}

private struct FolderPhotos: PhotosFetching {
    let folder: URL
    var hasAccess: Bool { true }

    private func file(_ identifier: String) -> URL? {
        let url = folder.appending(path: identifier)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    func exists(_ identifier: String) -> Bool? { file(identifier) != nil }
    func fetch(_ identifier: String, into folder: URL, name: String) async throws -> URL {
        // Long enough to see what shows until it's here.
        try await Task.sleep(for: .seconds(1.5))
        guard let file = file(identifier) else { throw PhotosLinkError.notFound }
        let url = folder.appending(path: name).appendingPathExtension(file.pathExtension)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: file, to: url)
        return url
    }
    func thumbnail(_ identifier: String, edge: Int) async -> CGImage? {
        file(identifier).flatMap { StudioRenderer.decode($0.path, video: !StudioRenderer.isImage($0.path), edge: edge) }
    }
}

// MARK: - For Rust

@_cdecl("studio_photos_access")
public func studioPhotosAccess() -> Bool { StudioPhotos.canAsk && StudioPhotos.library.hasAccess }

@_cdecl("studio_photos_check")
public func studioPhotosCheck(_ ids: UnsafePointer<UInt8>, _ length: Int, _ target: UnsafeMutableRawPointer?,
                              _ receive: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>, Int) -> Void) {
    guard let ids = try? JSONDecoder().decode([String].self, from: Data(bytes: ids, count: length)),
          let found = try? JSONEncoder().encode(ids.map { StudioPhotos.library.exists($0) }) else { return }
    found.withUnsafeBytes { receive(target, $0.baseAddress!.assumingMemoryBound(to: UInt8.self), $0.count) }
}

/// Writes a Photos item into a folder and gives its path. Blocks. Returns 0, or 1 without
/// access, 2 when the item is gone, and 3 for anything else.
@_cdecl("studio_photos_fetch")
public func studioPhotosFetch(_ id: UnsafePointer<CChar>, _ folder: UnsafePointer<CChar>, _ name: UnsafePointer<CChar>,
                              _ target: UnsafeMutableRawPointer?,
                              _ receive: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>, Int) -> Void) -> Int32 {
    guard StudioPhotos.canAsk else { return 1 }
    let id = String(cString: id), folder = URL(fileURLWithPath: String(cString: folder)), name = String(cString: name)
    let result = OSAllocatedUnfairLock<Result<URL, Error>?>(initialState: nil)
    let done = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
        let fetched: Result<URL, Error>
        do { fetched = .success(try await StudioPhotos.library.fetch(id, into: folder, name: name)) } catch { fetched = .failure(error) }
        result.withLock { $0 = fetched }
        done.signal()
    }
    done.wait()
    switch result.withLock({ $0 }) {
    case .success(let url)?:
        let path = Array(url.path.utf8)
        path.withUnsafeBufferPointer { receive(target, $0.baseAddress!, $0.count) }
        return 0
    case .failure(PhotosLinkError.noAccess)?: return 1
    case .failure(PhotosLinkError.notFound)?: return 2
    default: return 3
    }
}

// MARK: - Picker

/// Whether Photos can be read, for pictures and messages that depend on it.
@MainActor @Observable final class StudioPhotosAccess {
    static let shared = StudioPhotosAccess()
    private(set) var granted = studioPhotosAccess()

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StudioPhotosAccess.shared.refresh() }
        }
    }
    func refresh() {
        let now = studioPhotosAccess()
        if now != granted { granted = now }
    }
}

/// A file from the Photos picker, copied somewhere it stays.
private struct PickedMediaFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in try copy(received.file) }
        FileRepresentation(importedContentType: .image) { received in try copy(received.file) }
    }

    static func copy(_ source: URL) throws -> PickedMediaFile {
        let folder = FileManager.default.temporaryDirectory.appending(path: "OpenSCRL-Photos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        return PickedMediaFile(url: destination)
    }
}

/// Opens the system's Photos picker, which needs no permission, and adds what is picked to
/// the library, linked to Photos.
struct StudioPhotosButton: View {
    var model: StudioModel
    @State private var selection: [PhotosPickerItem] = []
    @State private var importing = false

    var body: some View {
        if let folder = StudioPhotos.folder {
            // Checks pick everything in their folder, because nothing can drive the system's picker.
            Button("Photos") {
                let picked = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { file in
                    (try? PickedMediaFile.copy(file)).map { ["path": $0.url.path, "photo": file.lastPathComponent] }
                }
                model.send("importPhotos", ["items": picked, "unread": 0])
            }
            .buttonStyle(.glass)
        } else {
            picker
        }
    }

    private var picker: some View {
        PhotosPicker(selection: $selection, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current, photoLibrary: .shared()) {
            Label(importing ? "Importing…" : "Photos", systemImage: "photo.on.rectangle.angled")
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .disabled(importing)
        .help("Import from your Photos library")
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            selection = []
            importing = true
            Task {
                var picked: [[String: Any]] = [], unread = 0
                for item in items {
                    guard let file = try? await item.loadTransferable(type: PickedMediaFile.self) else { unread += 1; continue }
                    // Linked to the Photos library, so it isn't stored unless it's on a slide.
                    var entry: [String: Any] = ["path": file.url.path]
                    if let id = item.itemIdentifier { entry["photo"] = id }
                    picked.append(entry)
                }
                importing = false
                model.send("importPhotos", ["items": picked, "unread": unread])
            }
        }
    }
}

// MARK: - Links in the sidebar

extension StudioState.MediaInfo {
    /// Where the original is, for tooltips.
    private var place: String? {
        if photo != nil { return "your Photos library" }
        return original.flatMap { $0.isEmpty ? nil : ($0 as NSString).abbreviatingWithTildeInPath }
    }

    @MainActor var missingHelp: String {
        guard photo != nil else {
            return "Can’t find the original\(place.map { " at \($0)" } ?? "")." + (original == nil ? "" : " Right-click to locate it.")
        }
        return StudioPhotosAccess.shared.granted
            ? "This item is no longer in your Photos library, or the project was made on another Mac."
            : "Open-SCRL needs access to your Photos library to show this item. Allow it in System Settings ▸ Privacy & Security ▸ Photos."
    }

    var linkedHelp: String { "Linked to \(place ?? "its original"). Not stored in the project." }
}

/// How an item is saved, when it isn't simply stored in the project.
struct StudioStorageBadge: View {
    var item: StudioState.MediaInfo

    var body: some View {
        switch item.storage {
        case "linked": badge("link", .white, item.linkedHelp)
        case "missing": badge("exclamationmark.triangle.fill", .yellow, item.missingHelp)
        case "notSaved": badge("doc.on.clipboard", .white, "Pasted media is saved only while it’s on a slide.")
        default: EmptyView()
        }
    }

    private func badge(_ symbol: String, _ color: Color, _ help: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(4)
            .background(.black.opacity(0.6), in: Circle())
            .padding(4)
            .help(help)
    }
}

/// Finds linked files: in Finder, or by asking where a missing one went.
struct StudioOriginalMenu: View {
    var item: StudioState.MediaInfo
    var model: StudioModel

    var body: some View {
        if let original = item.original, !original.isEmpty {
            if item.storage == "missing" {
                Button("Locate Original…", systemImage: "magnifyingglass") { locate(original) }
            } else if FileManager.default.fileExists(atPath: original) {
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: original)])
                }
            }
        }
    }

    private func locate(_ original: String) {
        let panel = NSOpenPanel()
        panel.message = "Locate “\(item.name)”"
        panel.prompt = "Locate"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .movie]
        let folder = URL(fileURLWithPath: original).deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        let id = item.id
        let chosen: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            model.send("locate", ["media": id, "path": url.path])
        }
        if let window = NSApp.mainWindow { panel.beginSheetModal(for: window, completionHandler: chosen) } else { panel.begin(completionHandler: chosen) }
    }
}

/// A Photos item that hasn't been fetched, as Photos shows it.
struct PhotosThumbView: View {
    var photo: String
    @State private var image: CGImage?

    var body: some View {
        let access = StudioPhotosAccess.shared
        Rectangle().fill(.quaternary)
            .overlay {
                if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() }
                else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
            .clipped()
            .task(id: "\(photo) \(access.granted)") {
                guard image == nil, StudioPhotos.canAsk else { return }
                image = await ThumbnailStore.shared.photo(photo)
                access.refresh()
            }
    }
}
