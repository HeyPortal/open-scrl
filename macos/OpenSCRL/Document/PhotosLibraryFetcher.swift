import AppKit
import CoreGraphics
import Foundation
import Photos

enum PhotosLinkError: LocalizedError {
    case noAccess
    case notFound
    case noOriginal

    var errorDescription: String? {
        switch self {
        case .noAccess: "Open-SCRL doesn’t have access to your Photos library."
        case .notFound: "This item is no longer in your Photos library."
        case .noOriginal: "Photos couldn’t provide this item."
        }
    }
}

/// Lets exactly one callback resume a continuation.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// Reads linked items from the Photos library. The app asks for access the first time a
/// linked item has to be shown or reloaded. Local identifiers belong to this Mac's library.
struct PhotosLibraryFetcher: PhotosFetching {
    private static func granted(_ status: PHAuthorizationStatus) -> Bool {
        status == .authorized || status == .limited
    }

    var hasAccess: Bool {
        Self.granted(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func exists(_ identifier: String) -> Bool? {
        guard hasAccess else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject != nil
    }

    private func item(_ identifier: String) async throws -> PHAsset {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        guard Self.granted(status) else { throw PhotosLinkError.noAccess }
        guard let item = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
            throw PhotosLinkError.notFound
        }
        return item
    }

    func fetch(_ identifier: String, into folder: URL, name: String) async throws -> URL {
        let item = try await item(identifier)
        // The current version, with any edits, as the Photos picker provides it. Live Photos
        // use their still image.
        let resources = PHAssetResource.assetResources(for: item)
        let preferred: [PHAssetResourceType] = item.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        guard let resource = preferred.lazy.compactMap({ type in resources.first { $0.type == type } }).first else {
            throw PhotosLinkError.noOriginal
        }
        let ext = ((resource.filename ?? "") as NSString).pathExtension.lowercased()
        let url = folder.appending(path: ext.isEmpty ? name : "\(name).\(ext)")
        // Photos won't overwrite a file, and a partial download must never be read.
        let partial = folder.appending(path: "\(UUID().uuidString).partial")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: partial, options: options) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: partial, to: url)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return url
    }

    func thumbnail(_ identifier: String, edge: Int) async -> CGImage? {
        guard let item = try? await item(identifier) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        let size = CGSize(width: edge, height: edge)
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: item, targetSize: size, contentMode: .aspectFit, options: options) { image, info in
                // Photos may call back more than once; only a final result resumes.
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let failed = info?[PHImageErrorKey] != nil || (info?[PHImageCancelledKey] as? Bool) == true
                guard !degraded || failed || image == nil, once.claim() else { return }
                continuation.resume(returning: failed ? nil : image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }
}
