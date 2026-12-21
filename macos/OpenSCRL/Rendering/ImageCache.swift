import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Observation

/// Tiered, memory-budgeted cache of decoded media for the editor (canvas, thumbnails, library).
/// Main-thread only. Requests for a missing tier return the closest loaded image and decode the
/// right one in the background; `revision` changes when new images arrive so views redraw.
@Observable
final class ImageCache: GPUImageProviding {
    private(set) var revision = 0

    @ObservationIgnored private let media: MediaStore
    @ObservationIgnored private var entries: [String: [Int: Entry]] = [:]
    @ObservationIgnored private var pending: Set<String> = []
    /// Media that couldn't be read, so redraws don't retry it constantly.
    @ObservationIgnored private var failed: [String: Date] = [:]
    @ObservationIgnored private var clock: UInt64 = 0
    @ObservationIgnored private var totalBytes = 0
    @ObservationIgnored private var revisionScheduled = false

    /// Animated frames currently playing in the editor, keyed by `MediaAsset.renderKey`.
    @ObservationIgnored var playbackFrames: [String: CGImage] = [:]
    @ObservationIgnored var gpuPlaybackFrames: [String: CIImage] = [:] {
        didSet {
            playbackBridges = playbackBridges.filter { gpuPlaybackFrames[$0.key] === $0.value.source }
        }
    }
    @ObservationIgnored private var playbackBridges: [String: (source: CIImage, image: CGImage)] = [:]

    private struct Entry {
        var image: CGImage
        var gpuImage: CIImage
        var bytes: Int
        var lastUse: UInt64
    }

    static let tiers = [256, 512, 1024, 2048, 4096]
    private let budget = 640 * 1024 * 1024

    init(media: MediaStore) {
        self.media = media
    }

    private func tier(for asset: MediaAsset, pixelEdge: CGFloat) -> Int {
        let full = Int(max(asset.width, asset.height).rounded(.up))
        let wanted = Self.tiers.first { CGFloat($0) >= pixelEdge } ?? Self.tiers.last!
        return min(wanted, max(1, full))
    }

    func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? {
        _ = revision
        if let frame = gpuPlaybackFrames[asset.renderKey] {
            if let bridge = playbackBridges[asset.renderKey], bridge.source === frame { return bridge.image }
            if let image = VideoImageBridge.cgImage(frame) {
                playbackBridges[asset.renderKey] = (frame, image)
                return image
            }
        }
        if let frame = playbackFrames[asset.renderKey] { return frame }
        let tier = tier(for: asset, pixelEdge: pixelEdge)
        clock &+= 1
        if var entry = entries[asset.renderKey]?[tier] {
            entry.lastUse = clock
            entries[asset.renderKey]?[tier] = entry
            return entry.image
        }
        load(asset, tier: tier)
        return bestLoaded(asset, near: tier)
    }

    func gpuImage(for asset: MediaAsset, pixelEdge: CGFloat) -> CIImage? {
        _ = revision
        if let frame = gpuPlaybackFrames[asset.renderKey] { return frame }
        guard let image = image(for: asset, pixelEdge: pixelEdge) else { return nil }
        if let entry = entries[asset.renderKey]?.values.first(where: { $0.image === image }) { return entry.gpuImage }
        return CIImage(cgImage: image)
    }

    /// Synchronous decode for one-off needs such as the Finder thumbnail written on save.
    func imageNow(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? {
        let tier = tier(for: asset, pixelEdge: pixelEdge)
        if let entry = entries[asset.renderKey]?[tier] { return entry.image }
        if asset.mediaKind == .video { return bestLoaded(asset, near: tier) }
        guard let data = media.data(for: asset), let image = ImageDecoding.decode(data: data, maxPixel: tier) else { return nil }
        store(image, key: asset.renderKey, tier: tier)
        return image
    }

    /// Until a trimmed video's own frame arrives, the start of the file stands in for it.
    private func bestLoaded(_ asset: MediaAsset, near tier: Int) -> CGImage? {
        guard let loaded = entries[asset.renderKey] ?? entries[asset.id], !loaded.isEmpty else { return nil }
        let below = loaded.keys.filter { $0 <= tier }.max()
        let key = below ?? loaded.keys.min()!
        return loaded[key]?.image
    }

    /// Whether the last attempt to read the media failed.
    func failedToLoad(_ assetID: String) -> Bool {
        _ = revision
        return failed.keys.contains { $0.hasPrefix(assetID + "#") }
    }

    /// Tries media that couldn't be read again, for example after a drive is reconnected.
    func retryFailed() {
        guard !failed.isEmpty else { return }
        failed = [:]
        scheduleRevision()
    }

    private func load(_ asset: MediaAsset, tier: Int) {
        let key = "\(asset.renderKey)#\(tier)"
        guard !pending.contains(key) else { return }
        if let time = failed[key], Date().timeIntervalSince(time) < MediaStore.retryInterval { return }
        pending.insert(key)
        let media = self.media
        Task.detached(priority: .userInitiated) { [self] in
            var image: CGImage?
            // Library previews of linked Photos items come from Photos' own small versions,
            // so showing the library never downloads full originals.
            let preview = tier <= 512 && asset.clip == nil && asset.origin?.kind == .photos && !media.hasBytes(asset)
            if preview {
                image = await media.photosThumbnail(for: asset, edge: tier)
            } else {
                // Linked media resolves here; Photos originals are fetched on first use.
                await media.prepare(asset)
                if asset.mediaKind == .video {
                    if let url = media.fileURL(for: asset) { image = await ImageDecoding.videoFrame(url: url, at: asset.playRange.start, maxPixel: tier) }
                } else if let url = media.readableURL(for: asset), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    // Reading from the file decodes only what the size needs.
                    image = ImageDecoding.decode(source, maxPixel: tier)
                } else if let data = media.data(for: asset) {
                    image = ImageDecoding.decode(data: data, maxPixel: tier)
                }
            }
            let result = image
            await MainActor.run {
                self.pending.remove(key)
                if let result {
                    self.failed[key] = nil
                    self.store(result, key: asset.renderKey, tier: tier)
                } else {
                    self.failed[key] = Date()
                    // Lets the Media panel show the item as unavailable.
                    self.scheduleRevision()
                }
            }
        }
    }

    private func store(_ image: CGImage, key: String, tier: Int) {
        let bytes = image.bytesPerRow * image.height
        if let old = entries[key]?[tier] { totalBytes -= old.bytes }
        clock &+= 1
        entries[key, default: [:]][tier] = Entry(image: image, gpuImage: CIImage(cgImage: image),
                                                   bytes: bytes, lastUse: clock)
        totalBytes += bytes
        evictIfNeeded()
        scheduleRevision()
    }

    /// Coalesces many image arrivals into one redraw.
    private func scheduleRevision() {
        guard !revisionScheduled else { return }
        revisionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.revisionScheduled = false
            self.revision &+= 1
        }
    }

    private func evictIfNeeded() {
        guard totalBytes > budget else { return }
        var all: [(String, Int, UInt64, Int)] = []
        for (id, tiers) in entries {
            for (tier, entry) in tiers { all.append((id, tier, entry.lastUse, entry.bytes)) }
        }
        all.sort { $0.2 < $1.2 }
        for (id, tier, _, bytes) in all where totalBytes > budget * 3 / 4 {
            // Keep each asset's smallest tier so something can always be drawn.
            if entries[id]?.count == 1 && tier <= 256 { continue }
            entries[id]?[tier] = nil
            totalBytes -= bytes
        }
    }

    func forget(_ assetID: String) {
        // Every trimmed copy of a video goes with it.
        let isForgotten = { (key: String) in key == assetID || key.hasPrefix(assetID + "@") }
        for (key, tiers) in entries where isForgotten(key) {
            totalBytes -= tiers.values.reduce(0) { $0 + $1.bytes }
            entries[key] = nil
        }
        playbackFrames = playbackFrames.filter { !isForgotten($0.key) }
        gpuPlaybackFrames = gpuPlaybackFrames.filter { !isForgotten($0.key) }
    }

    /// Forces a redraw, e.g. when a playback frame changed.
    func bump() { revision &+= 1 }
}
