import AppKit
import UniformTypeIdentifiers

/// How the Media panel describes a media item's storage.
enum MediaStorage: Equatable {
    /// Saved in the project file.
    case stored
    /// Saved as a link to its original file or Photos item.
    case linked
    /// Linked, but the original can't be found.
    case missing
    /// Pasted, and not on a slide, so it won't be saved.
    case notSaved
}

extension EditorController {
    /// What a save keeps of `asset`, as the Media panel shows it.
    func storage(of asset: MediaAsset, used: Bool) -> MediaStorage {
        let missing = missingMediaIDs.contains(asset.id) && !document.media.isStored(asset.id)
        guard let origin = asset.origin else { return missing ? .missing : .stored }
        switch origin.kind {
        case .pasted: return used ? .stored : .notSaved
        case .file, .photos: return missing ? .missing : used ? .stored : .linked
        }
    }

    /// The linked original's location, for tooltips: a file path or the Photos library.
    /// Doesn't touch the disk, since tiles call it while drawing.
    func originDescription(_ asset: MediaAsset) -> String? {
        guard let origin = document.media.origin(of: asset) else { return nil }
        switch origin.kind {
        case .file:
            return (document.media.cachedOriginal(of: asset)?.path ?? origin.path).map { ($0 as NSString).abbreviatingWithTildeInPath }
        case .photos: return "your Photos library"
        case .pasted: return nil
        }
    }

    /// Why a missing item can't be shown, and what to do about it, for its tooltip.
    func missingHelp(_ asset: MediaAsset) -> String {
        guard document.media.origin(of: asset)?.kind == .photos else {
            return "Can’t find the original\(originDescription(asset).map { " at \($0)" } ?? ""). Right-click to locate it."
        }
        return document.media.photos.hasAccess
            ? "This item is no longer in your Photos library, or the project was made on another Mac."
            : "Open-SCRL needs access to your Photos library to show this item. Allow it in System Settings ▸ Privacy & Security ▸ Photos."
    }

    /// Checks linked originals in the background and updates `missingMediaIDs`.
    func refreshMediaLinks() {
        let assets = project.assets.filter(\.isLinked)
        let media = document.media
        mediaLinkTask?.cancel()
        mediaLinkTask = Task { [weak self] in
            let missing = await Task.detached(priority: .utility) {
                Set(assets.filter { media.checkLink(of: $0) == .missing }.map(\.id))
            }.value
            guard !Task.isCancelled, let self else { return }
            if missing != self.missingMediaIDs { self.missingMediaIDs = missing }
            self.document.images.retryFailed()
        }
    }

    // MARK: Originals

    func canShowOriginal(_ asset: MediaAsset) -> Bool {
        document.media.origin(of: asset)?.kind == .file && !missingMediaIDs.contains(asset.id)
    }

    func showOriginal(_ asset: MediaAsset) {
        guard let url = document.media.originalURL(for: asset) else {
            refreshMediaLinks()
            show("The original of “\(asset.name)” can’t be found.", style: .error)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func canLocate(_ asset: MediaAsset) -> Bool {
        document.media.origin(of: asset)?.kind == .file && missingMediaIDs.contains(asset.id)
    }

    /// Asks for a missing original. Other missing files in the chosen folder are relinked too
    /// when their names, sizes and contents match.
    func locateOriginal(_ asset: MediaAsset) {
        let panel = NSOpenPanel()
        panel.message = "Locate “\(asset.name)”"
        panel.prompt = "Locate"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(asset.contentType) ?? .item]
        if let path = document.media.origin(of: asset)?.path {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        }
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        let folder = chosen.deletingLastPathComponent()
        let candidates = project.assets.compactMap { other -> (MediaAsset, URL)? in
            guard other.id != asset.id, missingMediaIDs.contains(other.id), other.origin?.kind == .file,
                  let path = document.media.origin(of: other)?.path else { return nil }
            return (other, folder.appending(path: (path as NSString).lastPathComponent))
        }
        Task { [weak self] in
            // Hashing can take a while for videos, so it runs off the main thread.
            let matches = await Task.detached(priority: .userInitiated) { () -> [String: URL] in
                var matches: [String: URL] = [:]
                for (other, candidate) in candidates {
                    let size = (try? candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                    if size == other.size, (try? MediaImporter.sha256(of: candidate)) == other.hash { matches[other.id] = candidate }
                }
                return matches
            }.value
            self?.relink(matches.merging([asset.id: chosen]) { $1 }, folder: folder)
        }
    }

    private func relink(_ found: [String: URL], folder: URL) {
        let origins = found.mapValues { MediaOrigin.file($0) }
        perform(found.count == 1 ? "Locate Media" : "Locate \(found.count) Media Files") { p in
            for i in p.assets.indices {
                if let origin = origins[p.assets[i].id] { p.assets[i].origin = origin }
            }
        }
        for (id, url) in found { document.media.register(id, original: url, origin: origins[id]) }
        missingMediaIDs.subtract(found.keys)
        document.images.retryFailed()
        if found.count > 1 { show("Found \(found.count) missing files in “\(folder.lastPathComponent)”.", style: .success) }
    }

    // MARK: Copies from older versions

    /// Media copied into the project by an older version that no slide uses.
    var unusedCopies: [MediaAsset] {
        let used = project.usedAssetIDs
        return project.assets.filter { $0.origin == nil && !used.contains($0.id) }
    }

    /// Removes unused copies from the project, after confirmation. This can't be undone:
    /// keeping them for undo would need a second copy of every file.
    func removeUnusedCopies(confirm: Bool = true) {
        let copies = unusedCopies
        guard !copies.isEmpty else { return }
        if confirm {
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(copies.reduce(0) { $0 + $1.size }), countStyle: .file)
            let alert = NSAlert()
            alert.messageText = copies.count == 1 ? "Remove 1 unused copy from this project?" : "Remove \(copies.count) unused copies from this project?"
            alert.informativeText = "These photos and videos were copied into the project by an earlier version of Open-SCRL and aren’t on any slide. Removing them takes them out of the media library and frees \(bytes) when the project is saved. You can’t undo this, and undo history is cleared. Files elsewhere on your Mac aren’t affected."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let ids = Set(copies.map(\.id))
        perform("Remove Unused Copies") { p in p.assets.removeAll { ids.contains($0.id) } }
        document.media.purge(ids)
        // Earlier undo steps still list these assets, so they go too, once the current undo
        // group has closed. The edit still counts as a change, so the project saves.
        let undoManager = undoManager
        DispatchQueue.main.async { undoManager?.removeAllActions() }
    }
}
