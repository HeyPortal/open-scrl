import Foundation

// Links to files, found again after they're moved or renamed, as `MediaOrigin` records them.

/// Gives a file's bookmark as base64. False if it can't have one.
@_cdecl("studio_bookmark")
public func studioBookmark(_ path: UnsafePointer<CChar>, _ target: UnsafeMutableRawPointer?,
                           _ receive: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>, Int) -> Void) -> Bool {
    guard let bookmark = MediaOrigin.file(URL(fileURLWithPath: String(cString: path))).bookmark else { return false }
    let text = Array(bookmark.base64EncodedString().utf8)
    guard !text.isEmpty else { return false }
    text.withUnsafeBufferPointer { receive(target, $0.baseAddress!, $0.count) }
    return true
}

/// Gives the path of the file a bookmark is for, if it can be read. Never shows anything or
/// connects to a drive.
@_cdecl("studio_bookmark_path")
public func studioBookmarkPath(_ bookmark: UnsafePointer<CChar>, _ target: UnsafeMutableRawPointer?,
                               _ receive: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>, Int) -> Void) -> Bool {
    guard let data = Data(base64Encoded: String(cString: bookmark)),
          let url = MediaStore.locate(MediaOrigin(kind: .file, bookmark: data)) else { return false }
    let path = Array(url.path.utf8)
    guard !path.isEmpty else { return false }
    path.withUnsafeBufferPointer { receive(target, $0.baseAddress!, $0.count) }
    return true
}
