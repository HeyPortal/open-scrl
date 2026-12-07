import AVFoundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum MediaImportError: LocalizedError {
    case unsupported(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let name): "\(name) isn’t a supported photo, animated image, or video."
        case .unreadable(let name): "\(name) couldn’t be decoded."
        }
    }
}

/// Analyzes media files and adds them to a project's media store, linked or copied.
enum MediaImporter {
    static let supportedTypes: [UTType] = [.image, .movie, .gif]

    static func isSupported(_ url: URL) -> Bool {
        guard let type = contentType(of: url) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
    }

    static func contentType(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
    }

    /// SHA-256 of the file contents, streamed so large videos don't load into memory.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Describes `source` and adds it to the store. A file on disk is linked where it is,
    /// without a copy. Photos-library items, pasted media and files in temporary folders
    /// (drags from browsers or Mail) are copied into the store's working folder instead.
    /// The caller decides whether the asset is a duplicate (by hash) before adding it to the
    /// project, and discards it from the store if it is.
    static func importFile(at source: URL, into store: MediaStore, photosID: String? = nil, pasted: Bool = false) async throws -> MediaAsset {
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let name = source.lastPathComponent
        guard let type = contentType(of: source), isSupported(source) else { throw MediaImportError.unsupported(name) }

        let id = UID.make()
        let ext = source.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "bin") : source.pathExtension.lowercased()
        let fileName = "\(id).\(ext)"
        let links = photosID == nil && !pasted && !isTransient(source)
        let file = links ? source : store.workDirectory.appending(path: fileName)
        if !links { try FileManager.default.copyItem(at: source, to: file) }

        do {
            let hash = try sha256(of: file)
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var asset = MediaAsset(id: id, name: name, fileName: fileName, mime: type.preferredMIMEType ?? "application/octet-stream",
                                   contentType: type.identifier, width: 0, height: 0, size: size, hash: hash, mediaKind: .image, duration: 0)
            asset.origin = links ? MediaOrigin.file(source) : (photosID.map(MediaOrigin.photos) ?? MediaOrigin.pasted)
            if type.conforms(to: .movie) || type.conforms(to: .audiovisualContent) {
                try await describeVideo(file, into: &asset)
            } else {
                try describeImage(file, into: &asset)
            }
            if links { store.register(id, original: file, origin: asset.origin) } else { store.register(id, workingCopy: file) }
            return asset
        } catch {
            if !links { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    /// Imports raw image data (for example from the pasteboard). Pasted media has no
    /// original, so it's saved only while it's on a slide.
    static func importData(_ data: Data, type: UTType, name: String, into store: MediaStore) async throws -> MediaAsset {
        let temp = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(type.preferredFilenameExtension ?? "png")")
        try data.write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        var asset = try await importFile(at: temp, into: store, pasted: true)
        asset.name = name
        return asset
    }

    /// Files that won't last or aren't the user's to link: temporary and cache folders, app
    /// containers (Mail downloads, drags from sandboxed apps), the Trash and project packages.
    static func isTransient(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let temporary = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: NSTemporaryDirectory())]
            .map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        if temporary.contains(where: { path.hasPrefix($0) }) { return true }
        let prefixes = ["/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/"]
        // Files inside another project package belong to that project.
        let fragments = ["/Library/Caches/", "/Library/Containers/", "/.Trash/", "/.Trashes/", ".openscrl/"]
        return prefixes.contains { path.hasPrefix($0) } || fragments.contains { path.contains($0) }
    }

    private static func describeImage(_ url: URL, into asset: inout MediaAsset) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else {
            throw MediaImportError.unreadable(asset.name)
        }
        if let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(orientation) {
            swap(&width, &height)
        }
        asset.width = width
        asset.height = height
        let frames = CGImageSourceGetCount(source)
        if frames > 1 {
            let duration = (0..<frames).reduce(0.0) { $0 + AnimatedImage.frameDelay(source, index: $1) }
            asset.mediaKind = .gif
            asset.duration = duration
        }
        // HEIC and friends keep their original bytes; ImageIO decodes them natively.
    }

    private static func describeVideo(_ url: URL, into asset: inout MediaAsset) async throws {
        let movie = AVURLAsset(url: url)
        guard let track = try await movie.loadTracks(withMediaType: .video).first else { throw MediaImportError.unreadable(asset.name) }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let oriented = naturalSize.applying(transform)
        asset.width = abs(oriented.width)
        asset.height = abs(oriented.height)
        asset.duration = try await movie.load(.duration).seconds
        asset.mediaKind = .video
        if asset.width <= 0 || asset.height <= 0 { throw MediaImportError.unreadable(asset.name) }
    }
}
