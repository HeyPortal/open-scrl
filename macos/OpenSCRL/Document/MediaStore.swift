import CoreGraphics
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Reads linked items from the Photos library. Injected so checks can run without Photos.
protocol PhotosFetching: Sendable {
    /// Whether the app may already read the Photos library, without asking.
    var hasAccess: Bool { get }
    /// Whether the item still exists, or nil when that can't be checked without asking.
    func exists(_ identifier: String) -> Bool?
    /// Writes the item's current full-size version into `folder`, asking for access if needed.
    func fetch(_ identifier: String, into folder: URL, name: String) async throws -> URL
    /// A small version for previews, asking for access if needed.
    func thumbnail(_ identifier: String, edge: Int) async -> CGImage?
}

/// Holds the bytes of a project's media. Each asset's bytes come from one of three places,
/// kept apart so the app can never delete a user's file:
///
/// - **package**: a file wrapper from the saved project package;
/// - **working copy**: a file this store owns in its working folder (Photos and pasted media,
///   and package media kept readable after a save leaves it out);
/// - **original**: a linked file in the user's folders, which is never modified or deleted.
///
/// The project's assets are the source of truth for links: cached originals and refreshed
/// links apply only while the asset still has the link they came from, so undo works.
/// Assets are never forgotten during a session, so undo can restore them; the one exception
/// is `purge`, used by Remove Unused Copies.
final class MediaStore: @unchecked Sendable {
    /// Whether a linked original can be found.
    enum LinkCheck: Equatable {
        case found
        case missing
        /// A Photos link that can't be checked until the app has Photos access.
        case unknown
    }

    enum HDRSourceStamp: Hashable, Sendable {
        case package(wrapperID: ObjectIdentifier, hash: String, size: Int)
        case file(path: String, mtimeSec: Int64, mtimeNsec: Int64, size: Int64, inode: UInt64, bookmark: Data?)
    }

    private let lock = NSLock()
    let hdrInspectionCache = HDRInspectionCache()
    private var packageWrappers: [String: FileWrapper] = [:]
    private var packageNames: [String: String] = [:]
    private var workingFiles: [String: URL] = [:]
    /// Located originals, valid while the asset keeps the link they were found from.
    private var originals: [String: (url: URL, origin: MediaOrigin?)] = [:]
    /// Links updated by saves (a moved file's new path and bookmark), valid while the asset
    /// keeps the link they replaced.
    private var refreshed: [String: (base: MediaOrigin?, origin: MediaOrigin)] = [:]
    /// Links that failed to resolve, so redraws don't retry them constantly.
    private var failures: [String: (origin: MediaOrigin?, time: Date)] = [:]
    private var fetches: [String: Task<URL?, Never>] = [:]
    /// Assets the last save stored, or kept from the package before it.
    private var saved: Set<String> = []
    let workDirectory: URL
    let photos: PhotosFetching

    static let retryInterval: TimeInterval = 10

    init(photos: PhotosFetching = PhotosLibraryFetcher()) {
        self.photos = photos
        workDirectory = FileManager.default.temporaryDirectory
            .appending(path: "OpenSCRL-Media", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: workDirectory)
    }

    // MARK: Registering

    /// Media stored in the project package as read from disk.
    func register(_ assetID: String, wrapper: FileWrapper, fileName: String? = nil) {
        lock.withLock { packageWrappers[assetID] = wrapper; packageNames[assetID] = fileName }
        hdrInspectionCache.invalidate(assetID)
    }

    /// A copy in the working folder, which this store owns.
    func register(_ assetID: String, workingCopy url: URL) {
        lock.withLock { workingFiles[assetID] = url }
        hdrInspectionCache.invalidate(assetID)
    }

    /// The linked original of a file asset, found from `origin`.
    func register(_ assetID: String, original url: URL, origin: MediaOrigin?) {
        lock.withLock { originals[assetID] = (url, origin); failures[assetID] = nil }
        hdrInspectionCache.invalidate(assetID)
    }

    /// Starts over after the document is read again (File ▸ Revert To). Working copies stay,
    /// since they're this session's only copies of some media.
    func reset() {
        lock.withLock {
            packageWrappers = [:]; packageNames = [:]; refreshed = [:]; failures = [:]; saved = []
        }
        hdrInspectionCache.removeAll()
    }

    /// Forgets an asset that was never added to the project, such as a duplicate import.
    /// Its working copy is deleted; an original never is.
    func discard(_ assetID: String) {
        let copy = lock.withLock { () -> URL? in
            defer { workingFiles[assetID] = nil; originals[assetID] = nil; refreshed[assetID] = nil }
            return workingFiles[assetID]
        }
        hdrInspectionCache.invalidate(assetID)
        if let copy { try? FileManager.default.removeItem(at: copy) }
    }

    /// Forgets assets removed for good, so a save leaves their bytes out without keeping a
    /// copy for undo.
    func purge(_ assetIDs: Set<String>) {
        let copies = lock.withLock { () -> [URL] in
            defer {
                for id in assetIDs {
                    packageWrappers[id] = nil; packageNames[id] = nil; workingFiles[id] = nil
                    originals[id] = nil; refreshed[id] = nil; saved.remove(id)
                }
            }
            return assetIDs.compactMap { workingFiles[$0] }
        }
        for id in assetIDs { hdrInspectionCache.invalidate(id) }
        for url in copies { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Reading

    /// Whether the asset's bytes can be read now without fetching from Photos.
    func hasBytes(_ asset: MediaAsset) -> Bool {
        let (packaged, copy) = lock.withLock { (packageWrappers[asset.id] != nil, workingFiles[asset.id]) }
        if packaged || copy != nil { return true }
        return readableOriginal(asset) != nil
    }

    /// Whether the package holds the asset: as read from disk, or stored by the last save.
    func isStored(_ assetID: String) -> Bool {
        lock.withLock { packageWrappers[assetID] != nil || saved.contains(assetID) }
    }

    /// Assets read from the package that are still read from it.
    var packagedAssetIDs: Set<String> {
        lock.withLock { Set(packageWrappers.keys) }
    }

    /// Lightweight identity for the current bytes of `asset`, used to cache HDR inspection
    /// results without re-decoding unchanged originals.
    func hdrSourceStamp(for asset: MediaAsset) -> HDRSourceStamp? {
        let (wrapper, copy, activeOrigin) = lock.withLock { () -> (FileWrapper?, URL?, MediaOrigin?) in
            let active = refreshed[asset.id]?.base == asset.origin ? refreshed[asset.id]?.origin : asset.origin
            return (packageWrappers[asset.id], workingFiles[asset.id], active)
        }
        if let wrapper, wrapper.isRegularFile {
            return .package(wrapperID: ObjectIdentifier(wrapper), hash: asset.hash, size: asset.size)
        }
        guard let url = copy ?? readableOriginal(asset) ?? resolveFile(asset) else { return nil }
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return .file(
            path: url.path,
            mtimeSec: Int64(st.st_mtimespec.tv_sec),
            mtimeNsec: Int64(st.st_mtimespec.tv_nsec),
            size: Int64(st.st_size),
            inode: UInt64(st.st_ino),
            bookmark: activeOrigin?.bookmark
        )
    }

    /// The media bytes. Files are mapped only when that's safe: a mapped file on a drive
    /// that's unplugged would crash the app.
    func data(for asset: MediaAsset) -> Data? {
        let (wrapper, copy) = lock.withLock { (packageWrappers[asset.id], workingFiles[asset.id]) }
        if let wrapper, let contents = lock.withLock({ wrapper.regularFileContents }) { return contents }
        if let copy, let data = try? Data(contentsOf: copy, options: .mappedIfSafe) { return data }
        guard let url = readableOriginal(asset) ?? resolveFile(asset) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// A file to read without loading it whole (ImageIO thumbnails), when one exists already.
    func readableURL(for asset: MediaAsset) -> URL? {
        let (copy, packaged) = lock.withLock { (workingFiles[asset.id], packageWrappers[asset.id] != nil) }
        if let copy { return copy }
        if let original = readableOriginal(asset) { return original }
        return packaged ? nil : resolveFile(asset)
    }

    /// A file URL for APIs that need one (AVFoundation). Package media is written to the
    /// working folder the first time it's requested.
    func fileURL(for asset: MediaAsset) -> URL? {
        let (copy, wrapper) = lock.withLock { (workingFiles[asset.id], packageWrappers[asset.id]) }
        if let copy { return copy }
        if let original = readableOriginal(asset) { return original }
        guard let wrapper else { return resolveFile(asset) }
        return lock.withLock { () -> URL? in
            if let existing = workingFiles[asset.id] { return existing }
            let url = workDirectory.appending(path: asset.fileName)
            guard Self.write(wrapper, to: url, in: workDirectory) else { return nil }
            workingFiles[asset.id] = url
            return url
        }
    }

    /// Makes the asset's bytes readable, fetching a Photos original when needed. Returns
    /// false when the media can't be found.
    @discardableResult
    func prepare(_ asset: MediaAsset) async -> Bool {
        if hasBytes(asset) || resolveFile(asset) != nil { return true }
        let origin = origin(of: asset)
        guard let origin, origin.kind == .photos, let identifier = origin.photosID else { return false }
        let task = lock.withLock { () -> Task<URL?, Never>? in
            if let running = fetches[asset.id] { return running }
            if let failed = failures[asset.id], failed.origin == origin,
               Date().timeIntervalSince(failed.time) < Self.retryInterval { return nil }
            let photos = self.photos, folder = workDirectory, id = asset.id
            let task = Task<URL?, Never> { [self] in
                let url = try? await photos.fetch(identifier, into: folder, name: id)
                lock.withLock {
                    fetches[id] = nil
                    if let url { workingFiles[id] = url; failures[id] = nil } else { failures[id] = (origin, Date()) }
                }
                if url != nil { hdrInspectionCache.invalidate(id) }
                return url
            }
            fetches[asset.id] = task
            return task
        }
        guard let task else { return false }
        return await task.value != nil
    }

    /// A small preview of a Photos item that hasn't been fetched, without downloading the
    /// full original.
    func photosThumbnail(for asset: MediaAsset, edge: Int) async -> CGImage? {
        guard !hasBytes(asset), let origin = origin(of: asset), origin.kind == .photos,
              let identifier = origin.photosID else { return nil }
        return await photos.thumbnail(identifier, edge: edge)
    }

    // MARK: Links

    /// The asset's link, as last saved: a save may have updated a moved file's location.
    func origin(of asset: MediaAsset) -> MediaOrigin? {
        if let update = lock.withLock({ refreshed[asset.id] }), update.base == asset.origin { return update.origin }
        return asset.origin
    }

    /// Records a link updated by a save, for as long as the asset keeps its current link.
    func remember(_ origin: MediaOrigin, for asset: MediaAsset) {
        lock.withLock { refreshed[asset.id] = (asset.origin, origin) }
        hdrInspectionCache.invalidate(asset.id)
    }

    /// The original found earlier this session, without touching the disk. For display.
    func cachedOriginal(of asset: MediaAsset) -> URL? {
        lock.withLock { () -> URL? in
            guard let cached = originals[asset.id], cached.origin == asset.origin else { return nil }
            return cached.url
        }
    }

    /// Whether the linked original can be found, without reading it or asking for access.
    /// `fresh` looks again for originals that were missing a moment ago; saves skip that,
    /// so a disconnected drive doesn't slow every autosave.
    func checkLink(of asset: MediaAsset, fresh: Bool = true) -> LinkCheck {
        guard let origin = origin(of: asset) else { return .missing }
        switch origin.kind {
        case .file:
            return originalURL(for: asset, fresh: fresh) != nil ? .found : .missing
        case .photos:
            switch origin.photosID.flatMap({ photos.exists($0) }) {
            case true?:
                lock.withLock { failures[asset.id] = nil }
                return .found
            case false?: return .missing
            case nil: return origin.photosID == nil ? .missing : .unknown
            }
        case .pasted:
            return .missing
        }
    }

    /// The linked original's current location, if it can be found.
    func originalURL(for asset: MediaAsset, fresh: Bool = true) -> URL? {
        guard origin(of: asset)?.kind == .file else { return nil }
        return readableOriginal(asset) ?? resolveFile(asset, retryNow: fresh)
    }

    /// The cached original, if it's still for this link and still readable.
    private func readableOriginal(_ asset: MediaAsset) -> URL? {
        guard let url = cachedOriginal(of: asset) else { return nil }
        if Self.isReadableFile(url) { return url }
        lock.withLock { originals[asset.id] = nil }
        return nil
    }

    /// Resolves a file link and remembers the original for the session.
    private func resolveFile(_ asset: MediaAsset, retryNow: Bool = false) -> URL? {
        guard let origin = origin(of: asset), origin.kind == .file else { return nil }
        if !retryNow, let failed = lock.withLock({ failures[asset.id] }), failed.origin == asset.origin,
           Date().timeIntervalSince(failed.time) < Self.retryInterval {
            return nil
        }
        guard let url = Self.locate(origin) else {
            lock.withLock { failures[asset.id] = (asset.origin, Date()); originals[asset.id] = nil }
            return nil
        }
        lock.withLock { originals[asset.id] = (url, asset.origin); failures[asset.id] = nil }
        return url
    }

    /// Finds a linked file by its bookmark, then by its last known path. Resolving never
    /// shows UI or mounts a disconnected volume.
    static func locate(_ origin: MediaOrigin) -> URL? {
        if let bookmark = origin.bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
               isReadableFile(url) {
                return url
            }
        }
        if let path = origin.path {
            let url = URL(fileURLWithPath: path)
            if isReadableFile(url) { return url }
        }
        return nil
    }

    static func isReadableFile(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    // MARK: Saving

    /// A file wrapper to save into the package's `Media` folder, or nil when the bytes aren't
    /// readable. Wrappers for working copies and originals aren't kept: reads keep going to
    /// those files.
    func wrapperForSaving(_ asset: MediaAsset) -> FileWrapper? {
        let (wrapper, copy) = lock.withLock { (packageWrappers[asset.id], workingFiles[asset.id]) }
        if let wrapper { return wrapper }
        guard let url = copy ?? readableOriginal(asset) ?? resolveFile(asset),
              let wrapper = try? FileWrapper(url: url, options: []) else { return nil }
        wrapper.preferredFilename = asset.fileName
        return wrapper
    }

    /// Records what a save keeps in the package.
    func markSaved(_ assetIDs: Set<String>) {
        lock.withLock { saved = assetIDs }
    }

    /// Stops reading an asset from the package because a save is leaving it out. Unless its
    /// original was just confirmed, the bytes are first copied to the working folder, so undo
    /// can bring the media back after the package file is gone. Returns false when the copy
    /// couldn't be made; the asset must then stay in the package.
    @discardableResult
    func leavePackage(_ assetID: String, keepCopy: Bool) -> Bool {
        let left = lock.withLock { () -> Bool in
            guard let wrapper = packageWrappers[assetID] else { return true }
            if keepCopy, workingFiles[assetID] == nil {
                let url = workDirectory.appending(path: packageNames[assetID] ?? assetID)
                guard Self.write(wrapper, to: url, in: workDirectory) else { return false }
                workingFiles[assetID] = url
            }
            packageWrappers[assetID] = nil
            packageNames[assetID] = nil
            return true
        }
        if left { hdrInspectionCache.invalidate(assetID) }
        return left
    }

    /// Writes a wrapper's file in full before it appears at `url`, so a reader never sees a
    /// partial file. Call with the lock held: file wrappers aren't thread-safe.
    private static func write(_ wrapper: FileWrapper, to url: URL, in folder: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        let partial = folder.appending(path: "\(UUID().uuidString).partial")
        do {
            try wrapper.write(to: partial, options: [], originalContentsURL: nil)
            try FileManager.default.moveItem(at: partial, to: url)
            return true
        } catch {
            try? FileManager.default.removeItem(at: partial)
            return FileManager.default.fileExists(atPath: url.path)
        }
    }
}
