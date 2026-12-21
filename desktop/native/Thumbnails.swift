import AppKit
import os
import SwiftUI

/// Loads thumbnails off the main thread and keeps the recent ones.
@MainActor final class ThumbnailStore {
    static let shared = ThumbnailStore()
    fileprivate let images = NSCache<NSString, CGImage>()
    /// Slides have their own queue, so the filmstrip never waits for a long media library.
    private let slides = OperationQueue(), media = OperationQueue()

    init() {
        images.totalCostLimit = 48 * 1024 * 1024
        (slides.maxConcurrentOperationCount, slides.qualityOfService) = (2, .utility)
        (media.maxConcurrentOperationCount, media.qualityOfService) = (2, .utility)
    }

    /// Windows whose first slide is still loading. Thumbnails wait for all of them.
    private var pausing: Set<UInt64> = []

    func setPaused(_ paused: Bool, for window: UInt64) {
        if paused { pausing.insert(window) } else { pausing.remove(window) }
        slides.isSuspended = !pausing.isEmpty
        media.isSuspended = !pausing.isEmpty
    }

    func load(_ key: String, slide: Bool, _ make: @escaping @Sendable () -> CGImage?) async -> CGImage? {
        if let image = images.object(forKey: key as NSString) { return image }
        // Thumbnails scrolled out of view before their turn are skipped.
        let unwanted = OSAllocatedUnfairLock(initialState: false)
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                (slide ? slides : media).addOperation {
                    done.resume(returning: unwanted.withLock { $0 } ? nil : autoreleasepool { make() })
                }
            }
        } onCancel: { unwanted.withLock { $0 = true } }
        if let image { images.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height) }
        return image
    }
}

extension ThumbnailStore {
    /// What Photos shows for an item, without getting the original.
    func photo(_ id: String) async -> CGImage? {
        let key = "photos:\(id)" as NSString
        if let image = images.object(forKey: key) { return image }
        guard let image = await StudioPhotos.library.thumbnail(id, edge: 256), !Task.isCancelled else { return nil }
        images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// Fills its frame with a thumbnail. Keeps the previous picture while a new one loads.
private struct ThumbnailView: View {
    var key: String
    var slide = false
    /// Something to show while the real one is made.
    var quick: (@Sendable () -> CGImage?)?
    var make: @Sendable () -> CGImage?
    @State private var image: CGImage?

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay { if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() } }
            .clipped()
            .task(id: key) {
                if image == nil, let quick, let early = await ThumbnailStore.shared.load(key + "#quick", slide: slide, quick), !Task.isCancelled {
                    image = early
                }
                let loaded = await ThumbnailStore.shared.load(key, slide: slide, make)
                if !Task.isCancelled, let loaded { image = loaded }
            }
    }
}

/// A slide as it will export. Give it a frame with the slide's aspect ratio.
struct SlideThumbView: View {
    var slide: StudioState.SlideInfo
    var body: some View {
        let request = slide.request
        ThumbnailView(key: request, slide: true) { StudioRenderer.thumbnail(request) }
    }
}

/// A photo, or a video's first frame (at `at` seconds when trimmed), filling its frame.
struct MediaThumbView: View {
    var path: String
    var video: Bool
    /// Its Photos identifier, for items that haven't been fetched.
    var photo: String?
    /// Start time in seconds for a trimmed video's poster; 0 shows the start of the file.
    var at: Double = 0
    var body: some View {
        let path = path, video = video, start = video ? at : 0
        if path.isEmpty, let photo {
            PhotosThumbView(photo: photo)
        } else {
            let key = start > 0 ? "\(path)@\(start)" : path
            ThumbnailView(key: key, quick: { Images.ready(path, video: video, edge: 256, at: start)?.still.cg }) {
                Images.load(path, video: video, edge: 256, at: start)?.cg
            }
        }
    }
}
