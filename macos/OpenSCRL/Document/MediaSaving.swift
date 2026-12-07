import Foundation

/// What a save keeps of a media item.
///
/// | Origin | On a slide | Not on a slide |
/// | --- | --- | --- |
/// | none (copied in by an older version) | stored | stored, until Remove Unused Copies |
/// | file or Photos link | stored | link, unless the original is missing or unconfirmed and the project holds the only copy |
/// | pasted | stored | dropped |
enum MediaSaving: Equatable {
    /// Save the bytes in the package's `Media` folder.
    case store
    /// Save only the link to the original.
    case link
    /// Leave it out of the saved project.
    case drop

    /// - Parameters:
    ///   - used: whether a layer or slide background shows the media.
    ///   - hasBytes: whether the bytes can be read now.
    ///   - link: whether the linked original was found.
    ///   - inPackage: whether the package being replaced stores the media.
    static func decide(_ asset: MediaAsset, used: Bool, hasBytes: Bool, link: MediaStore.LinkCheck, inPackage: Bool) -> MediaSaving {
        guard let origin = asset.origin else { return .store }
        switch origin.kind {
        case .pasted:
            return used ? .store : .drop
        case .file, .photos:
            if used { return hasBytes ? .store : .link }
            switch link {
            case .found:
                return .link
            case .unknown:
                // A Photos item picked this session is trusted. One the project already
                // stores stays until Photos access confirms it: identifiers belong to one
                // Mac's library, and the item may have been deleted.
                return inPackage && hasBytes ? .store : .link
            case .missing:
                return hasBytes ? .store : .link
            }
        }
    }

    /// Updates a file link after its original was found somewhere else: a new bookmark and
    /// path.
    static func refreshed(_ origin: MediaOrigin, at url: URL) -> MediaOrigin {
        guard origin.path != url.path || origin.bookmark == nil else { return origin }
        var result = origin
        result.path = url.path
        result.bookmark = (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) ?? origin.bookmark
        return result
    }
}
